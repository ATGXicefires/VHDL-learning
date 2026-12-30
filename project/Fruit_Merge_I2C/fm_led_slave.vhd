----------------------------------------------------------------------------------
-- Module Name: fm_led_slave - Behavioral
-- Description: I2C slave 0x44 = LED 板: 2 個暫存器 (路徑的右半邊: I2C slave -> 2 個暫存器 -> LED)
--   0x00 = LED 亮法 (8 bit, 一個 bit 一顆), 0x01 = 模式 (bit 0 = 閃爍); 0x1F = 0x4C (ID)
--   由 master M4 寫進來: PS 經 APB 寫 apb_regs 的 REG0 / REG1 -> M4 送 W 0x44 [00][REG0][REG1]
--   PS 的硬體 I2C0 也能讀回這兩個暫存器, 確認資料真的走過 I2C 到了這裡
--   blink: 閃爍的節拍 (fm_core 給 frame 計數的某一位)
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

entity fm_led_slave is
    Generic ( FILT : integer := 8;
              TOUT : integer := 65000 );
    Port ( CLK     : in  STD_LOGIC;
           RST     : in  STD_LOGIC;
           scl_in  : in  STD_LOGIC;
           sda_in  : in  STD_LOGIC;
           sda_low : out STD_LOGIC;
           blink   : in  STD_LOGIC;
           value   : out STD_LOGIC_VECTOR (7 downto 0);
           mode    : out STD_LOGIC_VECTOR (7 downto 0);
           led     : out STD_LOGIC_VECTOR (7 downto 0));
end fm_led_slave;

architecture Behavioral of fm_led_slave is
    type regs_type is array (0 to 1) of STD_LOGIC_VECTOR (7 downto 0);

    signal wr_en   : STD_LOGIC;
    signal wr_reg  : STD_LOGIC_VECTOR (7 downto 0);
    signal wr_data : STD_LOGIC_VECTOR (7 downto 0);
    signal rd_reg  : STD_LOGIC_VECTOR (7 downto 0);
    signal rd_data : STD_LOGIC_VECTOR (7 downto 0);
    signal sel     : STD_LOGIC;
    signal regs    : regs_type;
begin
    slave: entity work.i2c_slave
        generic map ( ADDR => LED_ADDR, FILT => FILT, TOUT => TOUT )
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

    -- 只有 0x00 / 0x01 可寫, 其他位址的寫入直接忽略
    regs_reg: process(CLK, RST)
        begin
            if RST = '0' then
                regs <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if wr_en = '1' and unsigned(wr_reg) < 2 then
                    regs(to_integer(unsigned(wr_reg(0 downto 0)))) <= wr_data;
                end if;
            end if;
        end process;

    rd_data <= regs(to_integer(unsigned(rd_reg(0 downto 0)))) when unsigned(rd_reg) < 2 else
               x"4C" when unsigned(rd_reg) = REG_ID else
               x"00";

    value <= regs(0);
    mode  <= regs(1);
    led   <= x"00" when regs(1)(0) = '1' and blink = '0' else regs(0);
end Behavioral;
