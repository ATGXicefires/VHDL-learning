----------------------------------------------------------------------------------
-- Module Name: apb_regs - Behavioral
-- Description: 自己寫的 APB slave (AMBA APB3), 掛在 Zynq PS 的 M_AXI_GP0 -> Xilinx AXI APB Bridge 後面
--   PS 的程式寫 0x43C0_0000 起的位址 = 寫這裡的暫存器 (要做出的路徑: PS -> 2 個暫存器 -> 自己的 I2C master)
--     0x00 REG0 讀寫  bit 7..0 = 要送到 LED slave 0x44 暫存器 0 的值 (LED 亮法)
--     0x04 REG1 讀寫  bit 7..0 = 要送到 LED slave 0x44 暫存器 1 的值 (bit 0 = 閃爍)
--     0x08 STAT 唯讀  status (fm_core 給: M4 成功次數、上次 NACK、忙碌)
--     0x0C ID   唯讀  0x41504231 ("APB1"), PS 先讀這個確認 bridge 和位址都對
--   寫 REG0 或 REG1 都會讓 wr 亮一拍: M4 就把兩個暫存器一起寫到 0x44, 兩邊的暫存器保持一樣
--
--   APB 一次傳輸固定兩拍: SETUP (PSEL = 1, PENABLE = 0) 擺好位址 / 資料, ACCESS (PENABLE = 1) 才生效
--     這裡的暫存器都是現成的值, PREADY 一直是 1 (不用等待), 沒有錯誤 (PSLVERR = 0)
--   只看 PADDR 的 bit 3..2: bridge 已經用高位元選到這個 slave, 其餘位址 (0x10 以後) 重複對應
--   PCLK 就是 fm_core 的像素時脈 (fm_top 把它接到 PS 的 M_AXI_GP0_ACLK), 輸出不必跨時脈
--   PRESETn 不接 SW7: SW7 撥下時 PS 照樣能寫完 (bridge 沒回應的話 PS 的 CPU 會卡在那一個 store)
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity apb_regs is
    Port ( PCLK    : in  STD_LOGIC;
           PRESETn : in  STD_LOGIC;
           PSEL    : in  STD_LOGIC;
           PENABLE : in  STD_LOGIC;
           PWRITE  : in  STD_LOGIC;
           PADDR   : in  STD_LOGIC_VECTOR (31 downto 0);
           PWDATA  : in  STD_LOGIC_VECTOR (31 downto 0);
           PRDATA  : out STD_LOGIC_VECTOR (31 downto 0);
           PREADY  : out STD_LOGIC;
           PSLVERR : out STD_LOGIC;
           status  : in  STD_LOGIC_VECTOR (31 downto 0);
           reg0    : out STD_LOGIC_VECTOR (7 downto 0);
           reg1    : out STD_LOGIC_VECTOR (7 downto 0);
           wr      : out STD_LOGIC);
end apb_regs;

architecture Behavioral of apb_regs is
    constant ID : STD_LOGIC_VECTOR (31 downto 0) := x"41504231";

    signal sel    : STD_LOGIC_VECTOR (1 downto 0);
    signal wr_en  : STD_LOGIC;
    signal r0, r1 : STD_LOGIC_VECTOR (7 downto 0);
    signal wr_r   : STD_LOGIC;
begin
    sel   <= PADDR(3 downto 2);
    wr_en <= PSEL and PENABLE and PWRITE;

    r0_reg: process(PCLK, PRESETn)
        begin
            if PRESETn = '0' then
                r0 <= (others => '0');
            elsif PCLK'event and PCLK = '1' then
                if wr_en = '1' and sel = "00" then
                    r0 <= PWDATA(7 downto 0);
                end if;
            end if;
        end process;

    r1_reg: process(PCLK, PRESETn)
        begin
            if PRESETn = '0' then
                r1 <= (others => '0');
            elsif PCLK'event and PCLK = '1' then
                if wr_en = '1' and sel = "01" then
                    r1 <= PWDATA(7 downto 0);
                end if;
            end if;
        end process;

    -- 晚一拍才通知: 這時 r0 / r1 已經是新值, M4 記下的才會是 PS 剛寫的
    wr_dly: process(PCLK, PRESETn)
        begin
            if PRESETn = '0' then
                wr_r <= '0';
            elsif PCLK'event and PCLK = '1' then
                if wr_en = '1' and (sel = "00" or sel = "01") then
                    wr_r <= '1';
                else
                    wr_r <= '0';
                end if;
            end if;
        end process;

    PRDATA  <= x"000000" & r0 when sel = "00" else
               x"000000" & r1 when sel = "01" else
               status     when sel = "10" else
               ID;
    PREADY  <= '1';
    PSLVERR <= '0';
    reg0    <= r0;
    reg1    <= r1;
    wr      <= wr_r;
end Behavioral;
