----------------------------------------------------------------------------------
-- Module Name: fm_bcd - Behavioral
-- Description: 16-bit 二進位轉 5 位十進位 (BCD), 給螢幕顯示分數
--   double dabble: 每拍先把 >= 5 的位數加 3, 再整串左移 1 bit, 16 拍做完
--   一個 frame 才換一次分數, 不必用一大串組合電路一拍算完; start 時鎖住輸入, 做完才更新 bcd
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity fm_bcd is
    Port ( CLK   : in  STD_LOGIC;
           RST   : in  STD_LOGIC;
           start : in  STD_LOGIC;
           bin   : in  unsigned (15 downto 0);
           bcd   : out STD_LOGIC_VECTOR (19 downto 0));
end fm_bcd;

architecture Behavioral of fm_bcd is
    signal sh    : unsigned (35 downto 0);                             -- BCD (35..16) & 二進位 (15..0)
    signal adj   : unsigned (35 downto 0);
    signal cnt   : integer range 0 to 16;
    signal bcd_r : STD_LOGIC_VECTOR (19 downto 0);
begin
    adj_gen: process(sh)
        variable a : unsigned (35 downto 0);
        begin
            a := sh;
            for k in 0 to 4 loop
                if a(16 + 4 * k + 3 downto 16 + 4 * k) >= 5 then
                    a(16 + 4 * k + 3 downto 16 + 4 * k) := a(16 + 4 * k + 3 downto 16 + 4 * k) + 3;
                end if;
            end loop;
            adj <= a;
        end process;

    sh_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sh <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if start = '1' then
                    sh <= resize(bin, 36);
                elsif cnt /= 0 then
                    sh <= shift_left(adj, 1);
                end if;
            end if;
        end process;

    cnt_reg: process(CLK, RST)
        begin
            if RST = '0' then
                cnt <= 0;
            elsif CLK'event and CLK = '1' then
                if start = '1' then
                    cnt <= 16;
                elsif cnt /= 0 then
                    cnt <= cnt - 1;
                end if;
            end if;
        end process;

    -- 第 16 次移位那一拍直接取移位後的結果, 中途的值不會出現在畫面上
    bcd_reg: process(CLK, RST)
        begin
            if RST = '0' then
                bcd_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if cnt = 1 and start = '0' then
                    bcd_r <= STD_LOGIC_VECTOR(adj(34 downto 15));
                end if;
            end if;
        end process;

    bcd <= bcd_r;
end Behavioral;
