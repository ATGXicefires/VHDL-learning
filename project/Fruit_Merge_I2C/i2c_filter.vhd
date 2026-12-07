----------------------------------------------------------------------------------
-- Module Name: i2c_filter - Behavioral
-- Description: I2C 輸入整理: 2 級 FF 同步 + 濾波, master / slave / sniffer 共用
--   SCL / SDA 是靠上拉電阻慢慢拉高的 open-drain 線, 上升邊緣很慢 (內建上拉約 0.5 us),
--     緩慢穿過門檻時輸入緩衝器可能來回跳好幾次; 少了濾波, slave 會把一個 SCL 邊緣算成好幾個 bit
--   輸入連續 FILT 個 CLK 都和目前輸出不同才換 (I2C 規格要求濾掉 50 ns 以下的突波, 65 MHz 時 FILT = 8 約 120 ns)
--   SCL 和 SDA 經過同樣的延遲, 兩者的先後關係 (START / STOP / 取樣) 不變
--   輸入的 'H' (模擬裡的上拉) 由使用者先轉成 '1'
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;

entity i2c_filter is
    Generic ( FILT : integer := 8 );
    Port ( CLK  : in  STD_LOGIC;
           RST  : in  STD_LOGIC;
           din  : in  STD_LOGIC;
           dout : out STD_LOGIC);
end i2c_filter;

architecture Behavioral of i2c_filter is
    signal s1, s2 : STD_LOGIC;
    signal cnt    : integer range 0 to FILT;
    signal q      : STD_LOGIC;
begin
    sync1: process(CLK, RST)
        begin
            if RST = '0' then
                s1 <= '1';
            elsif CLK'event and CLK = '1' then
                s1 <= din;
            end if;
        end process;

    sync2: process(CLK, RST)
        begin
            if RST = '0' then
                s2 <= '1';
            elsif CLK'event and CLK = '1' then
                s2 <= s1;
            end if;
        end process;

    -- 只要中途有一拍和輸出相同, 就從頭數: 突波撐不到 FILT 拍
    f_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                cnt <= 0;
            elsif CLK'event and CLK = '1' then
                if s2 = q or cnt = FILT - 1 then
                    cnt <= 0;
                else
                    cnt <= cnt + 1;
                end if;
            end if;
        end process;

    q_reg: process(CLK, RST)
        begin
            if RST = '0' then
                q <= '1';
            elsif CLK'event and CLK = '1' then
                if s2 /= q and cnt = FILT - 1 then
                    q <= s2;
                end if;
            end if;
        end process;

    dout <= q;
end Behavioral;
