----------------------------------------------------------------------------------
-- Module Name: i2c_master - Behavioral
-- Description: 通用 I2C master, 支援多個 master 共用匯流排 (時脈同步 + 仲裁)
--   一次交易 (go 一拍): START, addr+W, 寫 wlen (0..5) 個 byte (wdata 高位元組先送),
--     再 (wlen > 0 時用 repeated START) addr+R, 讀 rlen (0..4) 個 byte (最後一個回 NACK), STOP
--     wlen = 0 只讀; rlen = 0 只寫; 寫暫存器的慣例是第 1 個寫入 byte = 暫存器位址
--   結束時 done 一拍: nack = 有 byte 沒收到 ACK (送 STOP 結束), lost = 仲裁輸了 (已放開匯流排)
--     lost 時交易沒做完, 使用者直接再 go 一次就好: 這裡會先等對方送完 STOP 才重新 START
--
--   多 master 的三件事 (I2C 規格 3.1.7 / 3.1.8):
--   1. 匯流排空閒才開始: 自己監看 START / STOP (bus_busy), 看到 STOP 後再空一段 (1/4 bit) 才送 START
--      兩個 master 剛好同一拍 go 時, 會在同一拍送出 START, 接下來靠 2、3 分出勝負
--      決定送 START 到 SDA 真的拉低還有 2 個 QUARTER, 這段時間也要繼續看: 別人先走就退回去等
--   2. 時脈同步: SCL 是 wired-AND, 誰拉低都算低; 所以
--      放開 SCL 後要等 SCL 真的變高才開始數高電位時間 (hold), 也順便支援 slave 的 clock stretching;
--      高電位期間看到 SCL 被別人拉低, 就跟著提早進低電位 (early)
--   3. 仲裁: 送 '1' (放開 SDA) 卻讀到 '0', 表示有人在送 '0' -> 自己輸了, 立刻放開 SCL、SDA
--      位址或資料比較小的一方會贏, 而且贏的一方完全感覺不到有人競爭 (送出去的波形沒有被破壞)
--
--   bit 時段 = 4 個 1/4 週期 (qph 0..3): 0 = SCL 低 (換 SDA), 1、2 = SCL 高, 3 = SCL 低
--     SDA 在 qph 1 結束時取樣; START = SCL 高時 SDA 1 -> 0, STOP = SCL 高時 SDA 0 -> 1
--   QUARTER: 1/4 個 SCL 週期的 CLK 數 (65 MHz 時 163 約 100 kHz, 加上等 SCL 變高的時間略低一點)
--   TOUT: 匯流排 busy 但 SCL 這麼久都沒動 (例如對方交易做到一半被拔線), 就當作已經空閒
--   腳位拆成 scl_low / sda_low (1 = 拉低) 和 scl_in / sda_in (匯流排實際電位), 上層做 wired-AND
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity i2c_master is
    Generic ( QUARTER : integer := 163;
              FILT    : integer := 8;
              TOUT    : integer := 65000 );
    Port ( CLK     : in  STD_LOGIC;
           RST     : in  STD_LOGIC;
           go      : in  STD_LOGIC;
           addr    : in  STD_LOGIC_VECTOR (6 downto 0);
           wlen    : in  unsigned (2 downto 0);                       -- 0..5
           wdata   : in  STD_LOGIC_VECTOR (39 downto 0);
           rlen    : in  unsigned (2 downto 0);                       -- 0..4
           busy    : out STD_LOGIC;
           done    : out STD_LOGIC;
           nack    : out STD_LOGIC;
           lost    : out STD_LOGIC;
           rdata   : out STD_LOGIC_VECTOR (31 downto 0);
           scl_in  : in  STD_LOGIC;
           sda_in  : in  STD_LOGIC;
           scl_low : out STD_LOGIC;
           sda_low : out STD_LOGIC);
end i2c_master;

architecture Behavioral of i2c_master is
    subtype state_type is STD_LOGIC_VECTOR (3 downto 0);
    constant ST_IDLE  : state_type := "0000";
    constant ST_WAIT  : state_type := "0001";   -- 等匯流排空閒
    constant ST_START : state_type := "0010";   -- 也當 repeated START 用
    constant ST_TX    : state_type := "0011";   -- 8 個時段
    constant ST_TACK  : state_type := "0100";   -- 放開 SDA, 讀 slave 的 ACK
    constant ST_RX    : state_type := "0101";   -- 8 個時段
    constant ST_RACK  : state_type := "0110";   -- 回 ACK (還要讀) 或 NACK (最後一個)
    constant ST_STOP  : state_type := "0111";
    constant ST_LOST  : state_type := "1000";   -- 仲裁輸了, 等對方 STOP

    signal state, nxt     : state_type;
    signal active         : STD_LOGIC;

    signal scl_f, sda_f   : STD_LOGIC;
    signal scl_p, sda_p   : STD_LOGIC;
    signal start_det      : STD_LOGIC;
    signal stop_det       : STD_LOGIC;
    signal bus_busy       : STD_LOGIC;
    signal tcnt           : integer range 0 to TOUT - 1;
    signal free_cnt       : integer range 0 to QUARTER - 1;

    signal qcnt           : integer range 0 to QUARTER - 1;
    signal qph            : unsigned (1 downto 0);
    signal hold, early    : STD_LOGIC;
    signal qtick, adv     : STD_LOGIC;
    signal step, smp      : STD_LOGIC;

    signal addr_r         : STD_LOGIC_VECTOR (6 downto 0);
    signal wlen_r, rlen_r : unsigned (2 downto 0);
    signal wdata_r        : STD_LOGIC_VECTOR (39 downto 0);
    signal widx, ridx     : unsigned (2 downto 0);
    signal bitcnt         : unsigned (2 downto 0);
    signal rs             : STD_LOGIC;                                  -- 下一個 START 是 repeated START
    signal rd_mode        : STD_LOGIC;                                  -- 剛送出的位址是讀
    signal load           : STD_LOGIC;
    signal tx_byte        : STD_LOGIC_VECTOR (7 downto 0);
    signal tx_sh, rx_sh   : STD_LOGIC_VECTOR (7 downto 0);
    signal more           : STD_LOGIC;
    signal nak            : STD_LOGIC;
    signal lost_r         : STD_LOGIC;
    signal done_r         : STD_LOGIC;
    signal rdata_r        : STD_LOGIC_VECTOR (31 downto 0);
    signal scl_n, sda_n   : STD_LOGIC;
    signal scl_r, sda_r   : STD_LOGIC;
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

    ---------------------------------------------------------------- 監看匯流排
    start_det <= scl_f and scl_p and sda_p and not sda_f;
    stop_det  <= scl_f and scl_p and not sda_p and sda_f;

    busy_flag: process(CLK, RST)
        begin
            if RST = '0' then
                bus_busy <= '0';
            elsif CLK'event and CLK = '1' then
                if start_det = '1' then
                    bus_busy <= '1';
                elsif stop_det = '1' or tcnt = TOUT - 1 then
                    bus_busy <= '0';
                end if;
            end if;
        end process;

    t_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                tcnt <= 0;
            elsif CLK'event and CLK = '1' then
                if bus_busy = '0' or scl_f /= scl_p or tcnt = TOUT - 1 then
                    tcnt <= 0;
                else
                    tcnt <= tcnt + 1;
                end if;
            end if;
        end process;

    -- 空閒要連續撐過 1/4 bit 才送 START: 剛好也是規格的 bus free time
    f_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                free_cnt <= 0;
            elsif CLK'event and CLK = '1' then
                if state /= ST_WAIT or bus_busy = '1' then
                    free_cnt <= 0;
                elsif free_cnt /= QUARTER - 1 then
                    free_cnt <= free_cnt + 1;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- bit 時段計時
    active <= '1' when state = ST_START or state = ST_TX or state = ST_TACK or
                       state = ST_RX or state = ST_RACK or state = ST_STOP else '0';

    -- hold: 已經放開 SCL, 但匯流排上還是低 (別的 master 還沒放 / slave 在拉長), 先不數
    -- early: 高電位期間 SCL 被別人拉低, 跟著進低電位, 兩個 master 的 SCL 才會一起走
    hold  <= '1' when active = '1' and qph = "01" and scl_f = '0' else '0';
    early <= '1' when active = '1' and qph = "10" and scl_f = '0' else '0';

    q_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                qcnt <= 0;
            elsif CLK'event and CLK = '1' then
                if active = '0' or hold = '1' or early = '1' or qcnt = QUARTER - 1 then
                    qcnt <= 0;
                else
                    qcnt <= qcnt + 1;
                end if;
            end if;
        end process;

    qtick <= '1' when active = '1' and hold = '0' and qcnt = QUARTER - 1 else '0';
    adv   <= qtick or early;

    ph_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                qph <= "00";
            elsif CLK'event and CLK = '1' then
                if active = '0' then
                    qph <= "00";
                elsif adv = '1' then
                    qph <= qph + 1;
                end if;
            end if;
        end process;

    step <= '1' when adv = '1' and qph = "11" else '0';
    smp  <= '1' when adv = '1' and qph = "01" else '0';

    ---------------------------------------------------------------- 狀態機
    more <= '1' when ridx /= rlen_r else '0';

    nxt <= ST_WAIT  when state = ST_IDLE and go = '1' else
           ST_START when state = ST_WAIT and free_cnt = QUARTER - 1 and bus_busy = '0' else
           -- 還沒拉低 SDA 之前別人先送了 START: 退回去等, 不然會在對方送位址時把 SDA 拉低
           ST_WAIT  when state = ST_START and rs = '0' and qph(1) = '0' and bus_busy = '1' else
           ST_TX    when state = ST_START and step = '1' else
           ST_LOST  when state = ST_TX and smp = '1' and tx_sh(7) = '1' and sda_f = '0' else
           ST_TACK  when state = ST_TX and step = '1' and bitcnt = 7 else
           ST_STOP  when state = ST_TACK and step = '1' and nak = '1' else
           ST_RX    when state = ST_TACK and step = '1' and rd_mode = '1' else
           ST_TX    when state = ST_TACK and step = '1' and widx /= wlen_r else
           ST_START when state = ST_TACK and step = '1' and rlen_r /= 0 else
           ST_STOP  when state = ST_TACK and step = '1' else
           ST_RACK  when state = ST_RX and step = '1' and bitcnt = 7 else
           ST_RX    when state = ST_RACK and step = '1' and more = '1' else
           ST_STOP  when state = ST_RACK and step = '1' else
           ST_IDLE  when state = ST_STOP and step = '1' else
           ST_IDLE  when state = ST_LOST and bus_busy = '0' else
           state;

    fsm: process(CLK, RST)
        begin
            if RST = '0' then
                state <= ST_IDLE;
            elsif CLK'event and CLK = '1' then
                state <= nxt;
            end if;
        end process;

    -- go 那一拍把交易內容記下來, 使用者之後改輸入不影響這次交易
    addr_reg: process(CLK, RST)
        begin
            if RST = '0' then
                addr_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE and go = '1' then
                    addr_r <= addr;
                end if;
            end if;
        end process;

    wlen_reg: process(CLK, RST)
        begin
            if RST = '0' then
                wlen_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE and go = '1' then
                    wlen_r <= wlen;
                end if;
            end if;
        end process;

    rlen_reg: process(CLK, RST)
        begin
            if RST = '0' then
                rlen_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE and go = '1' then
                    rlen_r <= rlen;
                end if;
            end if;
        end process;

    wdata_reg: process(CLK, RST)
        begin
            if RST = '0' then
                wdata_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE and go = '1' then
                    wdata_r <= wdata;
                end if;
            end if;
        end process;

    rs_flag: process(CLK, RST)
        begin
            if RST = '0' then
                rs <= '0';
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE then
                    rs <= '0';
                elsif state = ST_TACK and nxt = ST_START then
                    rs <= '1';
                end if;
            end if;
        end process;

    load <= '1' when nxt = ST_TX and state /= ST_TX else '0';

    -- 位址 byte: 第一次 START 時有東西要寫就是 W; repeated START 或只讀就是 R
    tx_byte <= addr_r & '1' when state = ST_START and (rs = '1' or wlen_r = 0) else
               addr_r & '0' when state = ST_START else
               wdata_r(39 downto 32) when widx = 0 else
               wdata_r(31 downto 24) when widx = 1 else
               wdata_r(23 downto 16) when widx = 2 else
               wdata_r(15 downto 8)  when widx = 3 else
               wdata_r(7 downto 0);

    rd_flag: process(CLK, RST)
        begin
            if RST = '0' then
                rd_mode <= '0';
            elsif CLK'event and CLK = '1' then
                if load = '1' and state = ST_START then
                    rd_mode <= tx_byte(0);
                end if;
            end if;
        end process;

    w_idx: process(CLK, RST)
        begin
            if RST = '0' then
                widx <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE then
                    widx <= (others => '0');
                elsif load = '1' and state = ST_TACK then
                    widx <= widx + 1;
                end if;
            end if;
        end process;

    r_idx: process(CLK, RST)
        begin
            if RST = '0' then
                ridx <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE then
                    ridx <= (others => '0');
                elsif state = ST_RX and step = '1' and bitcnt = 7 then
                    ridx <= ridx + 1;
                end if;
            end if;
        end process;

    bit_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                bitcnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state /= ST_TX and state /= ST_RX then
                    bitcnt <= (others => '0');
                elsif step = '1' then
                    bitcnt <= bitcnt + 1;
                end if;
            end if;
        end process;

    -- 時段結束 (SCL 低) 才移位, SDA 不會在 SCL 高的時候變
    tx_reg: process(CLK, RST)
        begin
            if RST = '0' then
                tx_sh <= (others => '1');
            elsif CLK'event and CLK = '1' then
                if load = '1' then
                    tx_sh <= tx_byte;
                elsif state = ST_TX and step = '1' then
                    tx_sh <= tx_sh(6 downto 0) & '1';
                end if;
            end if;
        end process;

    rx_reg: process(CLK, RST)
        begin
            if RST = '0' then
                rx_sh <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = ST_RX and smp = '1' then
                    rx_sh <= rx_sh(6 downto 0) & sda_f;
                end if;
            end if;
        end process;

    rdata_reg: process(CLK, RST)
        begin
            if RST = '0' then
                rdata_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = ST_RX and step = '1' and bitcnt = 7 then
                    case to_integer(ridx) is
                        when 0      => rdata_r(31 downto 24) <= rx_sh;
                        when 1      => rdata_r(23 downto 16) <= rx_sh;
                        when 2      => rdata_r(15 downto 8)  <= rx_sh;
                        when others => rdata_r(7 downto 0)   <= rx_sh;
                    end case;
                end if;
            end if;
        end process;

    nak_flag: process(CLK, RST)
        begin
            if RST = '0' then
                nak <= '0';
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE and go = '1' then
                    nak <= '0';
                elsif state = ST_TACK and smp = '1' and sda_f = '1' then
                    nak <= '1';
                end if;
            end if;
        end process;

    lost_flag: process(CLK, RST)
        begin
            if RST = '0' then
                lost_r <= '0';
            elsif CLK'event and CLK = '1' then
                if state = ST_IDLE and go = '1' then
                    lost_r <= '0';
                elsif nxt = ST_LOST and state /= ST_LOST then
                    lost_r <= '1';
                end if;
            end if;
        end process;

    done_reg: process(CLK, RST)
        begin
            if RST = '0' then
                done_r <= '0';
            elsif CLK'event and CLK = '1' then
                if nxt = ST_IDLE and state /= ST_IDLE then
                    done_r <= '1';
                else
                    done_r <= '0';
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 腳位
    -- START 從空閒開始時 SCL 本來就高, 不先拉低 (別的 master 才不會看到一個奇怪的 SCL 脈衝)
    scl_n <= '1' when active = '0' else
             '0' when state = ST_START and rs = '0' and qph = "11" else
             '1' when state = ST_START and rs = '0' else
             '0' when state = ST_STOP and qph = "00" else
             '1' when state = ST_STOP else
             '1' when qph = "01" or qph = "10" else
             '0';
    sda_n <= not qph(1) when state = ST_START else
             qph(1)     when state = ST_STOP else
             tx_sh(7)   when state = ST_TX else
             not more   when state = ST_RACK else
             '1';

    -- 輸出先經暫存器, 組合邏輯的突波才不會變成 SCL 邊緣
    scl_reg: process(CLK, RST)
        begin
            if RST = '0' then
                scl_r <= '1';
            elsif CLK'event and CLK = '1' then
                scl_r <= scl_n;
            end if;
        end process;

    sda_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sda_r <= '1';
            elsif CLK'event and CLK = '1' then
                sda_r <= sda_n;
            end if;
        end process;

    scl_low <= not scl_r;
    sda_low <= not sda_r;
    busy    <= '0' when state = ST_IDLE else '1';
    done    <= done_r;
    nack    <= nak;
    lost    <= lost_r;
    rdata   <= rdata_r;
end Behavioral;
