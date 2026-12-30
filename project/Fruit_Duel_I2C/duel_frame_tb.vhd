----------------------------------------------------------------------------------
-- Module Name: duel_frame_tb - Behavioral
-- Description: 跑一個 duel_core 和一個假對手 (只有 duel_link), 擷取一整張畫面存成 frame.ppm
--   SW: 開關的值; TICKS: 每個 frame 遊戲走幾步; SKIP: 擷取前先跑幾個 frame; PRELOAD: 一開始就在對戰, 箱子裡有 16 顆
--   PEER: 有沒有對手; PEER_ST: 對手的狀態; PEER_END: 跑到一半後對手換成這個狀態 (0 = 不換)
--   OVER_T: 警戒 / 全滿撐幾步算輸; 斷線判定固定縮成 3 個 frame
--   ATTACK_N: 對手一共送了幾顆; CUT: 跑到 1/4 時剪斷兩條線
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use std.textio.all;
use work.vga_pkg.all;

entity duel_frame_tb is
    Generic ( SW       : integer := 0;
              TICKS    : integer := 1;
              SKIP     : integer := 2;
              PRELOAD  : boolean := false;
              PEER     : boolean := true;
              PEER_ST  : integer := 0;
              PEER_END : integer := 0;
              ATTACK_N : integer := 0;
              OVER_T   : integer := 120;
              CUT      : boolean := false );
end duel_frame_tb;

architecture Behavioral of duel_frame_tb is
    constant CLK_PERIOD : time := 10 ns;
    constant T          : timing_type := TIMINGS(2);

    signal done     : boolean := false;
    signal CLK      : STD_LOGIC := '0';
    signal RST      : STD_LOGIC := '0';
    signal sw_v     : STD_LOGIC_VECTOR (5 downto 0);
    signal c_scl, c_sda, p_scl, p_sda     : STD_LOGIC;
    signal c_scl_i, c_sda_i               : STD_LOGIC;
    signal p_scl_i, p_sda_i               : STD_LOGIC;
    signal wired    : boolean := PEER;
    signal p_role   : STD_LOGIC;
    signal p_tick   : STD_LOGIC := '0';
    signal p_state  : STD_LOGIC_VECTOR (2 downto 0) := STD_LOGIC_VECTOR(to_unsigned(PEER_ST, 3));
    signal vga_r, vga_g, vga_b : STD_LOGIC_VECTOR (3 downto 0);
    signal vga_hs, vga_vs      : STD_LOGIC;
    signal de       : STD_LOGIC;
    signal pend_bar : STD_LOGIC_VECTOR (7 downto 0);
    signal stat     : STD_LOGIC_VECTOR (4 downto 0);
begin
    sw_v   <= STD_LOGIC_VECTOR(to_unsigned(SW, 6));
    p_role <= not sw_v(0);

    c_scl_i <= '0' when c_scl = '1' or (wired and p_scl = '1') else '1';
    c_sda_i <= '0' when c_sda = '1' or (wired and p_sda = '1') else '1';
    p_scl_i <= '0' when p_scl = '1' or (wired and c_scl = '1') else '1';
    p_sda_i <= '0' when p_sda = '1' or (wired and c_sda = '1') else '1';

    uut: entity work.duel_core
        generic map ( GAME_TICKS => TICKS, PRELOAD => PRELOAD, OVER_T => OVER_T, LINK_T => 3 )
        port map ( CLK      => CLK,
                   RST      => RST,
                   sw       => sw_v,
                   btn      => "00000",
                   scl_low  => c_scl,
                   sda_low  => c_sda,
                   scl_in   => c_scl_i,
                   sda_in   => c_sda_i,
                   vga_r    => vga_r,
                   vga_g    => vga_g,
                   vga_b    => vga_b,
                   vga_hs   => vga_hs,
                   vga_vs   => vga_vs,
                   de       => de,
                   pend_bar => pend_bar,
                   stat     => stat );

    rival: entity work.duel_link
        port map ( CLK      => CLK,
                   RST      => RST,
                   tick     => p_tick,
                   role     => p_role,
                   collide  => '0',
                   scl_in   => p_scl_i,
                   sda_in   => p_sda_i,
                   scl_low  => p_scl,
                   sda_low  => p_sda,
                   tx_total => to_unsigned(ATTACK_N, 8),
                   tx_state => p_state,
                   my_score => to_unsigned(1234, 16),
                   my_flags => x"06",
                   my_count => to_unsigned(17, 8),
                   rx_total => open,
                   rx_state => open,
                   rx_new   => open,
                   op_score => open,
                   op_flags => open,
                   op_count => open,
                   linked   => open,
                   hear     => open,
                   acked    => open,
                   tx_ok    => open,
                   rx_ok    => open,
                   lost_cnt => open,
                   nack_cnt => open,
                   lost_ev  => open,
                   begin_ev => open );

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

    -- 對手的 frame 比自己晚半個, 像兩塊沒有同步的板子
    p_tick_gen: process
        begin
            wait until RST = '1';
            while not done loop
                wait for CLK_PERIOD * 540000;
                wait until CLK'event and CLK = '1';
                p_tick <= '1';
                wait until CLK'event and CLK = '1';
                p_tick <= '0';
                wait for CLK_PERIOD * 543260;
            end loop;
            wait;
        end process;

    stim_process: process
        file f     : text;
        variable l : line;

        -- 只認 非作用 -> 作用 的跳變: delay_line 沒有重置, 剛開始 vga_vs 會從 'U' 跳到別的值
        procedure wait_frames(n : integer) is
            begin
                for i in 1 to n loop
                    wait until vga_vs'event and vga_vs = T.sync_pol and vga_vs'last_value = not T.sync_pol;
                end loop;
            end procedure;
        begin
            wait for CLK_PERIOD * 3;
            RST <= '1';
            wait_frames(1);

            if CUT then
                wait_frames(SKIP / 4);
                wired <= false;
                wait_frames(SKIP - SKIP / 4);
            else
                wait_frames(SKIP / 2);
                if PEER_END /= 0 then
                    p_state <= STD_LOGIC_VECTOR(to_unsigned(PEER_END, 3));
                end if;
                wait_frames(SKIP - SKIP / 2);
            end if;

            file_open(f, "frame.ppm", write_mode);
            write(l, string'("P3"));
            writeline(f, l);
            write(l, T.h_active);
            write(l, ' ');
            write(l, T.v_active);
            writeline(f, l);
            write(l, 15);
            writeline(f, l);

            for row in 0 to T.v_active - 1 loop
                for col in 0 to T.h_active - 1 loop
                    wait until CLK'event and CLK = '1' and de = '1';
                    write(l, to_integer(unsigned(vga_r)));
                    write(l, ' ');
                    write(l, to_integer(unsigned(vga_g)));
                    write(l, ' ');
                    write(l, to_integer(unsigned(vga_b)));
                    write(l, ' ');
                end loop;
                writeline(f, l);
            end loop;
            file_close(f);

            report "frame captured, stat = " & integer'image(to_integer(unsigned(stat))) severity note;
            done <= true;
            wait;
        end process;
end Behavioral;
