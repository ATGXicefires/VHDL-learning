----------------------------------------------------------------------------------
-- Module Name: duel_game - Behavioral
-- Description: 一塊板的遊戲規則: 操作、計分、對戰狀態、送出 / 收下垃圾水果 (由 fm_game 改寫, 物理仍是 fm_phys)
--   btn: bit 同 fm_pkg 的 B_*; 只在 tick (每 frame) 看一次, 機械彈跳比一個 frame 短, 自然被濾掉
--   狀態 (對方的狀態由 duel_link 從 I2C 收來):
--     WAIT  -U->  READY  -對方也 READY / PLAY->  PLAY  -自己爆掉-> LOSE,  -對方 LOSE-> WIN
--     LOSE / WIN  -U->  READY (再來一局)
--     自己和對方都是 LOSE = 同時爆掉, 平手
--     LOSE 要等對方不在 PLAY 了才離開: 對方要是還沒看到這個 LOSE 就變成 READY, 永遠不會知道自己贏了
--   斷線時 PLAY 暫停 (run = 0), 接回後繼續; 斷線期間的攻擊不會掉, 因為送的是累計值
--   對方重置 (gone): PLAY 中收到 WAIT, 或「看過對方 PLAY 之後又收到 READY」
--     後者是拔著線重置、按好準備才接回來; 對方的累計已經從 0 重算, 再相減會多出一大堆垃圾
--     用 rx_new 抓, 不等 tick: 對方的 READY 可能只停留不到一個 frame
--   solo (SW3): 不理對方, 對外一律說自己是 WAIT, 免得對方以為可以開局
--   垃圾: 每 GGAP 個 tick 最多掉一顆, 玩家剛放下也一樣要等, 兩顆才不會疊在同一個位置出現
--   輸的條件: 警戒線 (fm_phys 判斷) 或箱子全滿, 連續 OVER_T 個 tick
--     全滿也要算: 垃圾多半是小顆的, 24 顆全滿時不一定碰得到警戒線, 但已經放不下任何東西, 會卡死
--   SIM_PLAY: 模擬用, 重置後直接在 PLAY, 搭配 fm_phys 的 PRELOAD 截圖
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;
use work.duel_pkg.all;

entity duel_game is
    Generic ( COOL     : integer := 24;
              GGAP     : integer := 20;
              OVER_T   : integer := 120;
              MOVE     : integer := 4;
              SIM_PLAY : boolean := false );
    Port ( CLK      : in  STD_LOGIC;
           RST      : in  STD_LOGIC;
           tick     : in  STD_LOGIC;
           btn      : in  STD_LOGIC_VECTOR (4 downto 0);
           solo     : in  STD_LOGIC;
           linked   : in  STD_LOGIC;
           rx_total : in  unsigned (7 downto 0);
           rx_state : in  STD_LOGIC_VECTOR (2 downto 0);
           rx_new   : in  STD_LOGIC;
           tx_total : out unsigned (7 downto 0);
           tx_state : out STD_LOGIC_VECTOR (2 downto 0);
           -- fm_phys
           spawn    : out STD_LOGIC;
           spawn_x  : out unsigned (9 downto 0);
           spawn_lv : out unsigned (3 downto 0);
           clear    : out STD_LOGIC;
           merge    : in  STD_LOGIC;
           merge_lv : in  unsigned (3 downto 0);
           danger   : in  STD_LOGIC;
           full     : in  STD_LOGIC;
           run      : out STD_LOGIC;                               -- 0 = 物理停住
           -- 畫面
           state    : out STD_LOGIC_VECTOR (2 downto 0);
           cursor_x : out unsigned (9 downto 0);
           cur_lv   : out unsigned (3 downto 0);
           next_lv  : out unsigned (3 downto 0);
           can_drop : out STD_LOGIC;
           warn     : out STD_LOGIC;
           pend     : out unsigned (7 downto 0);                   -- 還沒掉下來的垃圾
           score    : out unsigned (15 downto 0);
           best_lv  : out unsigned (3 downto 0));
end duel_game;

architecture Behavioral of duel_game is
    constant CENTER : integer := (BOX_L + BOX_R) / 2;

    type lv_table is array (0 to 7) of integer;
    constant RND_LV  : lv_table := (0, 0, 0, 1, 1, 2, 2, 3);
    constant GARB_LV : lv_table := (0, 0, 0, 1, 1, 1, 2, 2);
    -- 垃圾最大是 L2: 以它的半徑留邊, 換成哪一級都不會卡進牆裡
    constant GARB_L  : integer := BOX_L + RADIUS(2);
    constant GARB_W  : integer := BOX_R - BOX_L - 2 * RADIUS(2);

    function reset_state return duel_state is
    begin
        if SIM_PLAY then
            return G_PLAY;
        end if;
        return G_WAIT;
    end function;

    signal st, nxt    : duel_state;
    signal playing    : STD_LOGIC;
    signal run_i      : STD_LOGIC;
    signal start      : STD_LOGIC;
    signal seen_play  : STD_LOGIC;
    signal gone       : STD_LOGIC;
    signal dead       : STD_LOGIC;

    signal btn_prev   : STD_LOGIC_VECTOR (4 downto 0);
    signal press_c    : STD_LOGIC;
    signal press_u    : STD_LOGIC;
    signal lfsr       : STD_LOGIC_VECTOR (15 downto 0);

    signal cur        : unsigned (9 downto 0);
    signal moved      : integer range 0 to 1023;
    signal lo, hi     : integer range 0 to 1023;
    signal cur_r      : unsigned (3 downto 0);
    signal next_r     : unsigned (3 downto 0);
    signal cool_cnt   : integer range 0 to COOL;
    signal gcool      : integer range 0 to GGAP;
    signal ready      : STD_LOGIC;
    signal drop       : STD_LOGIC;
    signal gdrop      : STD_LOGIC;
    signal gx_mul     : unsigned (18 downto 0);
    signal spawn_r    : STD_LOGIC;
    signal sx_r       : unsigned (9 downto 0);
    signal slv_r      : unsigned (3 downto 0);
    signal clear_r    : STD_LOGIC;

    signal total_r    : unsigned (7 downto 0);
    signal last_rx    : unsigned (7 downto 0);
    signal take       : STD_LOGIC;
    signal delta      : unsigned (7 downto 0);
    signal pend_r     : unsigned (7 downto 0);
    signal pend_sum   : unsigned (8 downto 0);

    signal score_r    : unsigned (15 downto 0);
    signal score_add  : unsigned (16 downto 0);
    signal max_r      : unsigned (3 downto 0);
    signal merged_lv  : unsigned (3 downto 0);
    signal dcnt       : integer range 0 to OVER_T;
begin
    ---------------------------------------------------------------- 按鈕 / 亂數
    btn_prev_reg: process(CLK, RST)
        begin
            if RST = '0' then
                btn_prev <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if tick = '1' then
                    btn_prev <= btn;
                end if;
            end if;
        end process;

    press_c <= tick and btn(B_C) and not btn_prev(B_C);
    press_u <= tick and btn(B_U) and not btn_prev(B_U);

    -- 一直跑的 LFSR: 取值的時間點由兩位玩家決定, 兩塊板不會出現一樣的順序
    lfsr_reg: process(CLK, RST)
        begin
            if RST = '0' then
                lfsr <= x"BEEF";
            elsif CLK'event and CLK = '1' then
                lfsr <= lfsr(14 downto 0) & (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
            end if;
        end process;

    ---------------------------------------------------------------- 對戰狀態
    playing <= '1' when st = G_PLAY else '0';
    run_i   <= playing and (solo or linked);

    seen_flag: process(CLK, RST)
        begin
            if RST = '0' then
                seen_play <= '0';
            elsif CLK'event and CLK = '1' then
                if playing = '0' then
                    seen_play <= '0';
                elsif rx_new = '1' and rx_state = G_PLAY then
                    seen_play <= '1';
                end if;
            end if;
        end process;

    gone_flag: process(CLK, RST)
        begin
            if RST = '0' then
                gone <= '0';
            elsif CLK'event and CLK = '1' then
                if playing = '0' or solo = '1' then
                    gone <= '0';
                elsif rx_new = '1' and (rx_state = G_WAIT or (rx_state = G_READY and seen_play = '1')) then
                    gone <= '1';
                end if;
            end if;
        end process;

    dead <= '1' when run_i = '1' and dcnt = OVER_T else '0';

    nxt <= G_READY when st = G_WAIT and press_u = '1' else
           G_PLAY  when st = G_READY and solo = '1' else
           G_PLAY  when st = G_READY and linked = '1' and (rx_state = G_READY or rx_state = G_PLAY) else
           G_WAIT  when st = G_PLAY and gone = '1' else
           G_LOSE  when st = G_PLAY and dead = '1' else
           G_WIN   when st = G_PLAY and solo = '0' and linked = '1' and rx_state = G_LOSE else
           G_READY when st = G_LOSE and press_u = '1' and (solo = '1' or linked = '0' or rx_state /= G_PLAY) else
           G_READY when st = G_WIN and press_u = '1' else
           st;

    st_reg: process(CLK, RST)
        begin
            if RST = '0' then
                st <= reset_state;
            elsif CLK'event and CLK = '1' then
                if tick = '1' then
                    st <= nxt;
                end if;
            end if;
        end process;

    start <= '1' when tick = '1' and nxt = G_PLAY and st /= G_PLAY else '0';

    ---------------------------------------------------------------- 游標
    lo <= BOX_L + RADIUS(to_integer(cur_r));
    hi <= BOX_R - RADIUS(to_integer(cur_r));

    moved <= to_integer(cur) - MOVE when btn(B_L) = '1' and btn(B_R) = '0' and to_integer(cur) >= MOVE else
             to_integer(cur) + MOVE when btn(B_R) = '1' and btn(B_L) = '0' else
             to_integer(cur);

    -- 換成比較大的那顆後也要夾一次, 所以每個 tick 都夾
    cur_reg: process(CLK, RST)
        begin
            if RST = '0' then
                cur <= to_unsigned(CENTER, 10);
            elsif CLK'event and CLK = '1' then
                if start = '1' then
                    cur <= to_unsigned(CENTER, 10);
                elsif tick = '1' and run_i = '1' then
                    if moved < lo then
                        cur <= to_unsigned(lo, 10);
                    elsif moved > hi then
                        cur <= to_unsigned(hi, 10);
                    else
                        cur <= to_unsigned(moved, 10);
                    end if;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 放下 / 垃圾
    ready <= '1' when cool_cnt = 0 and run_i = '1' and full = '0' else '0';
    drop  <= press_c and ready;
    gdrop <= '1' when tick = '1' and run_i = '1' and gone = '0' and pend_r /= 0 and full = '0' and
                      gcool = 0 and drop = '0' else '0';

    cool_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                cool_cnt <= 0;
            elsif CLK'event and CLK = '1' then
                if start = '1' then
                    cool_cnt <= 0;
                elsif drop = '1' then
                    cool_cnt <= COOL;
                elsif tick = '1' and run_i = '1' and cool_cnt /= 0 then
                    cool_cnt <= cool_cnt - 1;
                end if;
            end if;
        end process;

    gcool_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                gcool <= 0;
            elsif CLK'event and CLK = '1' then
                if drop = '1' or gdrop = '1' then
                    gcool <= GGAP - 1;
                elsif tick = '1' and run_i = '1' and gcool /= 0 then
                    gcool <= gcool - 1;
                end if;
            end if;
        end process;

    spawn_pulse: process(CLK, RST)
        begin
            if RST = '0' then
                spawn_r <= '0';
            elsif CLK'event and CLK = '1' then
                spawn_r <= drop or gdrop;
            end if;
        end process;

    -- 0..511 的亂數乘上寬度再除以 512, 均勻落在箱子裡, 不用取餘數
    gx_mul <= unsigned(lfsr(8 downto 0)) * to_unsigned(GARB_W, 10);

    spawn_x_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sx_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if drop = '1' then
                    sx_r <= cur;
                elsif gdrop = '1' then
                    sx_r <= gx_mul(18 downto 9) + GARB_L;
                end if;
            end if;
        end process;

    spawn_lv_reg: process(CLK, RST)
        begin
            if RST = '0' then
                slv_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if drop = '1' then
                    slv_r <= cur_r;
                elsif gdrop = '1' then
                    slv_r <= to_unsigned(GARB_LV(to_integer(unsigned(lfsr(15 downto 13)))), 4);
                end if;
            end if;
        end process;

    cur_lv_reg: process(CLK, RST)
        begin
            if RST = '0' then
                cur_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if start = '1' then
                    cur_r <= (others => '0');
                elsif drop = '1' then
                    cur_r <= next_r;
                end if;
            end if;
        end process;

    next_lv_reg: process(CLK, RST)
        begin
            if RST = '0' then
                next_r <= to_unsigned(1, 4);
            elsif CLK'event and CLK = '1' then
                if start = '1' or drop = '1' then
                    next_r <= to_unsigned(RND_LV(to_integer(unsigned(lfsr(2 downto 0)))), 4);
                end if;
            end if;
        end process;

    clear_pulse: process(CLK, RST)
        begin
            if RST = '0' then
                clear_r <= '0';
            elsif CLK'event and CLK = '1' then
                clear_r <= start;
            end if;
        end process;

    ---------------------------------------------------------------- 攻擊 (送出)
    -- 離開 WIN / LOSE 之後才歸零, 歸零一定和「不是 PLAY」的狀態一起送出去, 對方不會拿它來相減
    total_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                total_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if st = G_WAIT or st = G_READY then
                    total_r <= (others => '0');
                elsif merge = '1' and playing = '1' then
                    total_r <= total_r + ATTACK(to_integer(merge_lv));
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 攻擊 (收下)
    take  <= '1' when tick = '1' and run_i = '1' and solo = '0' and gone = '0' and rx_state = G_PLAY else '0';
    delta <= rx_total - last_rx when take = '1' else (others => '0');

    last_reg: process(CLK, RST)
        begin
            if RST = '0' then
                last_rx <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if playing = '0' then
                    last_rx <= (others => '0');
                elsif take = '1' then
                    last_rx <= rx_total;
                end if;
            end if;
        end process;

    pend_sum <= resize(pend_r, 9) + delta - 1 when gdrop = '1' else
                resize(pend_r, 9) + delta;

    pend_reg: process(CLK, RST)
        begin
            if RST = '0' then
                pend_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if playing = '0' then
                    pend_r <= (others => '0');
                elsif pend_sum(8) = '1' then
                    pend_r <= (others => '1');
                else
                    pend_r <= pend_sum(7 downto 0);
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 分數 / 結束
    score_add <= resize(score_r, 17) + POINTS(to_integer(merge_lv));

    score_reg: process(CLK, RST)
        begin
            if RST = '0' then
                score_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if start = '1' then
                    score_r <= (others => '0');
                elsif merge = '1' then
                    if score_add(16) = '1' then
                        score_r <= (others => '1');
                    else
                        score_r <= score_add(15 downto 0);
                    end if;
                end if;
            end if;
        end process;

    -- 最大的兩顆合成會一起消失, 不會變成更高一級
    merged_lv <= merge_lv when merge_lv = MAX_LV else merge_lv + 1;

    max_reg: process(CLK, RST)
        begin
            if RST = '0' then
                max_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if start = '1' then
                    max_r <= (others => '0');
                elsif merge = '1' and merged_lv > max_r then
                    max_r <= merged_lv;
                elsif drop = '1' and cur_r > max_r then
                    max_r <= cur_r;
                end if;
            end if;
        end process;

    danger_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                dcnt <= 0;
            elsif CLK'event and CLK = '1' then
                if playing = '0' then
                    dcnt <= 0;
                elsif tick = '1' and run_i = '1' then
                    if danger = '0' and full = '0' then
                        dcnt <= 0;
                    elsif dcnt /= OVER_T then
                        dcnt <= dcnt + 1;
                    end if;
                end if;
            end if;
        end process;

    tx_total <= total_r;
    tx_state <= G_WAIT when solo = '1' else st;
    spawn    <= spawn_r;
    spawn_x  <= sx_r;
    spawn_lv <= slv_r;
    clear    <= clear_r;
    run      <= run_i;
    state    <= st;
    cursor_x <= cur;
    cur_lv   <= cur_r;
    next_lv  <= next_r;
    can_drop <= ready;
    warn     <= '1' when dcnt /= 0 else '0';
    pend     <= pend_r;
    score    <= score_r;
    best_lv  <= max_r;
end Behavioral;
