----------------------------------------------------------------------------------
-- Module Name: fm_masters - Behavioral
-- Description: 匯流排上的兩個 master 和它們每個 frame 的工作
--   M1 控制器: 每個 frame 寫遊戲 slave   W 0x42 [0x00][按鈕]
--   M2 記分橋: 每個 frame 讀遊戲 slave   W 0x42 [0x10] Sr R 0x42 -> 4 byte (分數高/低、狀態、等級)
--              讀到後寫記分板 slave      W 0x43 [0x00][4 byte]
--   兩個 master 同一個 frame_tick 出發, 同一拍送出 START, 位址 byte 都是 0x42+W 完全一樣,
--     第 2 個 byte 0x00 / 0x10 到 bit 4 才不同: M1 送 0、M2 送 1 -> M2 發現自己輸了, 放開匯流排,
--     等 M1 的 STOP 之後重來; 所以每個 frame 都有一次真正的仲裁可以看 (示波器 / 螢幕下方的波形)
--   stagger (SW2): M2 晚 HALF 個 CLK (約半個 frame) 才出發, 兩邊不會撞在一起, 當對照組
--   lost -> 馬上再 go (master 自己會等匯流排空閒); nack -> 這個 frame 放棄, 計數, 下個 frame 再來
--   計數 (16 bit, 會繞回): M1 成功、M2 成功 (寫完記分板才算)、仲裁輸幾次、NACK 幾次
--   lost_ev: 任一個 master 剛輸掉仲裁的那一拍 (給波形擷取標紅線)
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

entity fm_masters is
    Generic ( QUARTER : integer := 163;
              FILT    : integer := 8;
              TOUT    : integer := 65000;
              HALF    : integer := 540000 );
    Port ( CLK      : in  STD_LOGIC;
           RST      : in  STD_LOGIC;
           tick     : in  STD_LOGIC;
           stagger  : in  STD_LOGIC;
           btn      : in  STD_LOGIC_VECTOR (7 downto 0);
           scl_in   : in  STD_LOGIC;
           sda_in   : in  STD_LOGIC;
           scl_low  : out STD_LOGIC;
           sda_low  : out STD_LOGIC;
           m1_ok    : out unsigned (15 downto 0);
           m2_ok    : out unsigned (15 downto 0);
           lost_cnt : out unsigned (15 downto 0);
           nack_cnt : out unsigned (15 downto 0);
           m1_nack  : out STD_LOGIC;
           m2_nack  : out STD_LOGIC;
           lost_ev  : out STD_LOGIC);
end fm_masters;

architecture Behavioral of fm_masters is
    constant GAME_A  : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(GAME_ADDR, 7));
    constant SCORE_A : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(SCORE_ADDR, 7));
    constant BTN_R8  : STD_LOGIC_VECTOR (7 downto 0) := STD_LOGIC_VECTOR(to_unsigned(REG_BTN, 8));
    constant SCO_R8  : STD_LOGIC_VECTOR (7 downto 0) := STD_LOGIC_VECTOR(to_unsigned(REG_SCORE, 8));
    constant LEN0    : unsigned (2 downto 0) := "000";
    constant LEN2    : unsigned (2 downto 0) := "010";

    signal go1, go2           : STD_LOGIC;
    signal busy1, busy2       : STD_LOGIC;
    signal done1, done2       : STD_LOGIC;
    signal nack1, nack2       : STD_LOGIC;
    signal lost1, lost2       : STD_LOGIC;
    signal lost1_d, lost2_d   : STD_LOGIC;
    signal rdata1, rdata2     : STD_LOGIC_VECTOR (31 downto 0);
    signal wdata1             : STD_LOGIC_VECTOR (39 downto 0);
    signal scl1, sda1         : STD_LOGIC;
    signal scl2, sda2         : STD_LOGIC;

    signal dly                : integer range 0 to HALF;
    signal trig2              : STD_LOGIC;
    signal start0, start1     : STD_LOGIC;
    signal retry2             : STD_LOGIC;
    signal job                : STD_LOGIC;                              -- 0 = 讀 0x42, 1 = 寫 0x43
    signal sel_job            : STD_LOGIC;
    signal addr2              : STD_LOGIC_VECTOR (6 downto 0);
    signal wlen2, rlen2       : unsigned (2 downto 0);
    signal wdata2             : STD_LOGIC_VECTOR (39 downto 0);
    signal copy               : STD_LOGIC_VECTOR (31 downto 0);         -- 讀到的 4 byte

    signal ok1_r, ok2_r       : unsigned (15 downto 0);
    signal lost_r, nack_r     : unsigned (15 downto 0);
    signal n1_r, n2_r         : STD_LOGIC;
    signal ev1, ev2           : STD_LOGIC;
begin
    ---------------------------------------------------------------- M1 控制器
    wdata1 <= BTN_R8 & btn & x"000000";
    go1    <= (tick and not busy1) or (done1 and lost1);

    m1: entity work.i2c_master
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => RST,
                   go      => go1,
                   addr    => GAME_A,
                   wlen    => LEN2,
                   wdata   => wdata1,
                   rlen    => LEN0,
                   busy    => busy1,
                   done    => done1,
                   nack    => nack1,
                   lost    => lost1,
                   rdata   => rdata1,
                   scl_in  => scl_in,
                   sda_in  => sda_in,
                   scl_low => scl1,
                   sda_low => sda1 );

    ---------------------------------------------------------------- M2 記分橋
    dly_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                dly <= 0;
            elsif CLK'event and CLK = '1' then
                if tick = '1' and stagger = '1' then
                    dly <= HALF;
                elsif dly /= 0 then
                    dly <= dly - 1;
                end if;
            end if;
        end process;

    trig2 <= '1' when (tick = '1' and stagger = '0') or (stagger = '1' and dly = 1) else '0';

    start0  <= trig2 and not busy2;
    start1  <= done2 and not lost2 and not nack2 and not job;
    retry2  <= done2 and lost2;
    go2     <= start0 or start1 or retry2;
    -- 這次 go 要做哪個工作 (job 暫存器下一拍才會更新, 這一拍的位址 / 資料要先選對)
    sel_job <= '1' when start1 = '1' or (retry2 = '1' and job = '1') else '0';

    job_reg: process(CLK, RST)
        begin
            if RST = '0' then
                job <= '0';
            elsif CLK'event and CLK = '1' then
                if go2 = '1' then
                    job <= sel_job;
                end if;
            end if;
        end process;

    copy_reg: process(CLK, RST)
        begin
            if RST = '0' then
                copy <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if start1 = '1' then
                    copy <= rdata2;
                end if;
            end if;
        end process;

    addr2  <= SCORE_A when sel_job = '1' else GAME_A;
    wlen2  <= to_unsigned(5, 3) when sel_job = '1' else to_unsigned(1, 3);
    rlen2  <= to_unsigned(0, 3) when sel_job = '1' else to_unsigned(4, 3);
    -- start1 那一拍 copy 還沒更新, 直接用 master 的 rdata; 重試時用存起來的 copy
    wdata2 <= x"00" & rdata2 when start1 = '1' else
              x"00" & copy   when sel_job = '1' else
              SCO_R8 & x"00000000";

    m2: entity work.i2c_master
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => RST,
                   go      => go2,
                   addr    => addr2,
                   wlen    => wlen2,
                   wdata   => wdata2,
                   rlen    => rlen2,
                   busy    => busy2,
                   done    => done2,
                   nack    => nack2,
                   lost    => lost2,
                   rdata   => rdata2,
                   scl_in  => scl_in,
                   sda_in  => sda_in,
                   scl_low => scl2,
                   sda_low => sda2 );

    -- 同一側的 master 在晶片裡先 wired-AND: 任一個拉低就拉低
    scl_low <= scl1 or scl2;
    sda_low <= sda1 or sda2;

    ---------------------------------------------------------------- 統計
    ok1_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                ok1_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if done1 = '1' and lost1 = '0' and nack1 = '0' then
                    ok1_r <= ok1_r + 1;
                end if;
            end if;
        end process;

    ok2_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                ok2_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if done2 = '1' and lost2 = '0' and nack2 = '0' and job = '1' then
                    ok2_r <= ok2_r + 1;
                end if;
            end if;
        end process;

    lost1_dly: process(CLK, RST)
        begin
            if RST = '0' then
                lost1_d <= '0';
            elsif CLK'event and CLK = '1' then
                lost1_d <= lost1;
            end if;
        end process;

    lost2_dly: process(CLK, RST)
        begin
            if RST = '0' then
                lost2_d <= '0';
            elsif CLK'event and CLK = '1' then
                lost2_d <= lost2;
            end if;
        end process;

    ev1 <= lost1 and not lost1_d;
    ev2 <= lost2 and not lost2_d;

    lost_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                lost_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if ev1 = '1' and ev2 = '1' then
                    lost_r <= lost_r + 2;
                elsif ev1 = '1' or ev2 = '1' then
                    lost_r <= lost_r + 1;
                end if;
            end if;
        end process;

    nack_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                nack_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if done1 = '1' and nack1 = '1' and done2 = '1' and nack2 = '1' then
                    nack_r <= nack_r + 2;
                elsif (done1 = '1' and nack1 = '1') or (done2 = '1' and nack2 = '1') then
                    nack_r <= nack_r + 1;
                end if;
            end if;
        end process;

    n1_flag: process(CLK, RST)
        begin
            if RST = '0' then
                n1_r <= '0';
            elsif CLK'event and CLK = '1' then
                if done1 = '1' and lost1 = '0' then
                    n1_r <= nack1;
                end if;
            end if;
        end process;

    n2_flag: process(CLK, RST)
        begin
            if RST = '0' then
                n2_r <= '0';
            elsif CLK'event and CLK = '1' then
                if done2 = '1' and lost2 = '0' then
                    n2_r <= nack2;
                end if;
            end if;
        end process;

    m1_ok    <= ok1_r;
    m2_ok    <= ok2_r;
    lost_cnt <= lost_r;
    nack_cnt <= nack_r;
    m1_nack  <= n1_r;
    m2_nack  <= n2_r;
    lost_ev  <= ev1 or ev2;
end Behavioral;
