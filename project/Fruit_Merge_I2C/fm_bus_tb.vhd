----------------------------------------------------------------------------------
-- Module Name: fm_bus_tb - Behavioral
-- Description: 整條 LAB 8 匯流排的自我檢查 testbench: 上板時 Zynq PS 的兩個硬體 I2C 控制器
--   在這裡用替身代替, 確認 FPGA 這邊照 PS 程式 (ps_app/main.c) 的用法運作
--     fm_masters (M1 控制器、M2 記分橋、M3 PS 橋、M4 APB 橋) + fm_game (0x42) + fm_scoreboard (0x43)
--     + fm_led_slave (0x44) + apb_regs (PS 經 AXI APB Bridge 寫的暫存器; 這裡由 stim 直接送 APB 傳輸)
--     PS I2C1 (slave 0x50)  -> ps_slave_model (會 clock stretching)
--     PS I2C0 (master)      -> 一個 i2c_master, 由這裡的 stim 下指令
--   全部掛在同一條匯流排 (wired-AND, 沒人拉低就是 1)
--   1. M3 每個 frame 寫 4 byte 給 0x50 (內容 = M2 從 0x42 讀到的), 再讀回 0x50 的值 -> ps_val
--   2. 改 0x50 的回覆值, ps_val 跟著變 (驗證 FPGA master 讀得到「外面」決定的值)
--   3. PS master 在 frame_tick 同一拍寫 0x42 [0x01][C]: 和 M1 撞, 第 2 個 byte 0x01 / 0x00 在最後一個 bit 分勝負,
--      PS 輸了重試; 遠端指令只放下 1 顆, remote_n = 1
--   4. 遠端指令 L: 游標往左 RHOLD * MOVE 像素
--   5. PS master 讀 0x42 的 0x1F = A5
--   6. 0x50 不回應: m3_nack = 1, 但 M1 / M2 不受影響
--   7. APB 讀 0x0C = 41504231 (ID)
--   8. APB 寫 REG0 = A5、REG1 = 01 (連續兩筆, 第 2 筆時 M4 還在送第 1 筆): 等 STAT 不忙,
--      0x44 的兩個暫存器 = A5 / 01, APB 讀回 REG0 = A5, 沒有 NACK; 模式 01 = 閃爍, blink 0 時 LED 全暗
--   9. PS master 讀 0x44 的暫存器 0 = A5 (資料真的在 slave 裡, 不是只在 APB 這邊)
--  10. 在 frame_tick 同一拍寫 REG0 = 3C: M4 和 M1 / M2 一起出發, 0x44 比 0x42 大所以 M4 輸, 重試後照樣送到
--   全部通過印 "fm_bus_tb PASS"
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

entity fm_bus_tb is
end fm_bus_tb;

architecture Behavioral of fm_bus_tb is
    constant CLK_PERIOD : time := 10 ns;
    constant QUARTER    : integer := 10;
    constant FILT       : integer := 2;
    constant TOUT       : integer := 2000;
    constant HALF       : integer := 8000;
    constant FRAME      : integer := 20000;
    constant RHOLD      : integer := 6;
    constant MOVE       : integer := 4;

    signal CLK  : STD_LOGIC := '0';
    signal RST  : STD_LOGIC := '0';
    signal done : boolean := false;
    signal tick : STD_LOGIC := '0';

    signal scl, sda                   : STD_LOGIC;
    signal m_scl_l, m_sda_l           : STD_LOGIC;
    signal g_sda_l, b_sda_l           : STD_LOGIC;
    signal p_scl_l, p_sda_l           : STD_LOGIC;
    signal x_scl_l, x_sda_l           : STD_LOGIC;
    signal l_sda_l                    : STD_LOGIC;

    -- APB (PS 那邊的 AXI APB Bridge 送來的)
    signal psel, penable, pwrite      : STD_LOGIC := '0';
    signal paddr, pwdata              : STD_LOGIC_VECTOR (31 downto 0) := (others => '0');
    signal prdata                     : STD_LOGIC_VECTOR (31 downto 0);
    signal pready, pslverr            : STD_LOGIC;
    signal m4_stat                    : STD_LOGIC_VECTOR (31 downto 0);
    signal led_go                     : STD_LOGIC;
    signal led_d0, led_d1             : STD_LOGIC_VECTOR (7 downto 0);
    signal m4_ok                      : unsigned (15 downto 0);
    signal m4_nack, m4_busy           : STD_LOGIC;
    signal blink                      : STD_LOGIC := '1';
    signal l_val, l_mode, l_led       : STD_LOGIC_VECTOR (7 downto 0);

    -- fm_masters
    signal m1_ok, m2_ok, m3_ok        : unsigned (15 downto 0);
    signal lost_cnt, nack_cnt         : unsigned (15 downto 0);
    signal m1_nack, m2_nack, m3_nack  : STD_LOGIC;
    signal lost_ev                    : STD_LOGIC;
    signal ps_val                     : STD_LOGIC_VECTOR (7 downto 0);

    -- fm_game
    signal g_sel, spawn, clear        : STD_LOGIC;
    signal spawn_x, cursor_x          : unsigned (9 downto 0);
    signal spawn_lv, cur_lv, next_lv  : unsigned (3 downto 0);
    signal best_lv                    : unsigned (3 downto 0);
    signal can_drop, over, warn       : STD_LOGIC;
    signal score                      : unsigned (15 downto 0);
    signal btn_seen                   : STD_LOGIC_VECTOR (7 downto 0);
    signal remote_n                   : unsigned (7 downto 0);
    signal spawns                     : natural := 0;

    -- fm_scoreboard
    signal b_sel, sb_upd              : STD_LOGIC;
    signal sb_score                   : unsigned (15 downto 0);
    signal sb_status, sb_levels       : STD_LOGIC_VECTOR (7 downto 0);

    -- PS 的替身
    signal ps_present                 : boolean := true;
    signal ps_reply                   : STD_LOGIC_VECTOR (7 downto 0) := x"7E";
    signal ps_wr_cnt, ps_wr_len       : natural;
    signal ps_rd_cnt                  : natural;
    signal ps_last_wr                 : STD_LOGIC_VECTOR (31 downto 0);
    signal x_go                       : STD_LOGIC := '0';
    signal x_addr                     : STD_LOGIC_VECTOR (6 downto 0) := "1000010";
    signal x_wlen, x_rlen             : unsigned (2 downto 0) := (others => '0');
    signal x_wdata                    : STD_LOGIC_VECTOR (39 downto 0) := (others => '0');
    signal x_busy, x_done             : STD_LOGIC;
    signal x_nack, x_lost             : STD_LOGIC;
    signal x_rdata                    : STD_LOGIC_VECTOR (31 downto 0);
begin
    ---------------------------------------------------------------- 匯流排
    scl <= '0' when m_scl_l = '1' or p_scl_l = '1' or x_scl_l = '1' else '1';
    sda <= '0' when m_sda_l = '1' or g_sda_l = '1' or b_sda_l = '1' or p_sda_l = '1' or x_sda_l = '1' or
                    l_sda_l = '1' else '1';

    masters: entity work.fm_masters
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT, HALF => HALF )
        port map ( CLK => CLK, RST => RST, tick => tick, stagger => '0', btn => x"00",
                   scl_in => scl, sda_in => sda, scl_low => m_scl_l, sda_low => m_sda_l,
                   m1_ok => m1_ok, m2_ok => m2_ok, lost_cnt => lost_cnt, nack_cnt => nack_cnt,
                   m3_ok => m3_ok, m1_nack => m1_nack, m2_nack => m2_nack, m3_nack => m3_nack,
                   ps_val => ps_val, led_go => led_go, led_d0 => led_d0, led_d1 => led_d1,
                   m4_ok => m4_ok, m4_nack => m4_nack, m4_busy => m4_busy, lost_ev => lost_ev );

    m4_stat <= STD_LOGIC_VECTOR(m4_ok) & x"000" & "00" & m4_nack & m4_busy;

    regs: entity work.apb_regs
        port map ( PCLK => CLK, PRESETn => RST, PSEL => psel, PENABLE => penable, PWRITE => pwrite,
                   PADDR => paddr, PWDATA => pwdata, PRDATA => prdata, PREADY => pready,
                   PSLVERR => pslverr, status => m4_stat, reg0 => led_d0, reg1 => led_d1, wr => led_go );

    leds: entity work.fm_led_slave
        generic map ( FILT => FILT, TOUT => TOUT )
        port map ( CLK => CLK, RST => RST, scl_in => scl, sda_in => sda, sda_low => l_sda_l,
                   blink => blink, value => l_val, mode => l_mode, led => l_led );

    game: entity work.fm_game
        generic map ( FILT => FILT, TOUT => TOUT, RHOLD => RHOLD, MOVE => MOVE )
        port map ( CLK => CLK, RST => RST, tick => tick, scl_in => scl, sda_in => sda,
                   sda_low => g_sda_l, sel => g_sel, spawn => spawn, spawn_x => spawn_x,
                   spawn_lv => spawn_lv, clear => clear, merge => '0', merge_lv => "0000",
                   danger => '0', full => '0', cursor_x => cursor_x, cur_lv => cur_lv,
                   next_lv => next_lv, can_drop => can_drop, over => over, warn => warn,
                   score => score, best_lv => best_lv, btn => btn_seen, remote_n => remote_n );

    board: entity work.fm_scoreboard
        generic map ( FILT => FILT, TOUT => TOUT )
        port map ( CLK => CLK, RST => RST, scl_in => scl, sda_in => sda, sda_low => b_sda_l,
                   sel => b_sel, score => sb_score, status => sb_status, levels => sb_levels,
                   upd => sb_upd );

    ps_slave: entity work.ps_slave_model
        generic map ( ADDR => PS_ADDR, STRETCH => 3 us )
        port map ( scl_in => scl, sda_in => sda, scl_low => p_scl_l, sda_low => p_sda_l,
                   present => ps_present, reply => ps_reply, wr_cnt => ps_wr_cnt,
                   wr_len => ps_wr_len, last_wr => ps_last_wr, rd_cnt => ps_rd_cnt );

    ps_master: entity work.i2c_master
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT )
        port map ( CLK => CLK, RST => RST, go => x_go, addr => x_addr, wlen => x_wlen,
                   wdata => x_wdata, rlen => x_rlen, busy => x_busy, done => x_done,
                   nack => x_nack, lost => x_lost, rdata => x_rdata,
                   scl_in => scl, sda_in => sda, scl_low => x_scl_l, sda_low => x_sda_l );

    clk_process: process
        begin
            while not done loop
                CLK <= '0';
                wait for CLK_PERIOD / 2;
                CLK <= '1';
                wait for CLK_PERIOD / 2;
            end loop;
            wait;
        end process;

    -- 每 FRAME 個 CLK 一個 frame_tick (遊戲和 M1 / M2 / M3 都用它)
    tick_gen: process
        begin
            wait until RST = '1';
            while not done loop
                for k in 1 to FRAME - 1 loop
                    wait until CLK'event and CLK = '1';
                end loop;
                tick <= '1';
                wait until CLK'event and CLK = '1';
                tick <= '0';
            end loop;
            wait;
        end process;

    spawn_ctr: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if spawn = '1' then
                    spawns <= spawns + 1;
                end if;
            end if;
        end process;

    stim_process: process
        variable errors : integer := 0;
        variable n0     : natural;
        variable c0     : integer;
        variable lost_n : natural;
        variable rd     : STD_LOGIC_VECTOR (31 downto 0);
        variable ok0    : unsigned (15 downto 0);
        variable lost0  : unsigned (15 downto 0);
        variable tries  : natural;

        procedure check(ok : boolean; msg : string) is
            begin
                if not ok then
                    report "FAIL: " & msg severity error;
                    errors := errors + 1;
                end if;
            end procedure;

        procedure wait_ticks(n : integer) is
            begin
                for k in 1 to n loop
                    wait until CLK'event and CLK = '1' and tick = '1';
                end loop;
            end procedure;

        -- APB 一筆傳輸: SETUP 一拍 (PSEL = 1), ACCESS 一拍 (PENABLE = 1), PREADY = 1 的那個邊緣完成
        --   位址照 PS 看到的寫 (0x43C0_0000 + 偏移), 和上板的 ps_app 一樣
        procedure apb(wr : boolean; ofs : integer; d : STD_LOGIC_VECTOR (31 downto 0);
                      q : out STD_LOGIC_VECTOR (31 downto 0)) is
            begin
                wait until CLK'event and CLK = '1';
                paddr  <= STD_LOGIC_VECTOR(to_unsigned(16#43C00000# + ofs, 32));
                pwdata <= d;
                if wr then
                    pwrite <= '1';
                else
                    pwrite <= '0';
                end if;
                psel    <= '1';
                penable <= '0';
                wait until CLK'event and CLK = '1';
                penable <= '1';
                loop
                    wait until CLK'event and CLK = '1';
                    exit when pready = '1';
                end loop;
                q       := prdata;
                psel    <= '0';
                penable <= '0';
                pwrite  <= '0';
            end procedure;

        -- 等 M4 送完 (STAT bit 0 = 0); PS 程式也是這樣輪詢
        procedure apb_wait_idle is
            variable s : STD_LOGIC_VECTOR (31 downto 0);
            begin
                for k in 1 to 2000 loop
                    apb(false, 8, x"00000000", s);
                    exit when s(0) = '0';
                    wait for CLK_PERIOD * 20;
                end loop;
            end procedure;

        -- PS master 的一筆交易; 仲裁輸了就重試 (ps_app 也是這樣), 回傳輸了幾次
        procedure ps_xfer(wl : integer; wd : STD_LOGIC_VECTOR (39 downto 0); rl : integer;
                          at_tick : boolean; losses : out natural) is
            variable n : natural := 0;
            begin
                x_wlen  <= to_unsigned(wl, 3);
                x_wdata <= wd;
                x_rlen  <= to_unsigned(rl, 3);
                if at_tick then
                    wait until CLK'event and CLK = '1' and tick = '1';
                else
                    wait until CLK'event and CLK = '1';
                end if;
                loop
                    x_go <= '1';
                    wait until CLK'event and CLK = '1';
                    x_go <= '0';
                    wait until CLK'event and CLK = '1' and x_done = '1';
                    exit when x_lost = '0';
                    n := n + 1;
                end loop;
                losses := n;
            end procedure;
        begin
            wait for CLK_PERIOD * 5;
            RST <= '1';

            -- 1. M3 -> 0x50
            wait_ticks(4);
            check(ps_wr_cnt >= 2, "1: M3 must write 0x50 every frame");
            check(ps_wr_len = 4, "1: M3 writes exactly 4 bytes");
            check(ps_last_wr(31 downto 16) = STD_LOGIC_VECTOR(score), "1: score bytes");
            check(ps_last_wr(7 downto 0) = STD_LOGIC_VECTOR(cur_lv) & STD_LOGIC_VECTOR(next_lv), "1: level byte");
            check(ps_rd_cnt >= 2, "1: M3 must read 0x50 every frame");
            check(ps_val = x"7E" and m3_nack = '0' and m3_ok >= 2, "1: ps_val = 7E");
            check(m1_nack = '0' and m2_nack = '0' and m1_ok >= 3 and m2_ok >= 2, "1: M1 / M2 still fine");
            check(lost_cnt >= 3, "1: M1 / M2 collide every frame");

            -- 2. 外面改了值, FPGA 讀到新的
            ps_reply <= x"C3";
            wait_ticks(2);
            check(ps_val = x"C3", "2: ps_val follows the PS reply");

            -- 3. 遠端 C, 和 M1 同一拍開始
            n0 := spawns;
            ps_xfer(3, x"0101000000", 0, true, lost_n);
            check(x_nack = '0', "3: remote write ACKed");
            check(lost_n >= 1, "3: PS master must lose to M1 when starting together");
            check(remote_n = 1, "3: game counted one remote command");
            wait_ticks(RHOLD + 2);
            check(spawns = n0 + 1, "3: remote C dropped exactly one fruit");

            -- 4. 遠端 L
            wait_ticks(1);
            c0 := to_integer(cursor_x);
            ps_xfer(3, x"0108000000", 0, false, lost_n);
            wait_ticks(RHOLD + 2);
            check(to_integer(cursor_x) = c0 - RHOLD * MOVE, "4: remote L moved RHOLD * MOVE pixels");

            -- 5. 讀 ID
            ps_xfer(1, x"1F00000000", 1, false, lost_n);
            check(x_nack = '0' and x_rdata(31 downto 24) = x"A5", "5: PS reads ID A5 from 0x42");

            -- 6. PS 不在
            ps_present <= false;
            wait_ticks(3);
            check(m3_nack = '1', "6: m3_nack when 0x50 is absent");
            check(m1_nack = '0' and m2_nack = '0', "6: M1 / M2 unaffected");

            -- 7. APB ID
            apb(false, 16#0C#, x"00000000", rd);
            check(rd = x"41504231", "7: APB ID 41504231");
            check(pslverr = '0', "7: no PSLVERR");

            -- 8. APB 寫兩個暫存器 -> M4 -> 0x44
            ok0 := m4_ok;
            apb(true, 0, x"000000A5", rd);
            apb(true, 4, x"00000001", rd);
            apb(false, 8, x"00000000", rd);
            check(rd(0) = '1', "8: STAT busy right after the write");
            apb_wait_idle;
            apb(false, 8, x"00000000", rd);
            check(rd(0) = '0' and rd(1) = '0', "8: STAT idle, no NACK");
            check(unsigned(rd(31 downto 16)) > ok0, "8: STAT counts M4 successes");
            check(l_val = x"A5" and l_mode = x"01", "8: 0x44 registers = A5 / 01");
            apb(false, 0, x"00000000", rd);
            check(rd = x"000000A5", "8: APB reads REG0 back");
            check(l_led = x"A5", "8: blink phase on -> LEDs = A5");
            blink <= '0';
            wait until CLK'event and CLK = '1';
            check(l_led = x"00", "8: blink phase off -> LEDs dark");
            blink <= '1';

            -- 9. PS master 讀 0x44
            x_addr <= "1000100";
            ps_xfer(1, x"0000000000", 1, false, lost_n);
            check(x_nack = '0' and x_rdata(31 downto 24) = x"A5", "9: PS reads A5 from 0x44 register 0");
            ps_xfer(1, x"1F00000000", 1, false, lost_n);
            check(x_nack = '0' and x_rdata(31 downto 24) = x"4C", "9: PS reads ID 4C from 0x44");
            x_addr <= "1000010";

            -- 10. M4 和 M1 / M2 同一拍出發
            lost0 := lost_cnt;
            wait until CLK'event and CLK = '1' and tick = '1';
            paddr   <= x"43C00000";
            pwdata  <= x"0000003C";
            pwrite  <= '1';
            psel    <= '1';
            wait until CLK'event and CLK = '1';
            penable <= '1';
            wait until CLK'event and CLK = '1';
            psel    <= '0';
            penable <= '0';
            pwrite  <= '0';
            apb_wait_idle;
            check(l_val = x"3C", "10: 0x44 got 3C after losing arbitration");
            check(lost_cnt >= lost0 + 2, "10: M4 lost arbitration too");
            check(m4_nack = '0', "10: no NACK");

            wait for CLK_PERIOD * 100;
            if errors = 0 then
                report "fm_bus_tb PASS" severity note;
            else
                report "fm_bus_tb FAILED: " & integer'image(errors) & " errors" severity error;
            end if;
            done <= true;
            wait;
        end process;
end Behavioral;
