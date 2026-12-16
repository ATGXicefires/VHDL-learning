----------------------------------------------------------------------------------
-- Module Name: onewire_link - Behavioral
-- Description: 兩塊板子之間只用 1 條訊號線 (+ GND) 的半雙工主從連線
--   線是 open-drain: 本模組只輸出 line_low (要不要把線拉低), 頂層把它接成 '0' / 'Z',
--   高電位全靠兩端的內部上拉。兩塊板子不管怎麼設定, 都不可能一邊推高、一邊拉低而燒腳
--
--   一框 18 位元, 先送 bit 0, 和 UART 一樣:
--     起始位 '0' | data (8) | data xor 送方 KEY (8) | 停止位 '1'
--   主機每 PERIOD (50 位元時間, 板上 1 ms) 送一框; 從機收到有效框後隔 2 位元時間回一框
--   主機和從機的 KEY 不同: 兩塊都設成主機時, 收到對方的框也對不上, 不會誤以為連上了
--
--   BIT_CLKS: 一位元的 CLK 數, 板上 2000 (100 MHz / 2000 = 50 kbit/s)
--     內部上拉只有約 10~40 kOhm, 上升邊要約 1 us, 所以位元時間取 20 us 留足餘裕
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.std_logic_arith.all;
use IEEE.std_logic_unsigned.all;

entity onewire_link is
    Generic ( BIT_CLKS : integer := 2000 );
    Port ( CLK      : in  STD_LOGIC;
           RST      : in  STD_LOGIC;
           master   : in  STD_LOGIC;                               -- '1' = 主機
           tx_data  : in  STD_LOGIC_VECTOR (7 downto 0);
           rx_data  : out STD_LOGIC_VECTOR (7 downto 0);          -- 斷線時清成 0
           link_ok  : out STD_LOGIC;
           line_in  : in  STD_LOGIC;
           line_low : out STD_LOGIC;
           -- 偵錯用: 5 = 線目前的電位, 4 = 開始送一框, 3 = 收到有效框, 2 = 收滿一框,
           --         1 = 起始位確認, 0 = 自己沒在送時線被拉低 (對方在動)
           dbg      : out STD_LOGIC_VECTOR (5 downto 0));
end onewire_link;

architecture Behavioral of onewire_link is
    constant FRAME_BITS : integer := 18;
    constant PERIOD     : integer := BIT_CLKS * 50;
    -- 50 個框都沒收到才算斷線: 偶爾一框被雜訊打壞不會讓遊戲停一下
    constant TIMEOUT    : integer := PERIOD * 50;
    constant GAP        : integer := BIT_CLKS * 2;
    constant KEY_M      : STD_LOGIC_VECTOR (7 downto 0) := "11111111";
    constant KEY_S      : STD_LOGIC_VECTOR (7 downto 0) := "01011010";

    signal line_meta : STD_LOGIC;
    signal line_sync : STD_LOGIC;
    signal my_key    : STD_LOGIC_VECTOR (7 downto 0);
    signal peer_key  : STD_LOGIC_VECTOR (7 downto 0);

    signal per_cnt   : STD_LOGIC_VECTOR (23 downto 0);
    signal rep_cnt   : STD_LOGIC_VECTOR (15 downto 0);

    signal tx_go     : STD_LOGIC;
    signal tx_idle   : STD_LOGIC;
    signal tx_frame  : STD_LOGIC_VECTOR (17 downto 0);
    signal tx_left   : STD_LOGIC_VECTOR (4 downto 0);             -- 還要送幾位元, 0 = 閒置
    signal tx_tcnt   : STD_LOGIC_VECTOR (15 downto 0);
    signal tx_btick  : STD_LOGIC;
    signal tx_sreg   : STD_LOGIC_VECTOR (17 downto 0);
    signal low_r     : STD_LOGIC;

    signal rx_start  : STD_LOGIC;
    signal rx_left   : STD_LOGIC_VECTOR (4 downto 0);             -- 還要收幾位元, 0 = 閒置
    signal rx_tcnt   : STD_LOGIC_VECTOR (15 downto 0);
    signal rx_samp   : STD_LOGIC;
    signal rx_sreg   : STD_LOGIC_VECTOR (17 downto 0);
    signal rx_fin    : STD_LOGIC;
    signal rx_valid  : STD_LOGIC;
    signal rx_r      : STD_LOGIC_VECTOR (7 downto 0);

    signal to_cnt    : STD_LOGIC_VECTOR (23 downto 0);
    signal timed_out : STD_LOGIC;

    signal start_ok  : STD_LOGIC;
    signal peer_low  : STD_LOGIC;
begin
    -- 線來自另一塊板子, 和本板 CLK 完全無關
    sync_meta: process(CLK, RST)
        begin
            if RST = '0' then
                line_meta <= '1';
            elsif CLK'event and CLK = '1' then
                line_meta <= line_in;
            end if;
        end process;

    sync_reg: process(CLK, RST)
        begin
            if RST = '0' then
                line_sync <= '1';
            elsif CLK'event and CLK = '1' then
                line_sync <= line_meta;
            end if;
        end process;

    my_key   <= KEY_M when master = '1' else KEY_S;
    peer_key <= KEY_S when master = '1' else KEY_M;

    per_div: process(CLK, RST)
        begin
            if RST = '0' then
                per_cnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if per_cnt >= PERIOD - 1 then
                    per_cnt <= (others => '0');
                else
                    per_cnt <= per_cnt + '1';
                end if;
            end if;
        end process;

    -- 從機回覆前先等 2 位元: 讓主機的停止位走完、主機的接收端回到閒置
    rep_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                rep_cnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if rx_valid = '1' and master = '0' then
                    rep_cnt <= conv_std_logic_vector(GAP, 16);
                elsif rep_cnt /= 0 then
                    rep_cnt <= rep_cnt - '1';
                end if;
            end if;
        end process;

    tx_idle  <= '1' when tx_left = 0 else '0';
    tx_go    <= '1' when tx_idle = '1' and ((master = '1' and per_cnt = 0)
                                         or (master = '0' and rep_cnt = 1)) else '0';
    tx_frame <= '1' & (tx_data xor my_key) & tx_data & '0';
    tx_btick <= '1' when tx_idle = '0' and tx_tcnt = 0 else '0';

    tx_bits: process(CLK, RST)
        begin
            if RST = '0' then
                tx_left <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if tx_go = '1' then
                    tx_left <= conv_std_logic_vector(FRAME_BITS, 5);
                elsif tx_btick = '1' then
                    tx_left <= tx_left - '1';
                end if;
            end if;
        end process;

    tx_timer: process(CLK, RST)
        begin
            if RST = '0' then
                tx_tcnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if tx_go = '1' or tx_btick = '1' then
                    tx_tcnt <= conv_std_logic_vector(BIT_CLKS - 1, 16);
                elsif tx_idle = '0' then
                    tx_tcnt <= tx_tcnt - '1';
                end if;
            end if;
        end process;

    tx_shift: process(CLK, RST)
        begin
            if RST = '0' then
                tx_sreg <= (others => '1');
            elsif CLK'event and CLK = '1' then
                if tx_go = '1' then
                    tx_sreg <= tx_frame;
                elsif tx_btick = '1' then
                    tx_sreg <= '1' & tx_sreg(17 downto 1);
                end if;
            end if;
        end process;

    -- 用暫存器輸出: tx_left 和 tx_sreg 同時變化時, 組合邏輯可能在線上拉出一個短脈衝,
    -- 對方會當成起始位
    low_reg: process(CLK, RST)
        begin
            if RST = '0' then
                low_r <= '0';
            elsif CLK'event and CLK = '1' then
                low_r <= not tx_idle and not tx_sreg(0);
            end if;
        end process;

    -- open-drain 會讀回自己送出的波形, 所以自己在送的時候不收
    -- 線一直被拉低時這裡會一直重新開始收, 但停止位不對, 一框也不會被收下
    rx_start <= '1' when rx_left = 0 and tx_idle = '1' and low_r = '0' and line_sync = '0' else '0';
    rx_samp  <= '1' when rx_left /= 0 and rx_tcnt = 0 else '0';

    rx_bits: process(CLK, RST)
        begin
            if RST = '0' then
                rx_left <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if rx_start = '1' then
                    rx_left <= conv_std_logic_vector(FRAME_BITS, 5);
                elsif rx_samp = '1' then
                    -- 起始位中間已經回到高電位: 只是雜訊, 放棄這一框
                    if rx_left = FRAME_BITS and line_sync = '1' then
                        rx_left <= (others => '0');
                    else
                        rx_left <= rx_left - '1';
                    end if;
                end if;
            end if;
        end process;

    -- 第一次取樣等半個位元, 之後每個位元都取在中間
    rx_timer: process(CLK, RST)
        begin
            if RST = '0' then
                rx_tcnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if rx_start = '1' then
                    rx_tcnt <= conv_std_logic_vector(BIT_CLKS / 2 - 1, 16);
                elsif rx_samp = '1' then
                    rx_tcnt <= conv_std_logic_vector(BIT_CLKS - 1, 16);
                elsif rx_left /= 0 then
                    rx_tcnt <= rx_tcnt - '1';
                end if;
            end if;
        end process;

    rx_shift: process(CLK, RST)
        begin
            if RST = '0' then
                rx_sreg <= (others => '1');
            elsif CLK'event and CLK = '1' then
                if rx_samp = '1' then
                    rx_sreg <= line_sync & rx_sreg(17 downto 1);
                end if;
            end if;
        end process;

    -- 晚 1 拍: 最後一位元這一拍才移進 rx_sreg, 下一拍整框才齊
    rx_done: process(CLK, RST)
        begin
            if RST = '0' then
                rx_fin <= '0';
            elsif CLK'event and CLK = '1' then
                if rx_samp = '1' and rx_left = 1 then
                    rx_fin <= '1';
                else
                    rx_fin <= '0';
                end if;
            end if;
        end process;

    rx_valid <= '1' when rx_fin = '1' and rx_sreg(0) = '0' and rx_sreg(17) = '1'
                     and rx_sreg(16 downto 9) = (rx_sreg(8 downto 1) xor peer_key) else '0';

    timeout_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                to_cnt <= conv_std_logic_vector(TIMEOUT, 24);
            elsif CLK'event and CLK = '1' then
                if rx_valid = '1' then
                    to_cnt <= (others => '0');
                elsif to_cnt < TIMEOUT then
                    to_cnt <= to_cnt + '1';
                end if;
            end if;
        end process;

    timed_out <= '1' when to_cnt >= TIMEOUT else '0';

    -- 偵錯: 分出「線上完全沒動靜」「有動靜但不是框」「框收滿但檢查不過」各是哪一關沒過
    start_ok <= '1' when rx_samp = '1' and rx_left = FRAME_BITS and line_sync = '0' else '0';
    peer_low <= '1' when tx_idle = '1' and low_r = '0' and line_sync = '0' else '0';

    -- 斷線時清掉: 從機的按鍵不會卡在「按著」, 接回來時才不會冒出一次假的按下
    rx_hold: process(CLK, RST)
        begin
            if RST = '0' then
                rx_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if timed_out = '1' then
                    rx_r <= (others => '0');
                elsif rx_valid = '1' then
                    rx_r <= rx_sreg(8 downto 1);
                end if;
            end if;
        end process;

    -- 內部訊號接到輸出
    rx_data  <= rx_r;
    link_ok  <= not timed_out;
    line_low <= low_r;
    dbg      <= line_sync & tx_go & rx_valid & rx_fin & start_ok & peer_low;
end Behavioral;
