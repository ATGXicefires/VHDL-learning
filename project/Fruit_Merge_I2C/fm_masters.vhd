----------------------------------------------------------------------------------
-- Module Name: fm_masters - Behavioral
-- Description: 匯流排上的三個 master 和它們每個 frame 的工作
--   M1 控制器: 每個 frame 寫遊戲 slave   W 0x42 [0x00][按鈕]
--   M2 記分橋: 每個 frame 讀遊戲 slave   W 0x42 [0x10] Sr R 0x42 -> 4 byte (分數高/低、狀態、等級)
--              讀到後寫記分板 slave      W 0x43 [0x00][4 byte]
--   兩個 master 同一個 frame_tick 出發, 同一拍送出 START, 位址 byte 都是 0x42+W 完全一樣,
--     第 2 個 byte 0x00 / 0x10 到 bit 4 才不同: M1 送 0、M2 送 1 -> M2 發現自己輸了, 放開匯流排,
--     等 M1 的 STOP 之後重來; 所以每個 frame 都有一次真正的仲裁可以看 (示波器 / 螢幕下方的波形)
--   M3 PS 橋: 對象是 Zynq PS 的硬體 I2C1 (slave 0x50, Xilinx 做在矽晶片上的控制器, 不是自己寫的)
--              W 0x50 [分數高][分數低][狀態][等級] (M2 讀到的那 4 byte, 沒有暫存器位址 byte)
--              STOP 後再 R 0x50 -> 1 byte = 電腦終端機上打的值 (ps_val)
--              寫和讀分成兩筆交易 (中間有 STOP): PS 那邊用 STOP (COMP 中斷) 分辨一筆寫入結束,
--              不用處理 repeated START 時 FIFO 裡還沒取走的資料
--              frame 的 1/4 處才出發 (QDLY), 平常不和 M1 / M2 撞; 和 PS 自己的 master 仍可能真的仲裁
--              0x50 NACK (PS 程式沒在跑、PS 那組杜邦線沒接) 只記在 m3_nack, 不算進 nack_cnt,
--              遊戲本身不受影響
--   M4 APB 橋: PS 經 APB 寫 apb_regs 的 REG0 / REG1 (led_go 一拍) -> W 0x44 [00][REG0][REG1]
--              寫進 LED slave 0x44 的兩個暫存器 (路徑: PS -> 暫存器 -> 自己的 master -> slave -> LED)
--              不跟 frame 走: PS 什麼時候寫就什麼時候送, 和其他 master 撞到就靠仲裁, 輸了再送
--              正在送時 PS 又寫: 先記著 (pend4), 送完再送一次最新的值, 不會漏掉最後一次寫入
--   stagger (SW2): M2 晚 HALF 個 CLK (約半個 frame) 才出發, 兩邊不會撞在一起, 當對照組
--   lost -> 馬上再 go (master 自己會等匯流排空閒); nack -> 這個 frame 放棄, 計數, 下個 frame 再來
--   計數 (16 bit, 會繞回): M1 成功、M2 成功 (寫完記分板才算)、M3 成功 (讀回 ps_val 才算)、M4 成功、
--     仲裁輸幾次 (四個 master 合計)、NACK 幾次 (只算 M1 / M2)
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
           m3_ok    : out unsigned (15 downto 0);
           m1_nack  : out STD_LOGIC;
           m2_nack  : out STD_LOGIC;
           m3_nack  : out STD_LOGIC;
           ps_val   : out STD_LOGIC_VECTOR (7 downto 0);
           led_go   : in  STD_LOGIC;
           led_d0   : in  STD_LOGIC_VECTOR (7 downto 0);
           led_d1   : in  STD_LOGIC_VECTOR (7 downto 0);
           m4_ok    : out unsigned (15 downto 0);
           m4_nack  : out STD_LOGIC;
           m4_busy  : out STD_LOGIC;
           lost_ev  : out STD_LOGIC);
end fm_masters;

architecture Behavioral of fm_masters is
    constant GAME_A  : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(GAME_ADDR, 7));
    constant SCORE_A : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(SCORE_ADDR, 7));
    constant BTN_R8  : STD_LOGIC_VECTOR (7 downto 0) := STD_LOGIC_VECTOR(to_unsigned(REG_BTN, 8));
    constant SCO_R8  : STD_LOGIC_VECTOR (7 downto 0) := STD_LOGIC_VECTOR(to_unsigned(REG_SCORE, 8));
    constant PS_A    : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(PS_ADDR, 7));
    constant LED_A   : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(LED_ADDR, 7));
    constant QDLY    : integer := HALF / 2;
    constant LEN0    : unsigned (2 downto 0) := "000";
    constant LEN2    : unsigned (2 downto 0) := "010";
    constant LEN3    : unsigned (2 downto 0) := "011";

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

    -- M3
    signal go3, busy3, done3  : STD_LOGIC;
    signal nack3, lost3       : STD_LOGIC;
    signal lost3_d            : STD_LOGIC;
    signal rdata3             : STD_LOGIC_VECTOR (31 downto 0);
    signal scl3, sda3         : STD_LOGIC;
    signal dly3               : integer range 0 to QDLY;
    signal s3_0, s3_1, retry3 : STD_LOGIC;
    signal job3, sel3         : STD_LOGIC;                              -- 0 = 寫 0x50, 1 = 讀 0x50
    signal wlen3, rlen3       : unsigned (2 downto 0);
    signal wdata3             : STD_LOGIC_VECTOR (39 downto 0);
    signal val_r              : STD_LOGIC_VECTOR (7 downto 0);

    -- M4
    signal go4, busy4, done4  : STD_LOGIC;
    signal nack4, lost4       : STD_LOGIC;
    signal lost4_d            : STD_LOGIC;
    signal rdata4             : STD_LOGIC_VECTOR (31 downto 0);
    signal scl4, sda4         : STD_LOGIC;
    signal pend4              : STD_LOGIC;
    signal wdata4             : STD_LOGIC_VECTOR (39 downto 0);

    signal ok1_r, ok2_r       : unsigned (15 downto 0);
    signal ok3_r, ok4_r       : unsigned (15 downto 0);
    signal lost_r, nack_r     : unsigned (15 downto 0);
    signal n1_r, n2_r, n3_r   : STD_LOGIC;
    signal n4_r               : STD_LOGIC;
    signal ev1, ev2, ev3, ev4 : STD_LOGIC;
    signal nev                : unsigned (2 downto 0);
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

    ---------------------------------------------------------------- M3 PS 橋
    -- frame_tick 後 QDLY 個 CLK 才出發; 和 SW2 無關
    dly3_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                dly3 <= 0;
            elsif CLK'event and CLK = '1' then
                if tick = '1' then
                    dly3 <= QDLY;
                elsif dly3 /= 0 then
                    dly3 <= dly3 - 1;
                end if;
            end if;
        end process;

    s3_0   <= '1' when dly3 = 1 and busy3 = '0' else '0';
    s3_1   <= done3 and not lost3 and not nack3 and not job3;
    retry3 <= done3 and lost3;
    go3    <= s3_0 or s3_1 or retry3;
    sel3   <= '1' when s3_1 = '1' or (retry3 = '1' and job3 = '1') else '0';

    job3_reg: process(CLK, RST)
        begin
            if RST = '0' then
                job3 <= '0';
            elsif CLK'event and CLK = '1' then
                if go3 = '1' then
                    job3 <= sel3;
                end if;
            end if;
        end process;

    -- 寫: 4 byte 都是資料 (PS 那邊沒有暫存器位址的概念); 讀: 只讀 1 byte
    wlen3  <= to_unsigned(0, 3) when sel3 = '1' else to_unsigned(4, 3);
    rlen3  <= to_unsigned(1, 3) when sel3 = '1' else to_unsigned(0, 3);
    wdata3 <= copy & x"00";

    m3: entity work.i2c_master
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => RST,
                   go      => go3,
                   addr    => PS_A,
                   wlen    => wlen3,
                   wdata   => wdata3,
                   rlen    => rlen3,
                   busy    => busy3,
                   done    => done3,
                   nack    => nack3,
                   lost    => lost3,
                   rdata   => rdata3,
                   scl_in  => scl_in,
                   sda_in  => sda_in,
                   scl_low => scl3,
                   sda_low => sda3 );

    val_reg: process(CLK, RST)
        begin
            if RST = '0' then
                val_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if done3 = '1' and lost3 = '0' and nack3 = '0' and job3 = '1' then
                    val_r <= rdata3(31 downto 24);
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- M4 APB 橋
    -- PS 寫了就記著; 開始送 (go4) 才清掉, 同一拍又寫進來的話留著, 送完再送一次
    pend4_reg: process(CLK, RST)
        begin
            if RST = '0' then
                pend4 <= '0';
            elsif CLK'event and CLK = '1' then
                if led_go = '1' then
                    pend4 <= '1';
                elsif go4 = '1' then
                    pend4 <= '0';
                end if;
            end if;
        end process;

    go4    <= (pend4 and not busy4) or (done4 and lost4);
    -- 第 1 個 byte = 0x44 的暫存器位址 0x00, 後面兩個 byte 依序寫進 0x00、0x01
    wdata4 <= x"00" & led_d0 & led_d1 & x"0000";

    m4: entity work.i2c_master
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => RST,
                   go      => go4,
                   addr    => LED_A,
                   wlen    => LEN3,
                   wdata   => wdata4,
                   rlen    => LEN0,
                   busy    => busy4,
                   done    => done4,
                   nack    => nack4,
                   lost    => lost4,
                   rdata   => rdata4,
                   scl_in  => scl_in,
                   sda_in  => sda_in,
                   scl_low => scl4,
                   sda_low => sda4 );

    -- 同一側的 master 在晶片裡先 wired-AND: 任一個拉低就拉低
    scl_low <= scl1 or scl2 or scl3 or scl4;
    sda_low <= sda1 or sda2 or sda3 or sda4;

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

    ok3_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                ok3_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if done3 = '1' and lost3 = '0' and nack3 = '0' and job3 = '1' then
                    ok3_r <= ok3_r + 1;
                end if;
            end if;
        end process;

    ok4_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                ok4_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if done4 = '1' and lost4 = '0' and nack4 = '0' then
                    ok4_r <= ok4_r + 1;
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

    lost3_dly: process(CLK, RST)
        begin
            if RST = '0' then
                lost3_d <= '0';
            elsif CLK'event and CLK = '1' then
                lost3_d <= lost3;
            end if;
        end process;

    lost4_dly: process(CLK, RST)
        begin
            if RST = '0' then
                lost4_d <= '0';
            elsif CLK'event and CLK = '1' then
                lost4_d <= lost4;
            end if;
        end process;

    ev1 <= lost1 and not lost1_d;
    ev2 <= lost2 and not lost2_d;
    ev3 <= lost3 and not lost3_d;
    ev4 <= lost4 and not lost4_d;
    -- 同一拍可能不只一個 master 輸 (例如 M1 和 PS 都贏不了別人), 全部加起來
    nev <= unsigned'("00" & ev1) + unsigned'("00" & ev2) + unsigned'("00" & ev3) + unsigned'("00" & ev4);

    lost_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                lost_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                lost_r <= lost_r + nev;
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

    n3_flag: process(CLK, RST)
        begin
            if RST = '0' then
                n3_r <= '0';
            elsif CLK'event and CLK = '1' then
                if done3 = '1' and lost3 = '0' then
                    n3_r <= nack3;
                end if;
            end if;
        end process;

    n4_flag: process(CLK, RST)
        begin
            if RST = '0' then
                n4_r <= '0';
            elsif CLK'event and CLK = '1' then
                if done4 = '1' and lost4 = '0' then
                    n4_r <= nack4;
                end if;
            end if;
        end process;

    m1_ok    <= ok1_r;
    m2_ok    <= ok2_r;
    lost_cnt <= lost_r;
    nack_cnt <= nack_r;
    m1_nack  <= n1_r;
    m2_nack  <= n2_r;
    m3_ok    <= ok3_r;
    m3_nack  <= n3_r;
    ps_val   <= val_r;
    m4_ok    <= ok4_r;
    m4_nack  <= n4_r;
    m4_busy  <= pend4 or busy4;
    lost_ev  <= ev1 or ev2 or ev3 or ev4;
end Behavioral;
