----------------------------------------------------------------------------------
-- Module Name: duel_core - Behavioral
-- Description: 一塊板的全部邏輯, 跑在 65 MHz 像素時脈 CLK 上 (1024x768 @ 60 Hz)
--   和 duel_top 分開, testbench 才能直接給像素時脈、自己模擬兩塊板之間的線, 不用模擬 MMCM
--   duel_link (板間 I2C) <-> duel_game (規則) <-> fm_phys (物理), 其餘是畫面
--   sw / btn 是非同步輸入, 先經 2 級 FF 同步
--     sw(0) 玩家, sw(1) 波形只抓有仲裁的, sw(2) 碰撞模式, sw(3) 單機練習, sw(4) LED 頁 (duel_top 用), sw(5) 波形凍結
--     btn = C U D L R (vga_pkg 的 BTN_* 順序)
--   GAME_TICKS / TICK_GAP / PRELOAD / OVER_T / LINK_T: 模擬截圖用, 每個 frame 多走幾步、一開始就有水果、
--     快點判定輸贏和斷線, 少跑幾個 frame; 上板都用預設值
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.vga_pkg.all;
use work.fm_pkg.all;
use work.duel_pkg.all;

entity duel_core is
    Generic ( GAME_TICKS : integer := 1;
              TICK_GAP   : integer := 30000;
              PRELOAD    : boolean := false;
              OVER_T     : integer := 120;
              LINK_T     : integer := 15;
              QUARTER    : integer := 163;
              FILT       : integer := 8;
              TOUT       : integer := 65000 );
    Port ( CLK      : in  STD_LOGIC;
           RST      : in  STD_LOGIC;
           sw       : in  STD_LOGIC_VECTOR (5 downto 0);
           btn      : in  STD_LOGIC_VECTOR (4 downto 0);
           scl_low  : out STD_LOGIC;                               -- 1 = 拉低腳位
           sda_low  : out STD_LOGIC;
           scl_in   : in  STD_LOGIC;
           sda_in   : in  STD_LOGIC;
           vga_r    : out STD_LOGIC_VECTOR (3 downto 0);
           vga_g    : out STD_LOGIC_VECTOR (3 downto 0);
           vga_b    : out STD_LOGIC_VECTOR (3 downto 0);
           vga_hs   : out STD_LOGIC;
           vga_vs   : out STD_LOGIC;
           de       : out STD_LOGIC;
           pend_bar : out STD_LOGIC_VECTOR (7 downto 0);           -- 排隊的垃圾, 一顆亮一個 LED
           stat     : out STD_LOGIC_VECTOR (4 downto 0));          -- 4 仲裁, 3 對方有 ACK, 2 收得到對方, 1 SDA, 0 SCL
end duel_core;

architecture Behavioral of duel_core is
    constant DLAT     : integer := 4;                              -- duel_draw 的管線延遲
    constant RES_1024 : STD_LOGIC_VECTOR (1 downto 0) := "10";

    -- 訊息框編號, 對應 duel_draw 的 MSG_1 / MSG_2
    constant M_NONE   : integer := 0;
    constant M_PRESS  : integer := 1;
    constant M_READY  : integer := 2;
    constant M_ALONE  : integer := 3;
    constant M_CUT    : integer := 4;
    constant M_LOSE   : integer := 5;
    constant M_WIN    : integer := 6;
    constant M_DRAW   : integer := 7;

    -- 兩位數顯示, 超過 99 就停在 99
    function bcd2(v : unsigned (7 downto 0)) return STD_LOGIC_VECTOR is
        variable n : integer range 0 to 255;
    begin
        n := to_integer(v);
        if n > 99 then
            n := 99;
        end if;
        return STD_LOGIC_VECTOR(to_unsigned(n / 10, 4)) & STD_LOGIC_VECTOR(to_unsigned(n mod 10, 4));
    end function;

    signal in_meta, in_sync : STD_LOGIC_VECTOR (10 downto 0);
    signal sw_s             : STD_LOGIC_VECTOR (5 downto 0);
    signal btn_s, btn_b     : STD_LOGIC_VECTOR (4 downto 0);

    signal x, y             : coord_type;
    signal xu, yu           : unsigned (10 downto 0);
    signal active           : STD_LOGIC;
    signal hs, vs           : STD_LOGIC;
    signal frame_tick       : STD_LOGIC;
    signal h_size, v_size   : coord_type;
    signal fcnt             : unsigned (4 downto 0);

    signal tk_left          : integer range 0 to GAME_TICKS;
    signal tk_gap           : integer range 0 to TICK_GAP;
    signal g_tick           : STD_LOGIC;
    signal g_tick_d         : STD_LOGIC_VECTOR (1 downto 0);
    signal step, run        : STD_LOGIC;

    -- 板間連線
    signal tx_total         : unsigned (7 downto 0);
    signal tx_state         : STD_LOGIC_VECTOR (2 downto 0);
    signal rx_total         : unsigned (7 downto 0);
    signal rx_state         : STD_LOGIC_VECTOR (2 downto 0);
    signal rx_new           : STD_LOGIC;
    signal my_flags         : STD_LOGIC_VECTOR (7 downto 0);
    signal my_count         : unsigned (7 downto 0);
    signal op_score         : unsigned (15 downto 0);
    signal op_flags         : STD_LOGIC_VECTOR (7 downto 0);
    signal op_count         : unsigned (7 downto 0);
    signal linked           : STD_LOGIC;
    signal hear, acked      : STD_LOGIC;
    signal tx_ok, rx_ok     : unsigned (15 downto 0);
    signal lost_cnt         : unsigned (15 downto 0);
    signal nack_cnt         : unsigned (15 downto 0);
    signal lost_ev          : STD_LOGIC;
    signal begin_ev         : STD_LOGIC;
    signal lost_hold        : unsigned (3 downto 0);
    signal lost_on          : STD_LOGIC;

    -- 遊戲 / 物理
    signal state            : STD_LOGIC_VECTOR (2 downto 0);
    signal playing          : STD_LOGIC;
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
    signal can_drop, warn   : STD_LOGIC;
    signal pend             : unsigned (7 downto 0);
    signal score            : unsigned (15 downto 0);
    signal best_lv          : unsigned (3 downto 0);
    signal sx, sy           : u10_arr (0 to NSLOT - 1);
    signal slv              : u4_arr (0 to NSLOT - 1);
    signal son              : STD_LOGIC_VECTOR (NSLOT - 1 downto 0);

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
    signal msg_n, msg       : integer range 0 to 7;
    signal pend_on          : STD_LOGIC;
    signal my_bcd, op_bcd   : STD_LOGIC_VECTOR (19 downto 0);
    signal pend_bcd         : STD_LOGIC_VECTOR (7 downto 0);
    signal cnt_bcd          : STD_LOGIC_VECTOR (7 downto 0);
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

    sw_s  <= in_sync(10 downto 5);
    btn_s <= in_sync(4 downto 0);
    -- 腳位順序 (BTN_*) 換成遊戲的 bit 順序 (B_*)
    btn_b <= btn_s(BTN_R) & btn_s(BTN_L) & btn_s(BTN_D) & btn_s(BTN_U) & btn_s(BTN_C);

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

    step <= g_tick_d(1) and run;

    ---------------------------------------------------------------- 板間 I2C
    link: entity work.duel_link
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT, LINK_T => LINK_T )
        port map ( CLK      => CLK,
                   RST      => RST,
                   tick     => frame_tick,
                   role     => sw_s(0),
                   collide  => sw_s(2),
                   scl_in   => scl_in,
                   sda_in   => sda_in,
                   scl_low  => scl_low,
                   sda_low  => sda_low,
                   tx_total => tx_total,
                   tx_state => tx_state,
                   my_score => score,
                   my_flags => my_flags,
                   my_count => my_count,
                   rx_total => rx_total,
                   rx_state => rx_state,
                   rx_new   => rx_new,
                   op_score => op_score,
                   op_flags => op_flags,
                   op_count => op_count,
                   linked   => linked,
                   hear     => hear,
                   acked    => acked,
                   tx_ok    => tx_ok,
                   rx_ok    => rx_ok,
                   lost_cnt => lost_cnt,
                   nack_cnt => nack_cnt,
                   lost_ev  => lost_ev,
                   begin_ev => begin_ev );

    my_flags <= warn & full & "00" & STD_LOGIC_VECTOR(best_lv);

    count_reg: process(CLK, RST)
        variable n : integer range 0 to NSLOT;
        begin
            if RST = '0' then
                my_count <= (others => '0');
            elsif CLK'event and CLK = '1' then
                n := 0;
                for k in 0 to NSLOT - 1 loop
                    if son(k) = '1' then
                        n := n + 1;
                    end if;
                end loop;
                my_count <= to_unsigned(n, 8);
            end if;
        end process;

    -- 仲裁只有一瞬間, 讓 LED 多亮幾個 frame 人眼才看得到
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

    ---------------------------------------------------------------- 遊戲
    game: entity work.duel_game
        generic map ( OVER_T => OVER_T, SIM_PLAY => PRELOAD )
        port map ( CLK      => CLK,
                   RST      => RST,
                   tick     => g_tick,
                   btn      => btn_b,
                   solo     => sw_s(3),
                   linked   => linked,
                   rx_total => rx_total,
                   rx_state => rx_state,
                   rx_new   => rx_new,
                   tx_total => tx_total,
                   tx_state => tx_state,
                   spawn    => spawn,
                   spawn_x  => spawn_x,
                   spawn_lv => spawn_lv,
                   clear    => clear,
                   merge    => merge,
                   merge_lv => merge_lv,
                   danger   => danger,
                   full     => full,
                   run      => run,
                   state    => state,
                   cursor_x => cursor_x,
                   cur_lv   => cur_lv,
                   next_lv  => next_lv,
                   can_drop => can_drop,
                   warn     => warn,
                   pend     => pend,
                   score    => score,
                   best_lv  => best_lv );

    phys: entity work.fm_phys
        generic map ( PRELOAD => PRELOAD )
        port map ( CLK      => CLK,
                   RST      => RST,
                   step     => step,
                   gravity  => to_unsigned(GRAV, 4),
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

    ---------------------------------------------------------------- 波形擷取
    -- 用 begin_ev 而不是 frame_tick 準備: 碰撞模式會先等對方送完第 1 筆,
    -- 從 frame_tick 開始抓只會抓到對方那一筆, 永遠看不到仲裁
    sniff: entity work.i2c_sniffer
        generic map ( SDIV => QUARTER / 4, FILT => FILT )
        port map ( CLK       => CLK,
                   RST       => RST,
                   scl_in    => scl_in,
                   sda_in    => sda_in,
                   tick      => begin_ev,
                   freeze    => sw_s(5),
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

    ---------------------------------------------------------------- 畫圖
    playing <= '1' when state = G_PLAY else '0';

    circ_gen: for k in 0 to NSLOT - 1 generate
        cx(k)  <= resize(sx(k), 11);
        cy(k)  <= resize(sy(k), 11);
        clv(k) <= slv(k);
        con(k) <= son(k);
    end generate;

    cx(NSLOT)      <= resize(cursor_x, 11);
    cy(NSLOT)      <= to_unsigned(DROP_Y, 11);
    clv(NSLOT)     <= cur_lv;
    con(NSLOT)     <= playing;
    cx(NSLOT + 1)  <= to_unsigned(NEXT_X, 11);
    cy(NSLOT + 1)  <= to_unsigned(NEXT_Y, 11);
    clv(NSLOT + 1) <= next_lv;
    con(NSLOT + 1) <= playing;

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

    msg_n <= M_NONE  when playing = '1' and run = '1' else
             M_CUT   when playing = '1' else
             M_DRAW  when state = G_LOSE and sw_s(3) = '0' and linked = '1' and rx_state = G_LOSE else
             M_LOSE  when state = G_LOSE else
             M_WIN   when state = G_WIN else
             M_ALONE when linked = '0' and sw_s(3) = '0' else
             M_READY when state = G_READY else
             M_PRESS;

    -- 訊息和兩位數都是整個 frame 不變的值, 先存一拍, 文字那條路徑才不用連狀態判斷和除法一起算
    msg_reg: process(CLK, RST)
        begin
            if RST = '0' then
                msg <= M_NONE;
            elsif CLK'event and CLK = '1' then
                msg <= msg_n;
            end if;
        end process;

    pend_flag: process(CLK, RST)
        begin
            if RST = '0' then
                pend_on <= '0';
            elsif CLK'event and CLK = '1' then
                if pend /= 0 then
                    pend_on <= '1';
                else
                    pend_on <= '0';
                end if;
            end if;
        end process;

    pend_bcd_reg: process(CLK, RST)
        begin
            if RST = '0' then
                pend_bcd <= (others => '0');
            elsif CLK'event and CLK = '1' then
                pend_bcd <= bcd2(pend);
            end if;
        end process;

    cnt_bcd_reg: process(CLK, RST)
        begin
            if RST = '0' then
                cnt_bcd <= (others => '0');
            elsif CLK'event and CLK = '1' then
                cnt_bcd <= bcd2(op_count);
            end if;
        end process;

    bcd_mine: entity work.fm_bcd
        port map ( CLK => CLK, RST => RST, start => frame_tick, bin => score, bcd => my_bcd );

    bcd_rival: entity work.fm_bcd
        port map ( CLK => CLK, RST => RST, start => frame_tick, bin => op_score, bcd => op_bcd );

    -- 畫面上的變數 (duel_draw 字串裡的小寫字母): a..e 自己的分數, f..j 對手的分數, k..n 對方回 ACK 的次數,
    --   o..r 收到對方幾次, s..v 仲裁輸幾次, w..z NACK 幾次
    dyn  <= my_bcd & op_bcd & STD_LOGIC_VECTOR(tx_ok) & STD_LOGIC_VECTOR(rx_ok) &
            STD_LOGIC_VECTOR(lost_cnt) & STD_LOGIC_VECTOR(nack_cnt);
    -- [ ] 排隊的垃圾, { } 對手的顆數, | 對手最高等級, ~ 自己最高等級, 最後兩個 (^ `) 沒用到
    dyn2 <= pend_bcd & cnt_bcd & op_flags(3 downto 0) & STD_LOGIC_VECTOR(best_lv) & x"00";

    draw: entity work.duel_draw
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
                   msg       => msg,
                   warn      => warn,
                   best_lv   => best_lv,
                   linked    => linked,
                   hear      => hear,
                   op_state  => rx_state,
                   op_warn   => op_flags(7),
                   pend_on   => pend_on,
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

    bar_gen: for k in 0 to 7 generate
        pend_bar(k) <= '1' when pend > k else '0';
    end generate;

    vga_r  <= rgb(11 downto 8);
    vga_g  <= rgb(7 downto 4);
    vga_b  <= rgb(3 downto 0);
    vga_hs <= sync_d(2);
    vga_vs <= sync_d(1);
    de     <= sync_d(0);
    stat   <= lost_on & acked & hear & sda_in & scl_in;
end Behavioral;
