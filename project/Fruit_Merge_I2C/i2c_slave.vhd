----------------------------------------------------------------------------------
-- Module Name: i2c_slave - Behavioral
-- Description: 通用 I2C slave (7-bit 位址 ADDR), 對外是一組 8-bit 暫存器
--   寫: START, ADDR+W, 暫存器位址, 資料, 資料, ... STOP     -> 每個資料 byte 輸出 wr_en 一拍, 位址自動加 1
--   讀: (先用寫設定暫存器位址) START / Sr, ADDR+R, 讀, 讀, ... (master 最後回 NACK) STOP
--     要送出的 byte 在 rd_reg 輸出後由使用者組合邏輯給 rd_data, 在 SCL 低的時候取; 讀完一個位址加 1
--   只認 SCL 邊緣 (經 i2c_filter), 不需要和 master 同一個時脈; 不做 clock stretching
--     (暫存器都是現成的值, 不需要拖時間)
--   SDA 只在看到 SCL 下降之後才改, master 在 SCL 高的時候取樣才會穩
--   TOUT: 交易做到一半 SCL 這麼久沒動 (master 被拔線、被重置), 自己放開 SDA 回到空閒,
--     不會永遠把 SDA 拉低卡住整條匯流排
--   sel: 這次交易叫到自己 (給 LED / 畫面看活動)
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity i2c_slave is
    Generic ( ADDR : integer := 16#42#;
              FILT : integer := 8;
              TOUT : integer := 65000 );
    Port ( CLK     : in  STD_LOGIC;
           RST     : in  STD_LOGIC;
           scl_in  : in  STD_LOGIC;
           sda_in  : in  STD_LOGIC;
           sda_low : out STD_LOGIC;
           wr_en   : out STD_LOGIC;
           wr_reg  : out STD_LOGIC_VECTOR (7 downto 0);
           wr_data : out STD_LOGIC_VECTOR (7 downto 0);
           rd_reg  : out STD_LOGIC_VECTOR (7 downto 0);
           rd_data : in  STD_LOGIC_VECTOR (7 downto 0);
           sel     : out STD_LOGIC);
end i2c_slave;

architecture Behavioral of i2c_slave is
    subtype state_type is STD_LOGIC_VECTOR (2 downto 0);
    constant S_IDLE : state_type := "000";
    constant S_ADDR : state_type := "001";   -- 收位址 byte
    constant S_AACK : state_type := "010";   -- 位址是自己的: 拉低 SDA 回 ACK
    constant S_WR   : state_type := "011";   -- 收資料 byte
    constant S_WACK : state_type := "100";
    constant S_RD   : state_type := "101";   -- 送資料 byte
    constant S_RACK : state_type := "110";   -- 讀 master 的 ACK / NACK

    constant MY_ADDR : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(ADDR, 7));

    signal scl_f, sda_f : STD_LOGIC;
    signal scl_p, sda_p : STD_LOGIC;
    signal rise, fall   : STD_LOGIC;
    signal start_det    : STD_LOGIC;
    signal stop_det     : STD_LOGIC;
    signal tcnt         : integer range 0 to TOUT - 1;
    signal tmo          : STD_LOGIC;

    signal state, nxt   : state_type;
    signal bitcnt       : unsigned (3 downto 0);
    signal sh           : STD_LOGIC_VECTOR (7 downto 0);
    signal rw           : STD_LOGIC;
    signal first        : STD_LOGIC;                                    -- 下一個寫入 byte 是暫存器位址
    signal ptr          : unsigned (7 downto 0);
    signal tx_sh        : STD_LOGIC_VECTOR (7 downto 0);
    signal ackd         : STD_LOGIC;
    signal byte_end     : STD_LOGIC;
    signal wr_en_r      : STD_LOGIC;
    signal wr_reg_r     : STD_LOGIC_VECTOR (7 downto 0);
    signal wr_data_r    : STD_LOGIC_VECTOR (7 downto 0);
    signal sda_n        : STD_LOGIC;
    signal sda_r        : STD_LOGIC;
    signal sel_r        : STD_LOGIC;
begin
    scl_flt: entity work.i2c_filter
        generic map ( FILT => FILT )
        port map ( CLK => CLK, RST => RST, din => scl_in, dout => scl_f );

    sda_flt: entity work.i2c_filter
        generic map ( FILT => FILT )
        port map ( CLK => CLK, RST => RST, din => sda_in, dout => sda_f );

    scl_prev: process(CLK, RST)
        begin
            if RST = '0' then
                scl_p <= '1';
            elsif CLK'event and CLK = '1' then
                scl_p <= scl_f;
            end if;
        end process;

    sda_prev: process(CLK, RST)
        begin
            if RST = '0' then
                sda_p <= '1';
            elsif CLK'event and CLK = '1' then
                sda_p <= sda_f;
            end if;
        end process;

    rise      <= scl_f and not scl_p;
    fall      <= scl_p and not scl_f;
    start_det <= scl_f and scl_p and sda_p and not sda_f;
    stop_det  <= scl_f and scl_p and not sda_p and sda_f;

    t_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                tcnt <= 0;
            elsif CLK'event and CLK = '1' then
                if state = S_IDLE or rise = '1' or fall = '1' or tcnt = TOUT - 1 then
                    tcnt <= 0;
                else
                    tcnt <= tcnt + 1;
                end if;
            end if;
        end process;

    tmo <= '1' when tcnt = TOUT - 1 else '0';

    -- 8 個 bit 收完 (第 8 個 SCL 高電位已取樣) 後的那個 SCL 下降
    byte_end <= '1' when fall = '1' and bitcnt = 8 else '0';

    -- START (含 repeated START) 隨時都要能重新開始, 優先權最高
    nxt <= S_ADDR when start_det = '1' else
           S_IDLE when stop_det = '1' or tmo = '1' else
           S_AACK when state = S_ADDR and byte_end = '1' and sh(7 downto 1) = MY_ADDR else
           S_IDLE when state = S_ADDR and byte_end = '1' else
           S_RD   when state = S_AACK and fall = '1' and rw = '1' else
           S_WR   when state = S_AACK and fall = '1' else
           S_WACK when state = S_WR and byte_end = '1' else
           S_WR   when state = S_WACK and fall = '1' else
           S_RACK when state = S_RD and fall = '1' and bitcnt = 7 else
           S_RD   when state = S_RACK and fall = '1' and ackd = '1' else
           S_IDLE when state = S_RACK and fall = '1' else
           state;

    fsm: process(CLK, RST)
        begin
            if RST = '0' then
                state <= S_IDLE;
            elsif CLK'event and CLK = '1' then
                state <= nxt;
            end if;
        end process;

    -- 收: 數 SCL 上升 (0..8); 送: 數 SCL 下降 (0..7)
    bit_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                bitcnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if nxt /= state or start_det = '1' then
                    bitcnt <= (others => '0');
                elsif (state = S_ADDR or state = S_WR) and rise = '1' then
                    bitcnt <= bitcnt + 1;
                elsif state = S_RD and fall = '1' then
                    bitcnt <= bitcnt + 1;
                end if;
            end if;
        end process;

    sh_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sh <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if (state = S_ADDR or state = S_WR) and rise = '1' then
                    sh <= sh(6 downto 0) & sda_f;
                end if;
            end if;
        end process;

    rw_reg: process(CLK, RST)
        begin
            if RST = '0' then
                rw <= '0';
            elsif CLK'event and CLK = '1' then
                if state = S_ADDR and byte_end = '1' then
                    rw <= sh(0);
                end if;
            end if;
        end process;

    first_flag: process(CLK, RST)
        begin
            if RST = '0' then
                first <= '1';
            elsif CLK'event and CLK = '1' then
                if start_det = '1' then
                    first <= '1';
                elsif state = S_WR and byte_end = '1' then
                    first <= '0';
                end if;
            end if;
        end process;

    -- 寫入的第 1 個 byte 設位址; 之後每寫一個、每讀一個都加 1 (連續讀寫一整排暫存器)
    ptr_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ptr <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = S_WR and byte_end = '1' then
                    if first = '1' then
                        ptr <= unsigned(sh);
                    else
                        ptr <= ptr + 1;
                    end if;
                elsif state = S_RD and fall = '1' and bitcnt = 7 then
                    ptr <= ptr + 1;
                end if;
            end if;
        end process;

    wr_en_reg: process(CLK, RST)
        begin
            if RST = '0' then
                wr_en_r <= '0';
            elsif CLK'event and CLK = '1' then
                if state = S_WR and byte_end = '1' and first = '0' then
                    wr_en_r <= '1';
                else
                    wr_en_r <= '0';
                end if;
            end if;
        end process;

    wr_reg_reg: process(CLK, RST)
        begin
            if RST = '0' then
                wr_reg_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = S_WR and byte_end = '1' then
                    wr_reg_r <= STD_LOGIC_VECTOR(ptr);
                end if;
            end if;
        end process;

    wr_data_reg: process(CLK, RST)
        begin
            if RST = '0' then
                wr_data_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = S_WR and byte_end = '1' then
                    wr_data_r <= sh;
                end if;
            end if;
        end process;

    -- 進入 S_RD 的那個 SCL 下降就把要送的 byte 載入, 第 1 個 bit 馬上放到 SDA
    tx_reg: process(CLK, RST)
        begin
            if RST = '0' then
                tx_sh <= (others => '1');
            elsif CLK'event and CLK = '1' then
                if nxt = S_RD and state /= S_RD then
                    tx_sh <= rd_data;
                elsif state = S_RD and fall = '1' then
                    tx_sh <= tx_sh(6 downto 0) & '1';
                end if;
            end if;
        end process;

    ack_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ackd <= '0';
            elsif CLK'event and CLK = '1' then
                if state = S_RACK and rise = '1' then
                    ackd <= not sda_f;
                end if;
            end if;
        end process;

    sel_flag: process(CLK, RST)
        begin
            if RST = '0' then
                sel_r <= '0';
            elsif CLK'event and CLK = '1' then
                if state = S_AACK then
                    sel_r <= '1';
                elsif state = S_IDLE or state = S_ADDR then
                    sel_r <= '0';
                end if;
            end if;
        end process;

    sda_n <= '0'      when state = S_AACK or state = S_WACK else
             tx_sh(7) when state = S_RD else
             '1';

    sda_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sda_r <= '1';
            elsif CLK'event and CLK = '1' then
                sda_r <= sda_n;
            end if;
        end process;

    sda_low <= not sda_r;
    wr_en   <= wr_en_r;
    wr_reg  <= wr_reg_r;
    wr_data <= wr_data_r;
    rd_reg  <= STD_LOGIC_VECTOR(ptr);
    sel     <= sel_r;
end Behavioral;
