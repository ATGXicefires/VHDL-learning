----------------------------------------------------------------------------------
-- Module Name: pingpong16 - Behavioral
-- Description: 兩塊板子接成 16 格球道的 LED 來回擊球, 由 LED_PingPong/led_pingpong.vhd 改寫
--   只在主機板上真正運作, 從機板只是遠端的「1 顆按鍵 + 8 顆 LED」,
--   所以比分只有一份, 兩塊板子顯示的比分不可能對不起來
--
--   球道: ball(0) = 主機 LD0 (主機玩家守), ball(15) = 從機 LD0 (從機玩家守),
--         兩塊板子在 LD7 相接; 兩位玩家都用自己板子的 BTND
--
--   架構:
--     btn_m / btn_s -> 2 級 FF 同步 -> 每 10 ms 取樣 -> press_m / press_s (1 CLK 脈衝)
--     step_cnt / step_max -> step_tick (球走一格) -> 判定 hit / early / miss
--     state (SERVE -> PLAY -> SCORE -> SERVE | OVER)
--     ball (16 bit one-hot) / bar_s / bar_m (4 bit 分數條) -> led_r (16 bit) -> led_m / led_s
--
--   規則和原版相同: 得分方發球, 太早按或漏接失分, 先得 4 分獲勝, 贏家按鍵開新局
--   run = '0' (斷線) 時遊戲凍結: 球停住, 按鍵不算, 接回後從原處繼續
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.std_logic_arith.all;
use IEEE.std_logic_unsigned.all;

entity pingpong16 is
    Generic ( CLK_FREQ : integer := 100_000_000 );                 -- 系統時脈 (Hz)
    Port ( CLK   : in  STD_LOGIC;
           RST   : in  STD_LOGIC;
           run   : in  STD_LOGIC;                                  -- '1' = 連線正常
           btn_m : in  STD_LOGIC;                                  -- 主機玩家 (守 ball(0))
           btn_s : in  STD_LOGIC;                                  -- 從機玩家 (守 ball(15))
           led_m : out STD_LOGIC_VECTOR (7 downto 0);             -- 主機板 LD7..LD0
           led_s : out STD_LOGIC_VECTOR (7 downto 0));            -- 從機板 LD7..LD0
end pingpong16;

architecture Behavioral of pingpong16 is
    type state_type is (SERVE, PLAY, SCORE, OVER);
    signal state : state_type;

    constant BM : integer := 0;
    constant BS : integer := 1;

    constant SAMP_MAX   : integer := CLK_FREQ / 100 - 1;
    -- 格數是原版的 2 倍, 每格時間減半, 球走完全程的時間和原版一樣
    constant STEP_INIT  : integer := CLK_FREQ / 8;
    -- 最快一格 1/12 s: 再快人的反應就跟不上擊球窗口了
    constant STEP_MIN   : integer := CLK_FREQ / 12;
    constant SHOW_MAX   : integer := CLK_FREQ - 1;
    constant BLINK_MAX  : integer := CLK_FREQ / 2 - 1;

    signal btn_raw   : STD_LOGIC_VECTOR (1 downto 0);
    signal btn_meta  : STD_LOGIC_VECTOR (1 downto 0);
    signal btn_sync  : STD_LOGIC_VECTOR (1 downto 0);
    signal samp_cnt  : STD_LOGIC_VECTOR (23 downto 0);
    signal samp_tick : STD_LOGIC;
    signal btn_q     : STD_LOGIC_VECTOR (1 downto 0);
    signal press_m   : STD_LOGIC;
    signal press_s   : STD_LOGIC;
    signal press_srv : STD_LOGIC;                                  -- 發球方 (= 上一分得分方) 按鍵

    signal step_cnt  : STD_LOGIC_VECTOR (26 downto 0);
    signal step_max  : STD_LOGIC_VECTOR (26 downto 0);
    signal step_next : STD_LOGIC_VECTOR (26 downto 0);
    signal step_tick : STD_LOGIC;

    signal ball      : STD_LOGIC_VECTOR (15 downto 0);            -- one-hot, bit 0 = 主機 LD0
    signal dir       : STD_LOGIC;                                  -- '1' = 往從機那端
    signal server    : STD_LOGIC;                                  -- '1' = 從機發球

    signal hit_m, hit_s     : STD_LOGIC;
    signal early_m, early_s : STD_LOGIC;
    signal miss_m, miss_s   : STD_LOGIC;
    signal hit              : STD_LOGIC;
    signal point_m, point_s : STD_LOGIC;                           -- 主機 / 從機得分

    -- 照主機板的視角排: bar_s 接 LD7..LD4 從 LD7 往下長, bar_m 接 LD3..LD0 從 LD0 往上長
    signal bar_s     : STD_LOGIC_VECTOR (3 downto 0);
    signal bar_m     : STD_LOGIC_VECTOR (3 downto 0);
    signal game_end  : STD_LOGIC;
    signal new_game  : STD_LOGIC;

    signal show_cnt  : STD_LOGIC_VECTOR (26 downto 0);
    signal show_done : STD_LOGIC;
    signal blink_cnt : STD_LOGIC_VECTOR (26 downto 0);
    signal blink_slow : STD_LOGIC;                                 -- 2 Hz
    signal blink_fast : STD_LOGIC;                                 -- 4 Hz

    signal mask_s    : STD_LOGIC_VECTOR (3 downto 0);
    signal mask_m    : STD_LOGIC_VECTOR (3 downto 0);
    signal score_v   : STD_LOGIC_VECTOR (7 downto 0);
    signal led_r     : STD_LOGIC_VECTOR (15 downto 0);            -- 7..0 = 主機, 15..8 = 從機 (倒過來)
begin
    btn_raw <= btn_s & btn_m;

    -- 主機按鍵與 CLK 非同步, 2 級 FF 避免亞穩態擴散到遊戲邏輯
    sync_meta: process(CLK, RST)
        begin
            if RST = '0' then
                btn_meta <= "00";
            elsif CLK'event and CLK = '1' then
                btn_meta <= btn_raw;
            end if;
        end process;

    sync_reg: process(CLK, RST)
        begin
            if RST = '0' then
                btn_sync <= "00";
            elsif CLK'event and CLK = '1' then
                btn_sync <= btn_meta;
            end if;
        end process;

    samp_div: process(CLK, RST)
        begin
            if RST = '0' then
                samp_cnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if samp_cnt >= SAMP_MAX then
                    samp_cnt <= (others => '0');
                else
                    samp_cnt <= samp_cnt + '1';
                end if;
            end if;
        end process;

    samp_tick <= '1' when samp_cnt = SAMP_MAX else '0';

    -- 只在 10 ms 取樣一次: 彈跳 (通常 < 5 ms) 夾在兩次取樣之間, 不會被當成多次按下
    -- 斷線時照樣更新, 接回來時才不會把斷線前的舊狀態當成一次新的按下
    btn_prev: process(CLK, RST)
        begin
            if RST = '0' then
                btn_q <= "00";
            elsif CLK'event and CLK = '1' then
                if samp_tick = '1' then
                    btn_q <= btn_sync;
                end if;
            end if;
        end process;

    press_m <= run and samp_tick and btn_sync(BM) and not btn_q(BM);
    press_s <= run and samp_tick and btn_sync(BS) and not btn_q(BS);

    -- 得分方發下一球, 所以遊戲結束時 server 也正好是贏家: 發球和開新局都看同一顆鍵
    press_srv <= press_s when server = '1' else press_m;

    -- 判定: 只有球朝自己飛來時按鍵才有作用, 球飛走時亂按不算犯規
    hit_s   <= '1' when state = PLAY and dir = '1' and ball(15) = '1' and press_s = '1' else '0';
    hit_m   <= '1' when state = PLAY and dir = '0' and ball(0)  = '1' and press_m = '1' else '0';
    early_s <= '1' when state = PLAY and dir = '1' and ball(15) = '0' and press_s = '1' else '0';
    early_m <= '1' when state = PLAY and dir = '0' and ball(0)  = '0' and press_m = '1' else '0';
    miss_s  <= '1' when state = PLAY and dir = '1' and ball(15) = '1' and step_tick = '1'
                        and press_s = '0' else '0';
    miss_m  <= '1' when state = PLAY and dir = '0' and ball(0)  = '1' and step_tick = '1'
                        and press_m = '0' else '0';

    hit     <= hit_s or hit_m;
    point_m <= early_s or miss_s;
    point_s <= early_m or miss_m;

    -- 擊中時歸 0: 打回去之後要給對方完整一格的時間, 不能沿用打之前剩下的計數
    -- 斷線時保持不動 (不歸 0), 接回後這一格剩下的時間照算
    step_div: process(CLK, RST)
        begin
            if RST = '0' then
                step_cnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state /= PLAY or hit = '1' or step_cnt >= step_max then
                    step_cnt <= (others => '0');
                elsif run = '1' then
                    step_cnt <= step_cnt + '1';
                end if;
            end if;
        end process;

    step_tick <= '1' when state = PLAY and run = '1' and step_cnt >= step_max else '0';

    -- 每次加速 1/16 (原版 1/8): 初速只有原版一半, 用原版的比例只要 4 球就到最快
    step_next <= step_max - ("0000" & step_max(26 downto 4));

    -- 離開 PLAY 就回初速, 所以失分後下一球從頭開始加速
    speed_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                step_max <= conv_std_logic_vector(STEP_INIT, 27);
            elsif CLK'event and CLK = '1' then
                if state /= PLAY then
                    step_max <= conv_std_logic_vector(STEP_INIT, 27);
                elsif hit = '1' then
                    if step_next < STEP_MIN then
                        step_max <= conv_std_logic_vector(STEP_MIN, 27);
                    else
                        step_max <= step_next;
                    end if;
                end if;
            end if;
        end process;

    -- 球在端點時這一拍不移位: miss 由 state 轉去 SCORE; 擊中和 step_tick 同拍時
    -- dir 還沒反向, 若照舊移位, 唯一的 '1' 會被移出去, 球就消失了
    ball_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                ball <= x"0001";
            elsif CLK'event and CLK = '1' then
                if state = SERVE then
                    if server = '1' then
                        ball <= x"8000";
                    else
                        ball <= x"0001";
                    end if;
                elsif step_tick = '1' and hit = '0' and miss_s = '0' and miss_m = '0' then
                    if dir = '1' then
                        ball <= ball(14 downto 0) & '0';
                    else
                        ball <= '0' & ball(15 downto 1);
                    end if;
                end if;
            end if;
        end process;

    dir_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                dir <= '1';
            elsif CLK'event and CLK = '1' then
                if state = SERVE then
                    dir <= not server;
                elsif hit = '1' then
                    dir <= not dir;
                end if;
            end if;
        end process;

    -- 開新局時不重設, 上一局贏家先發; 開機由主機先發
    server_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                server <= '0';
            elsif CLK'event and CLK = '1' then
                if point_s = '1' then
                    server <= '1';
                elsif point_m = '1' then
                    server <= '0';
                end if;
            end if;
        end process;

    new_game <= '1' when state = OVER and press_srv = '1' else '0';

    bar_s_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                bar_s <= "0000";
            elsif CLK'event and CLK = '1' then
                if new_game = '1' then
                    bar_s <= "0000";
                elsif point_s = '1' then
                    bar_s <= '1' & bar_s(3 downto 1);
                end if;
            end if;
        end process;

    bar_m_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                bar_m <= "0000";
            elsif CLK'event and CLK = '1' then
                if new_game = '1' then
                    bar_m <= "0000";
                elsif point_m = '1' then
                    bar_m <= bar_m(2 downto 0) & '1';
                end if;
            end if;
        end process;

    -- 分數條長到另一端 (第 4 分) 就結束: 獲勝分數由分數條長度 (半邊 4 顆 LED) 決定
    game_end <= bar_s(0) or bar_m(3);

    -- 斷線時停住, 比分不會在對方看不到的時候顯示完
    show_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                show_cnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state /= SCORE then
                    show_cnt <= (others => '0');
                elsif run = '1' then
                    show_cnt <= show_cnt + '1';
                end if;
            end if;
        end process;

    show_done <= '1' when run = '1' and show_cnt = SHOW_MAX else '0';

    fsm: process(CLK, RST)
        begin
            if RST = '0' then
                state <= SERVE;
            elsif CLK'event and CLK = '1' then
                case state is
                    when SERVE =>
                        if press_srv = '1' then
                            state <= PLAY;
                        end if;
                    when PLAY =>
                        if point_s = '1' or point_m = '1' then
                            state <= SCORE;
                        end if;
                    when SCORE =>
                        if show_done = '1' then
                            if game_end = '1' then
                                state <= OVER;
                            else
                                state <= SERVE;
                            end if;
                        end if;
                    when OVER =>
                        if new_game = '1' then
                            state <= SERVE;
                        end if;
                end case;
            end if;
        end process;

    blink_div: process(CLK, RST)
        begin
            if RST = '0' then
                blink_cnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if blink_cnt >= BLINK_MAX then
                    blink_cnt <= (others => '0');
                else
                    blink_cnt <= blink_cnt + '1';
                end if;
            end if;
        end process;

    blink_slow <= '1' when blink_cnt < CLK_FREQ / 4 else '0';
    blink_fast <= '1' when blink_cnt < CLK_FREQ / 8
                        or (blink_cnt >= CLK_FREQ / 4 and blink_cnt < CLK_FREQ * 3 / 8) else '0';

    mask_s <= "0000" when state = OVER and bar_s(0) = '1' and blink_fast = '0' else "1111";
    mask_m <= "0000" when state = OVER and bar_m(3) = '1' and blink_fast = '0' else "1111";

    score_v <= (bar_s and mask_s) & (bar_m and mask_m);

    -- 用暫存器輸出, 避免狀態切換瞬間的組合邏輯毛刺讓 LED 閃一下
    -- 比分兩半都放 score_v: 從機的 LED 是 led_r(15..8) 倒過來接, 看到的正好是
    -- 上下顛倒的主機畫面, 也就是「自己的分數在下半、從 LD0 往上長」
    led_out: process(CLK, RST)
        begin
            if RST = '0' then
                led_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                case state is
                    when SERVE =>
                        if blink_slow = '1' then
                            led_r <= ball;
                        else
                            led_r <= (others => '0');
                        end if;
                    when PLAY =>
                        led_r <= ball;
                    when others =>
                        led_r <= score_v & score_v;
                end case;
            end if;
        end process;

    led_m <= led_r(7 downto 0);
    -- 從機玩家守自己的 LD0 = ball(15), 所以從機的 LED 順序和球道相反
    led_s <= led_r(8) & led_r(9) & led_r(10) & led_r(11)
           & led_r(12) & led_r(13) & led_r(14) & led_r(15);
end Behavioral;
