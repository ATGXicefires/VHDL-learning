----------------------------------------------------------------------------------
-- Module Name: ps_slave_model - Behavioral (只用在模擬)
-- Description: Zynq PS 硬體 I2C1 (slave 0x50) 的行為模型, 照 ps_app/main.c 的用法:
--   寫入: 收任意個 byte (沒有暫存器位址), STOP 時把前 4 個 byte 發佈到 last_wr, wr_cnt 加 1
--   讀取: 每個 byte 都回 reply (老師在終端機打的值)
--   學 Cadence 控制器: 被叫去讀的時候先把 SCL 拉住 STRETCH 這麼久 (等軟體把資料放進 FIFO),
--     master 必須等 SCL 真的變高 (clock stretching) 才能讀到對的 bit
--   present = false: 不回 ACK (PS 程式沒在跑、杜邦線沒接)
--   介面: scl_in / sda_in = 匯流排實際電位 ('0' / '1'), scl_low / sda_low = 1 表示這個裝置把線拉低
--   SCL 上升緣取樣、下降緣才改 SDA; SCL 高的時候 SDA 變化 = START / STOP
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity ps_slave_model is
    Generic ( ADDR    : integer := 16#50#;
              STRETCH : time    := 2 us );
    Port ( scl_in  : in  STD_LOGIC;
           sda_in  : in  STD_LOGIC;
           scl_low : out STD_LOGIC := '0';
           sda_low : out STD_LOGIC := '0';
           present : in  boolean;
           reply   : in  STD_LOGIC_VECTOR (7 downto 0);
           wr_cnt  : out natural := 0;
           wr_len  : out natural := 0;
           last_wr : out STD_LOGIC_VECTOR (31 downto 0) := (others => '0');
           rd_cnt  : out natural := 0);
end ps_slave_model;

architecture Behavioral of ps_slave_model is
begin
    model: process(scl_in, sda_in)
        constant M_IDLE  : integer := 0;
        constant M_ADDR  : integer := 1;
        constant M_WDATA : integer := 2;
        constant M_ACK   : integer := 3;                           -- 送 ACK 中 (第 9 個 SCL)
        constant M_RDATA : integer := 4;
        constant M_RACK  : integer := 5;                           -- 等 master 的 ACK / NACK
        type buf_type is array (0 to 3) of STD_LOGIC_VECTOR (7 downto 0);
        variable st      : integer := M_IDLE;
        variable next_st : integer := M_IDLE;
        variable bits    : integer := 0;
        variable sh      : STD_LOGIC_VECTOR (7 downto 0);
        variable buf     : buf_type := (others => x"00");
        variable nrx     : natural := 0;
        variable nwr     : natural := 0;
        variable nrd     : natural := 0;
        variable rbyte   : STD_LOGIC_VECTOR (7 downto 0);
        variable m_nack  : boolean := false;

        procedure drive(v : STD_LOGIC) is
            begin
                if v = '0' then
                    sda_low <= '1';
                else
                    sda_low <= '0';
                end if;
            end procedure;

        -- 一筆寫入結束 (STOP 或 repeated START): 把收到的發佈出去
        procedure publish is
            begin
                if nrx > 0 then
                    last_wr <= buf(0) & buf(1) & buf(2) & buf(3);
                    wr_len  <= nrx;
                    nwr     := nwr + 1;
                    wr_cnt  <= nwr;
                    nrx     := 0;
                end if;
            end procedure;
        begin
            if scl_in = '1' and sda_in'event then
                sda_low <= '0';
                publish;
                if sda_in = '0' then
                    st   := M_ADDR;
                    bits := 0;
                else
                    st := M_IDLE;
                end if;
            elsif scl_in'event and scl_in = '1' then
                if st = M_ADDR or st = M_WDATA then
                    sh   := sh(6 downto 0) & sda_in;
                    bits := bits + 1;
                elsif st = M_RACK then
                    m_nack := sda_in = '1';
                end if;
            elsif scl_in'event and scl_in = '0' then
                if (st = M_ADDR or st = M_WDATA) and bits = 8 then
                    bits := 0;
                    if st = M_ADDR then
                        if to_integer(unsigned(sh(7 downto 1))) = ADDR and present then
                            sda_low <= '1';
                            if sh(0) = '1' then
                                next_st := M_RDATA;
                            else
                                next_st := M_WDATA;
                            end if;
                            st := M_ACK;
                        else
                            st := M_IDLE;
                        end if;
                    else
                        if nrx < 4 then
                            buf(nrx) := sh;
                        end if;
                        nrx     := nrx + 1;
                        sda_low <= '1';
                        next_st := M_WDATA;
                        st      := M_ACK;
                    end if;
                elsif st = M_ACK then
                    sda_low <= '0';
                    st      := next_st;
                    if st = M_RDATA then
                        scl_low <= '1', '0' after STRETCH;
                        rbyte   := reply;
                        nrd     := nrd + 1;
                        rd_cnt  <= nrd;
                        drive(rbyte(7));
                        bits := 1;
                    end if;
                elsif st = M_RDATA then
                    if bits = 8 then
                        sda_low <= '0';
                        st      := M_RACK;
                    else
                        drive(rbyte(7 - bits));
                        bits := bits + 1;
                    end if;
                elsif st = M_RACK then
                    if m_nack then
                        st := M_IDLE;
                    else
                        rbyte := reply;
                        drive(rbyte(7));
                        bits := 1;
                        st   := M_RDATA;
                    end if;
                end if;
            end if;
        end process;
end Behavioral;
