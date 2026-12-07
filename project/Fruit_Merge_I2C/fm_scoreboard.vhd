----------------------------------------------------------------------------------
-- Module Name: fm_scoreboard - Behavioral
-- Description: I2C slave 0x43 = 記分板: 4 個暫存器, 由 master M2 (記分橋) 每個 frame 從遊戲 slave 0x42 讀出來寫進來
--   0x00 / 0x01 = 分數高 / 低, 0x02 = 狀態 (同遊戲 0x12), 0x03 = {目前等級, 下一顆等級}; 0x1F = 0x5C (ID)
--   螢幕右邊的 SCORE / NEXT 和 LED 都只看這裡, 不直接接遊戲引擎:
--     數字有動, 就證明資料真的是 0x42 -> M2 -> 0x43 一路走 I2C 過來的; 拔掉跳線, 分數就停住
--   upd: 每寫入一個 byte 一拍 (給 LED 看活動)
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

entity fm_scoreboard is
    Generic ( FILT : integer := 8;
              TOUT : integer := 65000 );
    Port ( CLK     : in  STD_LOGIC;
           RST     : in  STD_LOGIC;
           scl_in  : in  STD_LOGIC;
           sda_in  : in  STD_LOGIC;
           sda_low : out STD_LOGIC;
           sel     : out STD_LOGIC;
           score   : out unsigned (15 downto 0);
           status  : out STD_LOGIC_VECTOR (7 downto 0);
           levels  : out STD_LOGIC_VECTOR (7 downto 0);
           upd     : out STD_LOGIC);
end fm_scoreboard;

architecture Behavioral of fm_scoreboard is
    type regs_type is array (0 to 3) of STD_LOGIC_VECTOR (7 downto 0);

    signal wr_en   : STD_LOGIC;
    signal wr_reg  : STD_LOGIC_VECTOR (7 downto 0);
    signal wr_data : STD_LOGIC_VECTOR (7 downto 0);
    signal rd_reg  : STD_LOGIC_VECTOR (7 downto 0);
    signal rd_data : STD_LOGIC_VECTOR (7 downto 0);
    signal regs    : regs_type;
begin
    slave: entity work.i2c_slave
        generic map ( ADDR => SCORE_ADDR, FILT => FILT, TOUT => TOUT )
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

    -- 只有 0x00..0x03 可寫, 其他位址的寫入直接忽略
    regs_reg: process(CLK, RST)
        begin
            if RST = '0' then
                regs <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if wr_en = '1' and unsigned(wr_reg) < 4 then
                    regs(to_integer(unsigned(wr_reg(1 downto 0)))) <= wr_data;
                end if;
            end if;
        end process;

    rd_data <= regs(to_integer(unsigned(rd_reg(1 downto 0)))) when unsigned(rd_reg) < 4 else
               x"5C" when unsigned(rd_reg) = REG_ID else
               x"00";

    score  <= unsigned(regs(0)) & unsigned(regs(1));
    status <= regs(2);
    levels <= regs(3);
    upd    <= wr_en;
end Behavioral;
