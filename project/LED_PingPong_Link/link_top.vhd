----------------------------------------------------------------------------------
-- Module Name: link_top - Behavioral
-- Description: 雙板 LED 來回擊球的頂層, EGO-XZ7 和 ZedBoard 燒同一個 bitstream
--   兩塊板子的時脈 / 開關 / 按鈕 / LED 腳位相同, 而 EGO JA2-19 和 ZedBoard JA1
--   剛好都是 Y11 (bank 13, 3.3 V), 所以一個 bit 檔兩塊都能用, SW0 決定主從
--
--   SW7 = RST, SW0 = 主機 (1) / 從機 (0), BTND = 本板玩家擊球 / 發球 / 開新局
--   link = 板間唯一的訊號線, open-drain: 只會拉低或放開, 高電位靠 XDC 的 PULLUP
--
--   主機: pingpong16 跑整個遊戲, 本板顯示 led_m, 把 led_s 送給從機
--   從機: 把 BTND 送給主機, 顯示主機送來的 LED 圖樣
--   斷線 (50 ms 沒收到有效框): 兩塊都顯示 LD4+LD3 / LD6+LD1 交替的等待圖樣, 遊戲凍結
--   SW1 撥上 = 偵錯模式: LED 改顯示連線各關的狀態 (遊戲照常在背景跑), 每個事件亮 0.25 s
--     LD7 主機  LD6 已連線  LD5 線目前是高電位  LD4 本板有在送框
--     LD3 收到有效框  LD2 收滿一框  LD1 起始位確認  LD0 對方有把線拉低
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.std_logic_arith.all;
use IEEE.std_logic_unsigned.all;

entity link_top is
    Generic ( CLK_FREQ : integer := 100_000_000;                  -- 系統時脈 (Hz)
              LINK_BIT : integer := 2000 );                        -- 連線一位元的 CLK 數 (50 kbit/s)
    Port ( CLK   : in    STD_LOGIC;
           RST   : in    STD_LOGIC;
           role  : in    STD_LOGIC;                                -- SW0: '1' = 主機
           dbg_sw : in   STD_LOGIC;                                -- SW1: '1' = 偵錯模式
           btn_d : in    STD_LOGIC;
           led   : out   STD_LOGIC_VECTOR (7 downto 0);
           link  : inout STD_LOGIC);
end link_top;

architecture Behavioral of link_top is
    component pingpong16
        Generic ( CLK_FREQ : integer := 100_000_000 );
        Port ( CLK   : in  STD_LOGIC;
               RST   : in  STD_LOGIC;
               run   : in  STD_LOGIC;
               btn_m : in  STD_LOGIC;
               btn_s : in  STD_LOGIC;
               led_m : out STD_LOGIC_VECTOR (7 downto 0);
               led_s : out STD_LOGIC_VECTOR (7 downto 0));
    end component;

    component onewire_link
        Generic ( BIT_CLKS : integer := 2000 );
        Port ( CLK      : in  STD_LOGIC;
               RST      : in  STD_LOGIC;
               master   : in  STD_LOGIC;
               tx_data  : in  STD_LOGIC_VECTOR (7 downto 0);
               rx_data  : out STD_LOGIC_VECTOR (7 downto 0);
               link_ok  : out STD_LOGIC;
               line_in  : in  STD_LOGIC;
               line_low : out STD_LOGIC;
               dbg      : out STD_LOGIC_VECTOR (5 downto 0));
    end component;

    constant WAIT_MAX : integer := CLK_FREQ / 4 - 1;
    -- 框只有 20 us 寬, 要拉長到人眼看得到
    constant HOLD_MAX : integer := CLK_FREQ / 4;

    type hold_array is array (4 downto 0) of STD_LOGIC_VECTOR (24 downto 0);

    signal in_meta   : STD_LOGIC_VECTOR (2 downto 0);
    signal in_sync   : STD_LOGIC_VECTOR (2 downto 0);             -- 2 = dbg_sw, 1 = role, 0 = btn_d
    signal master    : STD_LOGIC;
    signal btn_sync  : STD_LOGIC;
    signal dbg_on    : STD_LOGIC;

    signal run       : STD_LOGIC;
    signal led_m     : STD_LOGIC_VECTOR (7 downto 0);
    signal led_s     : STD_LOGIC_VECTOR (7 downto 0);

    signal tx_data   : STD_LOGIC_VECTOR (7 downto 0);
    signal rx_data   : STD_LOGIC_VECTOR (7 downto 0);
    signal link_ok   : STD_LOGIC;
    signal line_in   : STD_LOGIC;
    signal line_low  : STD_LOGIC;
    signal dbg       : STD_LOGIC_VECTOR (5 downto 0);
    signal hold_cnt  : hold_array;
    signal dbg_v     : STD_LOGIC_VECTOR (7 downto 0);

    signal wait_cnt  : STD_LOGIC_VECTOR (25 downto 0);
    signal wait_ph   : STD_LOGIC;
    signal wait_v    : STD_LOGIC_VECTOR (7 downto 0);
    signal led_r     : STD_LOGIC_VECTOR (7 downto 0);
begin
    -- SW0 和 BTND 都和 CLK 非同步; SW0 撥動中途也不能讓主從判斷出現亞穩態
    sync_meta: process(CLK, RST)
        begin
            if RST = '0' then
                in_meta <= "000";
            elsif CLK'event and CLK = '1' then
                in_meta <= dbg_sw & role & btn_d;
            end if;
        end process;

    sync_reg: process(CLK, RST)
        begin
            if RST = '0' then
                in_sync <= "000";
            elsif CLK'event and CLK = '1' then
                in_sync <= in_meta;
            end if;
        end process;

    master   <= in_sync(1);
    btn_sync <= in_sync(0);
    dbg_on   <= in_sync(2);

    -- 從機板上的 pingpong16 也在, 但 run = '0' 讓它停在開機狀態, 不會亂動
    run <= link_ok and master;

    game: pingpong16
        generic map ( CLK_FREQ => CLK_FREQ )
        port map ( CLK => CLK, RST => RST, run => run,
                   btn_m => btn_d, btn_s => rx_data(0),
                   led_m => led_m, led_s => led_s );

    tx_data <= led_s when master = '1' else "0000000" & btn_sync;

    comm: onewire_link
        generic map ( BIT_CLKS => LINK_BIT )
        port map ( CLK => CLK, RST => RST, master => master,
                   tx_data => tx_data, rx_data => rx_data, link_ok => link_ok,
                   line_in => line_in, line_low => line_low, dbg => dbg );

    -- 永遠不輸出 '1': 對方同時拉低也只是兩邊一起拉低, 不會短路
    link    <= '0' when line_low = '1' else 'Z';
    -- 寫成比較而不是直接讀 link: 模擬時上拉是 'H', 直接拿去比 '1' 會不成立
    line_in <= '0' when link = '0' else '1';

    wait_div: process(CLK, RST)
        begin
            if RST = '0' then
                wait_cnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if wait_cnt >= WAIT_MAX then
                    wait_cnt <= (others => '0');
                else
                    wait_cnt <= wait_cnt + '1';
                end if;
            end if;
        end process;

    wait_phase: process(CLK, RST)
        begin
            if RST = '0' then
                wait_ph <= '0';
            elsif CLK'event and CLK = '1' then
                if wait_cnt = WAIT_MAX then
                    wait_ph <= not wait_ph;
                end if;
            end if;
        end process;

    -- 球只有 1 顆, 比分條一定貼著 LD7 / LD0 長, 遊戲中不會出現這兩種圖樣
    wait_v <= "01000010" when wait_ph = '1' else "00011000";

    dbg_hold: process(CLK, RST)
        begin
            if RST = '0' then
                hold_cnt <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                for i in 0 to 4 loop
                    if dbg(i) = '1' then
                        hold_cnt(i) <= conv_std_logic_vector(HOLD_MAX, 25);
                    elsif hold_cnt(i) /= 0 then
                        hold_cnt(i) <= hold_cnt(i) - '1';
                    end if;
                end loop;
            end if;
        end process;

    dbg_v(7) <= master;
    dbg_v(6) <= link_ok;
    dbg_v(5) <= dbg(5);
    dbg_led: for i in 0 to 4 generate
        dbg_v(i) <= '1' when hold_cnt(i) /= 0 else '0';
    end generate;

    led_out: process(CLK, RST)
        begin
            if RST = '0' then
                led_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if dbg_on = '1' then
                    led_r <= dbg_v;
                elsif link_ok = '0' then
                    led_r <= wait_v;
                elsif master = '1' then
                    led_r <= led_m;
                else
                    led_r <= rx_data;
                end if;
            end if;
        end process;

    -- 內部訊號接到輸出
    led <= led_r;
end Behavioral;
