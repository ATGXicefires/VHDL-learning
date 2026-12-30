----------------------------------------------------------------------------------
-- Module Name: fm_core - Behavioral
-- Description: 合成水果 + I2C 的核心, 全部跑在 65 MHz 像素時脈 CLK 上 (1024x768 @ 60 Hz)
--   和 fm_top 分開, testbench 才能直接給像素時脈、自己模擬 JA2 上的跳線, 不用模擬 MMCM
--
--   I2C 匯流排分兩側, 各自從 JA2 的腳位出去, 用 2 條杜邦線接起來才是一條完整的匯流排:
--     master 側 (M1 控制器、M2 記分橋、M3 PS 橋、M4 APB 橋): SCL = JA2-19, SDA = JA2-21
--     slave 側  (0x42 遊戲引擎、0x43 記分板、0x44 LED): SCL = JA2-23, SDA = JA2-24
--   APB: fm_top 的 apb_regs (PS 寫的 2 個暫存器) 從 led_go / led_d0 / led_d1 進來, 交給 M4 寫到 0x44;
--     m4_stat 回給 apb_regs 的 STAT 暫存器, PS 讀得到送成功沒有
--   每一側的裝置先在晶片裡 wired-AND (任一個拉低就拉低腳位), 讀回來的是腳位的實際電位
--   Zynq PS 的硬體 I2C (master I2C0 + slave I2C1 0x50) 在 fm_top 接到 JA2-26 / 28, 要再用杜邦線接到 19 / 21;
--     這裡完全看不到它, 只看得到匯流排上的電位 (所以 PS 不會經過內部迴路)
--   SW3 = 內部迴路: 沒接線也能玩 (把另一側的拉低直接併進來); 接線時打開也不衝突 (都是 wired-AND)
--   sw / btn 是非同步輸入, 先經 2 級 FF 同步
--     sw(0) 波形凍結, sw(1) 只抓有仲裁的, sw(2) M2 錯開, sw(3) 內部迴路, sw(4) / sw(5) LED 頁 (fm_top 用,
--     這裡只拿來把說明文字標綠)
--     btn = C U D L R (vga_pkg 的 BTN_* 順序); 經 M1 寫進遊戲 slave, 遊戲邏輯從不直接看按鈕
--   GAME_TICKS: 每個 frame 讓遊戲 + 物理走幾步 (間隔 TICK_GAP 個 CLK), 上板是 1;
--     模擬擷取畫面時調大, 少跑幾個 frame 就能看到水果掉下來、堆起來
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.vga_pkg.all;
use work.fm_pkg.all;

entity fm_core is
    Generic ( GAME_TICKS : integer := 1;
              TICK_GAP   : integer := 30000;
              PRELOAD    : boolean := false;
              QUARTER    : integer := 163;
              FILT       : integer := 8;
              TOUT       : integer := 65000;
              HALF       : integer := 540000 );
    Port ( CLK      : in  STD_LOGIC;
           RST      : in  STD_LOGIC;
           sw       : in  STD_LOGIC_VECTOR (5 downto 0);
           btn      : in  STD_LOGIC_VECTOR (4 downto 0);
           m_scl_o  : out STD_LOGIC;                                   -- 1 = 拉低 master 側腳位
           m_sda_o  : out STD_LOGIC;
           m_scl_i  : in  STD_LOGIC;
           m_sda_i  : in  STD_LOGIC;
           s_sda_o  : out STD_LOGIC;                                   -- slave 不推 SCL
           s_scl_i  : in  STD_LOGIC;
           s_sda_i  : in  STD_LOGIC;
           vga_r    : out STD_LOGIC_VECTOR (3 downto 0);
           vga_g    : out STD_LOGIC_VECTOR (3 downto 0);
           vga_b    : out STD_LOGIC_VECTOR (3 downto 0);
           vga_hs   : out STD_LOGIC;
           vga_vs   : out STD_LOGIC;
           de       : out STD_LOGIC;
           score_lo : out STD_LOGIC_VECTOR (7 downto 0);
           ps_val   : out STD_LOGIC_VECTOR (7 downto 0);                  -- M3 從 PS slave 0x50 讀到的值
           led_go   : in  STD_LOGIC;                                      -- PS 剛經 APB 寫了 REG0 / REG1
           led_d0   : in  STD_LOGIC_VECTOR (7 downto 0);
           led_d1   : in  STD_LOGIC_VECTOR (7 downto 0);
           m4_stat  : out STD_LOGIC_VECTOR (31 downto 0);                 -- 31..16 M4 成功次數, 1 上次 NACK, 0 忙
           led44    : out STD_LOGIC_VECTOR (7 downto 0);                  -- LED slave 0x44 要點亮的 LED
           stat     : out STD_LOGIC_VECTOR (4 downto 0));          -- 4 警戒, 3 結束, 2 仲裁, 1 M2 NACK, 0 M1 NACK
end fm_core;

architecture Behavioral of fm_core is
    constant DLAT     : integer := 4;                              -- fm_draw 的管線延遲
    constant RES_1024 : STD_LOGIC_VECTOR (1 downto 0) := "10";

    signal in_meta, in_sync : STD_LOGIC_VECTOR (10 downto 0);
    signal sw_s             : STD_LOGIC_VECTOR (5 downto 0);
    signal btn_s            : STD_LOGIC_VECTOR (4 downto 0);
    signal btn8             : STD_LOGIC_VECTOR (7 downto 0);
    signal loop_on          : STD_LOGIC;

    signal x, y             : coord_type;
    signal xu, yu           : unsigned (10 downto 0);
    signal active           : STD_LOGIC;
    signal hs, vs           : STD_LOGIC;
    signal frame_tick       : STD_LOGIC;
    signal h_size, v_size   : coord_type;
    signal fcnt             : unsigned (5 downto 0);

    signal tk_left          : integer range 0 to GAME_TICKS;
    signal tk_gap           : integer range 0 to TICK_GAP;
    signal g_tick           : STD_LOGIC;
    signal g_tick_d         : STD_LOGIC_VECTOR (1 downto 0);
    signal step             : STD_LOGIC;

    -- I2C 匯流排
    signal m_scl_low        : STD_LOGIC;
    signal m_sda_low        : STD_LOGIC;
    signal s_sda_low        : STD_LOGIC;
    signal g_sda_low        : STD_LOGIC;
    signal b_sda_low        : STD_LOGIC;
    signal m_scl_in         : STD_LOGIC;
    signal m_sda_in         : STD_LOGIC;
    signal s_scl_in         : STD_LOGIC;
    signal s_sda_in         : STD_LOGIC;

    signal m1_ok, m2_ok     : unsigned (15 downto 0);
    signal lost_cnt         : unsigned (15 downto 0);
    signal nack_cnt         : unsigned (15 downto 0);
    signal m1_nack, m2_nack : STD_LOGIC;
    signal m3_ok            : unsigned (15 downto 0);
    signal m3_nack          : STD_LOGIC;
    signal ps_v             : STD_LOGIC_VECTOR (7 downto 0);
    signal m4_ok            : unsigned (15 downto 0);
    signal m4_nack, m4_busy : STD_LOGIC;
    signal l_sda_low        : STD_LOGIC;
    signal l_val, l_mode    : STD_LOGIC_VECTOR (7 downto 0);
    signal remote_n         : unsigned (7 downto 0);
    signal lost_ev          : STD_LOGIC;
    signal lost_hold        : unsigned (4 downto 0);
    signal lost_on          : STD_LOGIC;
    signal bus_err          : STD_LOGIC;
    signal sb_best          : unsigned (3 downto 0);

    -- 遊戲 / 物理
    signal g_sel, b_sel     : STD_LOGIC;
    signal spawn            : STD_LOGIC;
    signal spawn_x          : unsigned (9 downto 0);
    signal spawn_lv         : unsigned (3 downto 0);
    signal clear            : STD_LOGIC;
    signal merge            : STD_LOGIC;
    signal merge_lv         : unsigned (3 downto 0);
    signal danger, full     : STD_LOGIC;
    signal busy             : STD_LOGIC;
    signal cursor_x         : unsigned (9 downto 0);
    signal cur_lv, next_lv  : unsigned (3 downto 0);
    signal can_drop         : STD_LOGIC;
    signal over, warn       : STD_LOGIC;
    signal score            : unsigned (15 downto 0);
    signal best_lv          : unsigned (3 downto 0);
    signal btn_seen         : STD_LOGIC_VECTOR (7 downto 0);
    signal sx, sy           : u10_arr (0 to NSLOT - 1);
    signal slv              : u4_arr (0 to NSLOT - 1);
    signal son              : STD_LOGIC_VECTOR (NSLOT - 1 downto 0);

    -- 記分板 (資料走 I2C 過來的那一份)
    signal sb_score         : unsigned (15 downto 0);
    signal sb_status        : STD_LOGIC_VECTOR (7 downto 0);
    signal sb_levels        : STD_LOGIC_VECTOR (7 downto 0);
    signal sb_upd           : STD_LOGIC;
    signal bcd              : STD_LOGIC_VECTOR (19 downto 0);

    -- 波形
    signal wave_addr        : unsigned (9 downto 0);
    signal wave_q           : STD_LOGIC_VECTOR (5 downto 0);
    signal wave_len         : unsigned (10 downto 0);
    signal cap_lost         : STD_LOGIC;
    signal lab_n            : unsigned (3 downto 0);
    signal lab_pos          : u10_arr (0 to NLAB - 1);
    signal lab_val          : b8_arr (0 to NLAB - 1);
    signal lab_addr         : STD_LOGIC_VECTOR (NLAB - 1 downto 0);
    signal lab_nack         : STD_LOGIC_VECTOR (NLAB - 1 downto 0);

    -- 畫圖
    signal cx, cy           : u11_arr (0 to NCIRC - 1);
    signal clv              : u4_arr (0 to NCIRC - 1);
    signal con              : STD_LOGIC_VECTOR (NCIRC - 1 downto 0);
    signal spans            : span_arr (0 to NCIRC - 1);
    signal gravity          : unsigned (3 downto 0);
    signal dyn              : STD_LOGIC_VECTOR (103 downto 0);
    signal dyn2             : STD_LOGIC_VECTOR (31 downto 0);
    signal rgb              : rgb_type;
    signal sync_in, sync_d  : STD_LOGIC_VECTOR (2 downto 0);
begin
    ---------------------------------------------------------------- 輸入同步
    sync1: process(CLK, RST)
        begin
            if RST = '0' then
                in_meta <= (others => '0');
            elsif CLK'event and CLK = '1' then
                in_meta <= sw & btn;
            end if;
        end process;

    sync2: process(CLK, RST)
        begin
            if RST = '0' then
                in_sync <= (others => '0');
            elsif CLK'event and CLK = '1' then
                in_sync <= in_meta;
            end if;
        end process;

    sw_s    <= in_sync(10 downto 5);
    btn_s   <= in_sync(4 downto 0);
    loop_on <= sw_s(3);
    -- I2C 上的按鈕 byte: bit 0 C, 1 U, 2 D, 3 L, 4 R (fm_pkg 的 B_*)
    btn8    <= "000" & btn_s(BTN_R) & btn_s(BTN_L) & btn_s(BTN_D) & btn_s(BTN_U) & btn_s(BTN_C);

    ---------------------------------------------------------------- 掃描
    timing: entity work.vga_timing
        port map ( CLK        => CLK,
                   RST        => RST,
                   res_sel    => RES_1024,
                   x          => x,
                   y          => y,
                   active     => active,
                   hs         => hs,
                   vs         => vs,
                   frame_tick => frame_tick,
                   h_size     => h_size,
                   v_size     => v_size );

    xu <= unsigned(x);
    yu <= unsigned(y);

    f_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                fcnt <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if frame_tick = '1' then
                    fcnt <= fcnt + 1;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 遊戲節拍
    -- frame_tick 是第 1 步, 之後每隔 TICK_GAP 個 CLK 再一步, 共 GAME_TICKS 步
    tk_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                tk_left <= 0;
            elsif CLK'event and CLK = '1' then
                if frame_tick = '1' then
                    tk_left <= GAME_TICKS - 1;
                elsif tk_gap = 1 and tk_left /= 0 then
                    tk_left <= tk_left - 1;
                end if;
            end if;
        end process;

    gap_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                tk_gap <= 0;
            elsif CLK'event and CLK = '1' then
                if frame_tick = '1' or (tk_gap = 1 and tk_left > 1) then
                    tk_gap <= TICK_GAP;
                elsif tk_gap /= 0 then
                    tk_gap <= tk_gap - 1;
                end if;
            end if;
        end process;

    g_tick <= '1' when frame_tick = '1' or (tk_gap = 1 and tk_left /= 0) else '0';

    -- 物理晚 2 拍才走: 遊戲在 g_tick 決定放下, 下一拍送出 spawn, 物理這一步就放得進去
    gt_dly: process(CLK, RST)
        begin
            if RST = '0' then
                g_tick_d <= "00";
            elsif CLK'event and CLK = '1' then
                g_tick_d <= g_tick_d(0) & g_tick;
            end if;
        end process;

    step <= g_tick_d(1) and not over;

    ---------------------------------------------------------------- I2C 匯流排
    masters: entity work.fm_masters
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT, HALF => HALF )
        port map ( CLK      => CLK,
                   RST      => RST,
                   tick     => frame_tick,
                   stagger  => sw_s(2),
                   btn      => btn8,
                   scl_in   => m_scl_in,
                   sda_in   => m_sda_in,
                   scl_low  => m_scl_low,
                   sda_low  => m_sda_low,
                   m1_ok    => m1_ok,
                   m2_ok    => m2_ok,
                   lost_cnt => lost_cnt,
                   nack_cnt => nack_cnt,
                   m3_ok    => m3_ok,
                   m1_nack  => m1_nack,
                   m2_nack  => m2_nack,
                   m3_nack  => m3_nack,
                   ps_val   => ps_v,
                   led_go   => led_go,
                   led_d0   => led_d0,
                   led_d1   => led_d1,
                   m4_ok    => m4_ok,
                   m4_nack  => m4_nack,
                   m4_busy  => m4_busy,
                   lost_ev  => lost_ev );

    s_sda_low <= g_sda_low or b_sda_low or l_sda_low;

    m_scl_in <= m_scl_i;
    m_sda_in <= m_sda_i and not (loop_on and s_sda_low);
    s_scl_in <= s_scl_i and not (loop_on and m_scl_low);
    s_sda_in <= s_sda_i and not (loop_on and m_sda_low);

    m_scl_o <= m_scl_low;
    m_sda_o <= m_sda_low;
    s_sda_o <= s_sda_low;

    game: entity work.fm_game
        generic map ( FILT => FILT, TOUT => TOUT )
        port map ( CLK      => CLK,
                   RST      => RST,
                   tick     => g_tick,
                   scl_in   => s_scl_in,
                   sda_in   => s_sda_in,
                   sda_low  => g_sda_low,
                   sel      => g_sel,
                   spawn    => spawn,
                   spawn_x  => spawn_x,
                   spawn_lv => spawn_lv,
                   clear    => clear,
                   merge    => merge,
                   merge_lv => merge_lv,
                   danger   => danger,
                   full     => full,
                   cursor_x => cursor_x,
                   cur_lv   => cur_lv,
                   next_lv  => next_lv,
                   can_drop => can_drop,
                   over     => over,
                   warn     => warn,
                   score    => score,
                   best_lv  => best_lv,
                   btn      => btn_seen,
                   remote_n => remote_n );

    -- 重力 = M3 從 PS slave 0x50 讀回的值的低 4 bit: 讓「自己的 master 讀到的外部值」真的被遊戲用上, 不只顯示在 LED
    --   0 代表預設 GRAV: 沒人打 # 時 PS 回 00, 遊戲和原本一樣; M3 讀失敗時 ps_v 留著上次的值, 重力也不變
    gravity <= to_unsigned(GRAV, 4) when ps_v(3 downto 0) = "0000" else unsigned(ps_v(3 downto 0));

    phys: entity work.fm_phys
        generic map ( PRELOAD => PRELOAD )
        port map ( CLK      => CLK,
                   RST      => RST,
                   step     => step,
                   gravity  => gravity,
                   snap     => frame_tick,
                   clear    => clear,
                   spawn    => spawn,
                   spawn_x  => spawn_x,
                   spawn_lv => spawn_lv,
                   busy     => busy,
                   merge    => merge,
                   merge_lv => merge_lv,
                   danger   => danger,
                   full     => full,
                   sx       => sx,
                   sy       => sy,
                   slv      => slv,
                   son      => son );

    board: entity work.fm_scoreboard
        generic map ( FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => RST,
                   scl_in  => s_scl_in,
                   sda_in  => s_sda_in,
                   sda_low => b_sda_low,
                   sel     => b_sel,
                   score   => sb_score,
                   status  => sb_status,
                   levels  => sb_levels,
                   upd     => sb_upd );

    -- 閃爍約 1 Hz (frame 計數第 5 位: 32 個 frame 亮、32 個暗)
    leds: entity work.fm_led_slave
        generic map ( FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => RST,
                   scl_in  => s_scl_in,
                   sda_in  => s_sda_in,
                   sda_low => l_sda_low,
                   blink   => fcnt(5),
                   value   => l_val,
                   mode    => l_mode,
                   led     => led44 );

    sniff: entity work.i2c_sniffer
        generic map ( SDIV => QUARTER / 4, FILT => FILT )
        port map ( CLK       => CLK,
                   RST       => RST,
                   scl_in    => m_scl_in,
                   sda_in    => m_sda_in,
                   tick      => frame_tick,
                   freeze    => sw_s(0),
                   only_lost => sw_s(1),
                   lost_ev   => lost_ev,
                   rd_addr   => wave_addr,
                   rd_q      => wave_q,
                   length    => wave_len,
                   cap_lost  => cap_lost,
                   lab_n     => lab_n,
                   lab_pos   => lab_pos,
                   lab_val   => lab_val,
                   lab_addr  => lab_addr,
                   lab_nack  => lab_nack );

    bcd_conv: entity work.fm_bcd
        port map ( CLK   => CLK,
                   RST   => RST,
                   start => frame_tick,
                   bin   => sb_score,
                   bcd   => bcd );

    -- 仲裁發生後讓 LED 亮一下 (16 個 frame), 人眼才看得到
    lost_led: process(CLK, RST)
        begin
            if RST = '0' then
                lost_hold <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if lost_ev = '1' then
                    lost_hold <= (others => '1');
                elsif frame_tick = '1' and lost_hold /= 0 then
                    lost_hold <= lost_hold - 1;
                end if;
            end if;
        end process;

    lost_on <= '0' when lost_hold = 0 else '1';
    bus_err <= m1_nack or m2_nack;
    sb_best <= unsigned(sb_status(3 downto 0));

    ---------------------------------------------------------------- 畫圖
    -- 0..23 = 箱子裡的, 24 = 游標上等著放的, 25 = NEXT (等級取自記分板, 也是走 I2C 來的)
    circ_gen: for k in 0 to NSLOT - 1 generate
        cx(k)  <= resize(sx(k), 11);
        cy(k)  <= resize(sy(k), 11);
        clv(k) <= slv(k);
        con(k) <= son(k);
    end generate;

    cx(NSLOT)      <= resize(cursor_x, 11);
    cy(NSLOT)      <= to_unsigned(DROP_Y, 11);
    clv(NSLOT)     <= cur_lv;
    con(NSLOT)     <= not over;
    cx(NSLOT + 1)  <= to_unsigned(NEXT_X, 11);
    cy(NSLOT + 1)  <= to_unsigned(NEXT_Y, 11);
    clv(NSLOT + 1) <= unsigned(sb_levels(3 downto 0));
    con(NSLOT + 1) <= '1';

    spans_gen: entity work.fm_spans
        port map ( CLK   => CLK,
                   RST   => RST,
                   x     => xu,
                   y     => yu,
                   cx    => cx,
                   cy    => cy,
                   clv   => clv,
                   con   => con,
                   spans => spans );

    -- 畫面上的變數 (fm_draw 字串裡的小寫字母): a..e 分數, f..i M1 次數, j..m M2 次數,
    --   n..q 仲裁輸幾次, r..u NACK 幾次, v 最高等級, w 重力, x y = LED slave 0x44 收到的值, z = 它的模式
    dyn <= bcd & STD_LOGIC_VECTOR(m1_ok) & STD_LOGIC_VECTOR(m2_ok) &
           STD_LOGIC_VECTOR(lost_cnt) & STD_LOGIC_VECTOR(nack_cnt) & sb_status(3 downto 0) &
           STD_LOGIC_VECTOR(gravity) & l_val & l_mode(3 downto 0);
    -- 第二組變數 (fm_draw 字串裡的符號 [ ] { } | ~ ^ `): [ ] = PS slave 回的值, { } | ~ = M3 成功次數,
    --   ^ ` = 遊戲 slave 收到幾個遠端指令
    dyn2 <= ps_v & STD_LOGIC_VECTOR(m3_ok) & STD_LOGIC_VECTOR(remote_n);

    draw: entity work.fm_draw
        port map ( CLK       => CLK,
                   RST       => RST,
                   x         => xu,
                   y         => yu,
                   spans     => spans,
                   wave_addr => wave_addr,
                   wave_q    => wave_q,
                   wave_len  => wave_len,
                   cap_lost  => cap_lost,
                   lab_n     => lab_n,
                   lab_pos   => lab_pos,
                   lab_val   => lab_val,
                   lab_addr  => lab_addr,
                   lab_nack  => lab_nack,
                   cursor_x  => cursor_x,
                   can_drop  => can_drop,
                   over      => over,
                   warn      => warn,
                   best_lv   => sb_best,
                   bus_err   => bus_err,
                   ps_err    => m3_nack,
                   apb_err   => m4_nack,
                   sw        => sw_s,
                   blink     => fcnt(4),
                   dyn       => dyn,
                   dyn2      => dyn2,
                   rgb       => rgb );

    sync_in <= hs & vs & active;

    sync_dly: entity work.delay_line
        generic map ( WIDTH => 3, DEPTH => DLAT )
        port map ( CLK  => CLK,
                   din  => sync_in,
                   dout => sync_d );

    vga_r    <= rgb(11 downto 8);
    vga_g    <= rgb(7 downto 4);
    vga_b    <= rgb(3 downto 0);
    vga_hs   <= sync_d(2);
    vga_vs   <= sync_d(1);
    de       <= sync_d(0);
    score_lo <= STD_LOGIC_VECTOR(sb_score(7 downto 0));
    ps_val   <= ps_v;
    m4_stat  <= STD_LOGIC_VECTOR(m4_ok) & x"000" & "00" & m4_nack & m4_busy;
    stat     <= warn & over & lost_on & m2_nack & m1_nack;
end Behavioral;
