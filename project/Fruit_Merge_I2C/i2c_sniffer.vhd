----------------------------------------------------------------------------------
-- Module Name: i2c_sniffer - Behavioral
-- Description: 被動監聽 I2C 匯流排 (只讀, 不會推任何線), 把一筆交易的波形存起來給螢幕畫 (Bonus: 可視化)
--   每個 frame_tick 重新準備 (SW0 freeze 時不準備, 畫面停在上一筆); 準備好後第一個 START 開始擷取,
--     每 SDIV 個 CLK 存一個取樣 {lost, tag, SDA, SCL}, 看到 STOP 後再多存 TAIL 個才結束, 最多 1024 個
--   同時解碼: 數 SCL 邊緣知道現在是位址 / R/W / ACK / 資料哪一種 bit (tag, 畫底色),
--     每收完一個 byte 記下它從第幾個取樣開始、值多少、有沒有 ACK (畫在波形下方的 hex 標籤)
--   lost_ev (有 master 剛輸掉仲裁) 存進取樣的 lost bit, 畫成紅線
--   only_lost (SW1): 擷取完發現這筆沒有仲裁失敗就丟掉, 畫面只換成有仲裁的那幾筆
--   雙緩衝: 擷取寫在背後那一份, 確定要顯示才整份切換, 畫面不會看到寫到一半的波形
--     記憶體 2 x 1024 x 6 bit, 一個寫埠 + 一個讀埠 (繪圖用), 合成成 BRAM
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

entity i2c_sniffer is
    Generic ( SDIV : integer := 40;
              FILT : integer := 8;
              TAIL : integer := 24 );
    Port ( CLK       : in  STD_LOGIC;
           RST       : in  STD_LOGIC;
           scl_in    : in  STD_LOGIC;
           sda_in    : in  STD_LOGIC;
           tick      : in  STD_LOGIC;
           freeze    : in  STD_LOGIC;
           only_lost : in  STD_LOGIC;
           lost_ev   : in  STD_LOGIC;
           rd_addr   : in  unsigned (9 downto 0);
           rd_q      : out STD_LOGIC_VECTOR (5 downto 0);
           length    : out unsigned (10 downto 0);
           cap_lost  : out STD_LOGIC;
           lab_n     : out unsigned (3 downto 0);
           lab_pos   : out u10_arr (0 to NLAB - 1);
           lab_val   : out b8_arr (0 to NLAB - 1);
           lab_addr  : out STD_LOGIC_VECTOR (NLAB - 1 downto 0);
           lab_nack  : out STD_LOGIC_VECTOR (NLAB - 1 downto 0));
end i2c_sniffer;

architecture Behavioral of i2c_sniffer is
    type mem_type is array (0 to 2047) of STD_LOGIC_VECTOR (5 downto 0);

    signal scl_f, sda_f : STD_LOGIC;
    signal scl_p, sda_p : STD_LOGIC;
    signal rise, fall   : STD_LOGIC;
    signal start_det    : STD_LOGIC;
    signal stop_det     : STD_LOGIC;

    -- 解碼 (一直在跑, 和有沒有擷取無關)
    signal in_ss        : STD_LOGIC;                                    -- START 之後、第一個 SCL 下降之前
    signal bitn         : integer range 0 to 8;
    signal isaddr       : STD_LOGIC;
    signal bsh          : STD_LOGIC_VECTOR (7 downto 0);
    signal tag          : STD_LOGIC_VECTOR (2 downto 0);

    -- 擷取
    signal armed        : STD_LOGIC;
    signal cap          : STD_LOGIC;
    signal begin_cap    : STD_LOGIC;
    signal ending       : STD_LOGIC;
    signal tail_cnt     : integer range 0 to TAIL;
    signal scnt         : integer range 0 to SDIV - 1;
    signal stick        : STD_LOGIC;
    signal fin          : STD_LOGIC;
    signal accept       : STD_LOGIC;
    signal wa           : unsigned (9 downto 0);
    signal sb           : STD_LOGIC;                                    -- 顯示中的那一份
    signal lost_pend    : STD_LOGIC;
    signal lost_seen    : STD_LOGIC;
    signal wdat         : STD_LOGIC_VECTOR (5 downto 0);
    signal waddr        : unsigned (10 downto 0);
    signal mem          : mem_type;
    signal q_r          : STD_LOGIC_VECTOR (5 downto 0);
    signal byte_start   : unsigned (9 downto 0);
    signal commit       : STD_LOGIC;

    signal c_n          : integer range 0 to NLAB;
    signal c_pos        : u10_arr (0 to NLAB - 1);
    signal c_val        : b8_arr (0 to NLAB - 1);
    signal c_addr       : STD_LOGIC_VECTOR (NLAB - 1 downto 0);
    signal c_nack       : STD_LOGIC_VECTOR (NLAB - 1 downto 0);
    signal s_n          : integer range 0 to NLAB;
    signal s_pos        : u10_arr (0 to NLAB - 1);
    signal s_val        : b8_arr (0 to NLAB - 1);
    signal s_addr       : STD_LOGIC_VECTOR (NLAB - 1 downto 0);
    signal s_nack       : STD_LOGIC_VECTOR (NLAB - 1 downto 0);
    signal s_len        : unsigned (10 downto 0);
    signal s_lost       : STD_LOGIC;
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

    ---------------------------------------------------------------- 解碼
    ss_flag: process(CLK, RST)
        begin
            if RST = '0' then
                in_ss <= '0';
            elsif CLK'event and CLK = '1' then
                if start_det = '1' then
                    in_ss <= '1';
                elsif fall = '1' then
                    in_ss <= '0';
                end if;
            end if;
        end process;

    -- 第 0..7 個 bit 是資料 (位址), 第 8 個是 ACK; ACK 那個 bit 的 SCL 下降後換下一個 byte
    bit_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                bitn <= 0;
            elsif CLK'event and CLK = '1' then
                if start_det = '1' then
                    bitn <= 0;
                elsif fall = '1' and in_ss = '0' then
                    if bitn = 8 then
                        bitn <= 0;
                    else
                        bitn <= bitn + 1;
                    end if;
                end if;
            end if;
        end process;

    addr_flag: process(CLK, RST)
        begin
            if RST = '0' then
                isaddr <= '0';
            elsif CLK'event and CLK = '1' then
                if start_det = '1' then
                    isaddr <= '1';
                elsif fall = '1' and in_ss = '0' and bitn = 8 then
                    isaddr <= '0';
                end if;
            end if;
        end process;

    bsh_reg: process(CLK, RST)
        begin
            if RST = '0' then
                bsh <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if rise = '1' and in_ss = '0' and bitn < 8 then
                    bsh <= bsh(6 downto 0) & sda_f;
                end if;
            end if;
        end process;

    tag <= STD_LOGIC_VECTOR(to_unsigned(TG_SP, 3))   when in_ss = '1' or ending = '1' else
           STD_LOGIC_VECTOR(to_unsigned(TG_ADDR, 3)) when isaddr = '1' and bitn < 7 else
           STD_LOGIC_VECTOR(to_unsigned(TG_RW, 3))   when isaddr = '1' and bitn = 7 else
           STD_LOGIC_VECTOR(to_unsigned(TG_ACK, 3))  when bitn = 8 and sda_f = '0' else
           STD_LOGIC_VECTOR(to_unsigned(TG_NACK, 3)) when bitn = 8 else
           STD_LOGIC_VECTOR(to_unsigned(TG_DATA, 3));

    ---------------------------------------------------------------- 擷取控制
    armed_flag: process(CLK, RST)
        begin
            if RST = '0' then
                armed <= '0';
            elsif CLK'event and CLK = '1' then
                if tick = '1' and freeze = '0' then
                    armed <= '1';
                elsif begin_cap = '1' or freeze = '1' then
                    armed <= '0';
                end if;
            end if;
        end process;

    begin_cap <= armed and not cap and start_det;

    s_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                scnt <= 0;
            elsif CLK'event and CLK = '1' then
                if begin_cap = '1' or scnt = SDIV - 1 then
                    scnt <= 0;
                else
                    scnt <= scnt + 1;
                end if;
            end if;
        end process;

    -- 開始那一拍就存第一個取樣 (START 的 SDA 下降)
    stick  <= '1' when begin_cap = '1' or (cap = '1' and scnt = SDIV - 1) else '0';
    fin    <= '1' when cap = '1' and stick = '1' and
                       (wa = 1023 or (ending = '1' and tail_cnt = TAIL - 1)) else '0';
    accept <= fin and (not only_lost or lost_seen or lost_pend or lost_ev);

    cap_flag: process(CLK, RST)
        begin
            if RST = '0' then
                cap <= '0';
            elsif CLK'event and CLK = '1' then
                if begin_cap = '1' then
                    cap <= '1';
                elsif fin = '1' then
                    cap <= '0';
                end if;
            end if;
        end process;

    end_flag: process(CLK, RST)
        begin
            if RST = '0' then
                ending <= '0';
            elsif CLK'event and CLK = '1' then
                if begin_cap = '1' or fin = '1' then
                    ending <= '0';
                elsif cap = '1' and stop_det = '1' then
                    ending <= '1';
                end if;
            end if;
        end process;

    tail_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                tail_cnt <= 0;
            elsif CLK'event and CLK = '1' then
                if ending = '0' then
                    tail_cnt <= 0;
                elsif stick = '1' and tail_cnt /= TAIL then
                    tail_cnt <= tail_cnt + 1;
                end if;
            end if;
        end process;

    wa_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                wa <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if begin_cap = '1' then
                    wa <= to_unsigned(1, 10);
                elsif stick = '1' and fin = '0' then
                    wa <= wa + 1;
                end if;
            end if;
        end process;

    lost_p_flag: process(CLK, RST)
        begin
            if RST = '0' then
                lost_pend <= '0';
            elsif CLK'event and CLK = '1' then
                if stick = '1' then
                    lost_pend <= '0';
                elsif lost_ev = '1' then
                    lost_pend <= '1';
                end if;
            end if;
        end process;

    lost_s_flag: process(CLK, RST)
        begin
            if RST = '0' then
                lost_seen <= '0';
            elsif CLK'event and CLK = '1' then
                if begin_cap = '1' then
                    lost_seen <= lost_ev;
                elsif cap = '1' and lost_ev = '1' then
                    lost_seen <= '1';
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 記憶體
    wdat <= (lost_pend or lost_ev) & tag & sda_f & scl_f;

    -- begin_cap 那一拍 wa 還是上一筆的值, 第一個取樣固定寫在 0
    waddr <= (not sb) & "0000000000" when begin_cap = '1' else (not sb) & wa;

    mem_w: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if stick = '1' then
                    mem(to_integer(waddr)) <= wdat;
                end if;
            end if;
        end process;

    mem_r: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                q_r <= mem(to_integer(sb & rd_addr));
            end if;
        end process;

    sb_flag: process(CLK, RST)
        begin
            if RST = '0' then
                sb <= '0';
            elsif CLK'event and CLK = '1' then
                if accept = '1' then
                    sb <= not sb;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- byte 標籤
    -- byte 從 START 後 (或上一個 ACK 後) 的 SCL 下降開始; 收到 ACK bit 的 SCL 上升時就知道值和 ACK
    bstart_reg: process(CLK, RST)
        begin
            if RST = '0' then
                byte_start <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if fall = '1' and (in_ss = '1' or bitn = 8) then
                    byte_start <= wa;
                end if;
            end if;
        end process;

    commit <= '1' when cap = '1' and rise = '1' and in_ss = '0' and bitn = 8 and c_n /= NLAB else '0';

    c_n_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                c_n <= 0;
            elsif CLK'event and CLK = '1' then
                if begin_cap = '1' then
                    c_n <= 0;
                elsif commit = '1' then
                    c_n <= c_n + 1;
                end if;
            end if;
        end process;

    c_pos_reg: process(CLK, RST)
        begin
            if RST = '0' then
                c_pos <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if commit = '1' then
                    c_pos(c_n) <= byte_start;
                end if;
            end if;
        end process;

    c_val_reg: process(CLK, RST)
        begin
            if RST = '0' then
                c_val <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if commit = '1' then
                    c_val(c_n) <= bsh;
                end if;
            end if;
        end process;

    c_addr_reg: process(CLK, RST)
        begin
            if RST = '0' then
                c_addr <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if commit = '1' then
                    c_addr(c_n) <= isaddr;
                end if;
            end if;
        end process;

    c_nack_reg: process(CLK, RST)
        begin
            if RST = '0' then
                c_nack <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if commit = '1' then
                    c_nack(c_n) <= sda_f;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 顯示那一份 (accept 時整份抄過去)
    s_n_reg: process(CLK, RST)
        begin
            if RST = '0' then
                s_n <= 0;
            elsif CLK'event and CLK = '1' then
                if accept = '1' then
                    s_n <= c_n;
                end if;
            end if;
        end process;

    s_pos_reg: process(CLK, RST)
        begin
            if RST = '0' then
                s_pos <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if accept = '1' then
                    s_pos <= c_pos;
                end if;
            end if;
        end process;

    s_val_reg: process(CLK, RST)
        begin
            if RST = '0' then
                s_val <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if accept = '1' then
                    s_val <= c_val;
                end if;
            end if;
        end process;

    s_addr_reg: process(CLK, RST)
        begin
            if RST = '0' then
                s_addr <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if accept = '1' then
                    s_addr <= c_addr;
                end if;
            end if;
        end process;

    s_nack_reg: process(CLK, RST)
        begin
            if RST = '0' then
                s_nack <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if accept = '1' then
                    s_nack <= c_nack;
                end if;
            end if;
        end process;

    s_len_reg: process(CLK, RST)
        begin
            if RST = '0' then
                s_len <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if accept = '1' then
                    s_len <= resize(wa, 11) + 1;
                end if;
            end if;
        end process;

    s_lost_reg: process(CLK, RST)
        begin
            if RST = '0' then
                s_lost <= '0';
            elsif CLK'event and CLK = '1' then
                if accept = '1' then
                    s_lost <= lost_seen or lost_pend or lost_ev;
                end if;
            end if;
        end process;

    rd_q     <= q_r;
    length   <= s_len;
    cap_lost <= s_lost;
    lab_n    <= to_unsigned(s_n, 4);
    lab_pos  <= s_pos;
    lab_val  <= s_val;
    lab_addr <= s_addr;
    lab_nack <= s_nack;
end Behavioral;
