----------------------------------------------------------------------------------
-- Module Name: fm_game - Behavioral
-- Description: I2C slave 0x42 = 遊戲引擎: 收按鈕、管遊戲規則, 物理交給 fm_phys
--   暫存器 (見 fm_pkg):
--     寫 0x00 = 按鈕 (bit 0 C 放下, 1 U 重開, 3 L, 4 R); 控制器 (master M1) 每個 frame 寫一次
--     寫 0x01 = 遠端指令 (bit 同按鈕), 給 Zynq PS 的硬體 I2C master (電腦鍵盤) 用; 讀 0x01 = 最後一個指令
--     讀 0x10 / 0x11 = 分數高 / 低, 0x12 = {結束, 警戒, 箱子滿, 0, 最高等級}, 0x13 = {目前等級, 下一顆等級}
--     讀 0x1F = 0xA5 (裝置 ID)
--   按鈕只在 tick (每 frame) 看一次: 機械彈跳比一個 frame 短, 自然被濾掉; 按下 = 上一個 tick 沒按、這次有按
--   遠端指令不能寫進 0x00: M1 每個 frame 都會把 0x00 蓋成實體按鈕, PS 寫的值撐不到下一個 tick;
--     所以另開 0x01, 寫一次就當作「按住 RHOLD 個 tick」, 和實體按鈕 OR 起來;
--     電腦鍵盤按住不放時會一直重送, RHOLD 比重送間隔長, 游標就會連續移動
--   BTN_TOUT 個 frame 都沒收到按鈕 (線拔掉、master 一直 NACK), 就當作全部放開,
--     不然拔線那一刻剛好按著左, 游標會一直往左跑
--   規則: L / R 移動游標 (不讓游標上的那顆超出箱子), C 放下 (之後冷卻 COOL 個 frame),
--     下一顆隨機 0..3 級 (小的機率高); 合成依兩顆的等級加分;
--     警戒: 有放下超過 1 秒的頂端高過警戒線 (fm_phys 判斷), 連續 OVER_T 個 frame 就結束, U 重開
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

entity fm_game is
    Generic ( FILT     : integer := 8;
              TOUT     : integer := 65000;
              BTN_TOUT : integer := 8;
              COOL     : integer := 24;
              OVER_T   : integer := 120;
              MOVE     : integer := 4;
              RHOLD    : integer := 6 );
    Port ( CLK      : in  STD_LOGIC;
           RST      : in  STD_LOGIC;
           tick     : in  STD_LOGIC;
           scl_in   : in  STD_LOGIC;
           sda_in   : in  STD_LOGIC;
           sda_low  : out STD_LOGIC;
           sel      : out STD_LOGIC;
           spawn    : out STD_LOGIC;
           spawn_x  : out unsigned (9 downto 0);
           spawn_lv : out unsigned (3 downto 0);
           clear    : out STD_LOGIC;
           merge    : in  STD_LOGIC;
           merge_lv : in  unsigned (3 downto 0);
           danger   : in  STD_LOGIC;
           full     : in  STD_LOGIC;
           cursor_x : out unsigned (9 downto 0);
           cur_lv   : out unsigned (3 downto 0);
           next_lv  : out unsigned (3 downto 0);
           can_drop : out STD_LOGIC;
           over     : out STD_LOGIC;
           warn     : out STD_LOGIC;
           score    : out unsigned (15 downto 0);
           best_lv  : out unsigned (3 downto 0);
           btn      : out STD_LOGIC_VECTOR (7 downto 0);
           remote_n : out unsigned (7 downto 0));
end fm_game;

architecture Behavioral of fm_game is
    constant CENTER : integer := (BOX_L + BOX_R) / 2;

    -- 下一顆的等級: 0 級 3/8, 1、2 級各 2/8, 3 級 1/8
    type lv_table is array (0 to 7) of integer;
    constant RND_LV : lv_table := (0, 0, 0, 1, 1, 2, 2, 3);

    signal wr_en      : STD_LOGIC;
    signal wr_reg     : STD_LOGIC_VECTOR (7 downto 0);
    signal wr_data    : STD_LOGIC_VECTOR (7 downto 0);
    signal rd_reg     : STD_LOGIC_VECTOR (7 downto 0);
    signal rd_data    : STD_LOGIC_VECTOR (7 downto 0);

    signal btn_r      : STD_LOGIC_VECTOR (7 downto 0);
    signal btn_age    : integer range 0 to BTN_TOUT;
    signal btn_now    : STD_LOGIC_VECTOR (7 downto 0);
    signal rem_r      : STD_LOGIC_VECTOR (7 downto 0);
    signal rem_age    : integer range 0 to RHOLD;
    signal rem_cnt    : unsigned (7 downto 0);
    signal rem_wr     : STD_LOGIC;
    signal btn_hw     : STD_LOGIC_VECTOR (7 downto 0);
    signal rem_now    : STD_LOGIC_VECTOR (7 downto 0);
    signal btn_prev   : STD_LOGIC_VECTOR (7 downto 0);
    signal press_c    : STD_LOGIC;
    signal press_u    : STD_LOGIC;
    signal lfsr       : STD_LOGIC_VECTOR (15 downto 0);

    signal cur        : unsigned (9 downto 0);
    signal moved      : integer range 0 to 1023;
    signal lo, hi     : integer range 0 to 1023;
    signal cur_r      : unsigned (3 downto 0);
    signal next_r     : unsigned (3 downto 0);
    signal cool_cnt   : integer range 0 to COOL;
    signal over_r     : STD_LOGIC;
    signal ready      : STD_LOGIC;
    signal drop       : STD_LOGIC;
    signal spawn_r    : STD_LOGIC;
    signal sx_r       : unsigned (9 downto 0);
    signal slv_r      : unsigned (3 downto 0);
    signal clear_r    : STD_LOGIC;
    signal score_r    : unsigned (15 downto 0);
    signal score_add  : unsigned (16 downto 0);
    signal max_r      : unsigned (3 downto 0);
    signal merged_lv  : unsigned (3 downto 0);
    signal dcnt       : integer range 0 to OVER_T;
    signal warn_r     : STD_LOGIC;
begin
    slave: entity work.i2c_slave
        generic map ( ADDR => GAME_ADDR, FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => RST,
                   scl_in  => scl_in,
                   sda_in  => sda_in,
                   sda_low => sda_low,
                   wr_en   => wr_en,
                   wr_reg  => wr_reg,
                   wr_data => wr_data,
                   rd_reg  => rd_reg,
                   rd_data => rd_data,
                   sel     => sel );

    rd_data <= btn_r                                          when unsigned(rd_reg) = REG_BTN else
               rem_r                                          when unsigned(rd_reg) = REG_REMOTE else
               STD_LOGIC_VECTOR(score_r(15 downto 8))         when unsigned(rd_reg) = REG_SCORE else
               STD_LOGIC_VECTOR(score_r(7 downto 0))          when unsigned(rd_reg) = REG_SCORE + 1 else
               over_r & warn_r & full & '0' & STD_LOGIC_VECTOR(max_r)
                                                              when unsigned(rd_reg) = REG_SCORE + 2 else
               STD_LOGIC_VECTOR(cur_r) & STD_LOGIC_VECTOR(next_r) when unsigned(rd_reg) = REG_SCORE + 3 else
               x"A5"                                          when unsigned(rd_reg) = REG_ID else
               x"00";

    ---------------------------------------------------------------- 按鈕
    btn_reg: process(CLK, RST)
        begin
            if RST = '0' then
                btn_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if wr_en = '1' and unsigned(wr_reg) = REG_BTN then
                    btn_r <= wr_data;
                end if;
            end if;
        end process;

    btn_age_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                btn_age <= BTN_TOUT;
            elsif CLK'event and CLK = '1' then
                if wr_en = '1' and unsigned(wr_reg) = REG_BTN then
                    btn_age <= 0;
                elsif tick = '1' and btn_age /= BTN_TOUT then
                    btn_age <= btn_age + 1;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 遠端指令 (PS 的硬體 I2C master)
    rem_wr <= '1' when wr_en = '1' and unsigned(wr_reg) = REG_REMOTE else '0';

    rem_reg: process(CLK, RST)
        begin
            if RST = '0' then
                rem_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if rem_wr = '1' then
                    rem_r <= wr_data;
                end if;
            end if;
        end process;

    rem_age_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                rem_age <= 0;
            elsif CLK'event and CLK = '1' then
                if rem_wr = '1' then
                    rem_age <= RHOLD;
                elsif tick = '1' and rem_age /= 0 then
                    rem_age <= rem_age - 1;
                end if;
            end if;
        end process;

    -- 收到幾個遠端指令 (畫面顯示, 證明 PS 的寫入真的進到這個 slave)
    rem_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                rem_cnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if rem_wr = '1' then
                    rem_cnt <= rem_cnt + 1;
                end if;
            end if;
        end process;

    btn_hw  <= btn_r when btn_age /= BTN_TOUT else (others => '0');
    rem_now <= rem_r when rem_age /= 0 else (others => '0');
    btn_now <= btn_hw or rem_now;

    btn_prev_reg: process(CLK, RST)
        begin
            if RST = '0' then
                btn_prev <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if tick = '1' then
                    btn_prev <= btn_now;
                end if;
            end if;
        end process;

    press_c <= tick and btn_now(B_C) and not btn_prev(B_C);
    press_u <= tick and btn_now(B_U) and not btn_prev(B_U);

    -- 一直跑的 LFSR: 放下的時間點由玩家決定, 取出來的值就夠亂
    lfsr_reg: process(CLK, RST)
        begin
            if RST = '0' then
                lfsr <= x"BEEF";
            elsif CLK'event and CLK = '1' then
                lfsr <= lfsr(14 downto 0) & (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
            end if;
        end process;

    ---------------------------------------------------------------- 游標
    lo <= BOX_L + RADIUS(to_integer(cur_r));
    hi <= BOX_R - RADIUS(to_integer(cur_r));

    moved <= to_integer(cur) - MOVE when btn_now(B_L) = '1' and btn_now(B_R) = '0' and to_integer(cur) >= MOVE else
             to_integer(cur) + MOVE when btn_now(B_R) = '1' and btn_now(B_L) = '0' else
             to_integer(cur);

    -- 換成比較大的那顆後也要夾一次, 所以每個 tick 都夾
    cur_reg: process(CLK, RST)
        begin
            if RST = '0' then
                cur <= to_unsigned(CENTER, 10);
            elsif CLK'event and CLK = '1' then
                if press_u = '1' then
                    cur <= to_unsigned(CENTER, 10);
                elsif tick = '1' then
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

    ---------------------------------------------------------------- 放下
    ready <= '1' when cool_cnt = 0 and over_r = '0' and full = '0' else '0';
    drop  <= press_c and ready;

    cool_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                cool_cnt <= 0;
            elsif CLK'event and CLK = '1' then
                if press_u = '1' then
                    cool_cnt <= 0;
                elsif drop = '1' then
                    cool_cnt <= COOL;
                elsif tick = '1' and cool_cnt /= 0 then
                    cool_cnt <= cool_cnt - 1;
                end if;
            end if;
        end process;

    spawn_pulse: process(CLK, RST)
        begin
            if RST = '0' then
                spawn_r <= '0';
            elsif CLK'event and CLK = '1' then
                spawn_r <= drop;
            end if;
        end process;

    spawn_x_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sx_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if drop = '1' then
                    sx_r <= cur;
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
                end if;
            end if;
        end process;

    cur_lv_reg: process(CLK, RST)
        begin
            if RST = '0' then
                cur_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if press_u = '1' then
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
                if press_u = '1' or drop = '1' then
                    next_r <= to_unsigned(RND_LV(to_integer(unsigned(lfsr(2 downto 0)))), 4);
                end if;
            end if;
        end process;

    clear_pulse: process(CLK, RST)
        begin
            if RST = '0' then
                clear_r <= '0';
            elsif CLK'event and CLK = '1' then
                clear_r <= press_u;
            end if;
        end process;

    ---------------------------------------------------------------- 分數 / 結束
    score_add <= resize(score_r, 17) + POINTS(to_integer(merge_lv));

    score_reg: process(CLK, RST)
        begin
            if RST = '0' then
                score_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if press_u = '1' then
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
                if press_u = '1' then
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
                if press_u = '1' then
                    dcnt <= 0;
                elsif tick = '1' and over_r = '0' then
                    if danger = '0' then
                        dcnt <= 0;
                    elsif dcnt /= OVER_T then
                        dcnt <= dcnt + 1;
                    end if;
                end if;
            end if;
        end process;

    over_flag: process(CLK, RST)
        begin
            if RST = '0' then
                over_r <= '0';
            elsif CLK'event and CLK = '1' then
                if press_u = '1' then
                    over_r <= '0';
                elsif tick = '1' and danger = '1' and dcnt = OVER_T - 1 then
                    over_r <= '1';
                end if;
            end if;
        end process;

    spawn    <= spawn_r;
    spawn_x  <= sx_r;
    spawn_lv <= slv_r;
    clear    <= clear_r;
    cursor_x <= cur;
    cur_lv   <= cur_r;
    next_lv  <= next_r;
    can_drop <= ready;
    over     <= over_r;
    warn_r   <= '1' when dcnt /= 0 else '0';
    warn     <= warn_r;
    score    <= score_r;
    best_lv  <= max_r;
    btn      <= btn_now;
    remote_n <= rem_cnt;
end Behavioral;
