----------------------------------------------------------------------------------
-- Module Name: fm_frame_tb - Behavioral
-- Description: 畫面擷取 testbench, 把 fm_core 輸出的一整張 1024x768 畫面寫成 frame.ppm (P3, 每色 0..15)
--   tools/sim.py 用 xelab -generic_top 改 generic, 再把 ppm 轉成 png 檢查
--   JA2 的兩側 I2C 腳位在這裡模擬: JUMPER = true 表示 19-23、21-24 有接線 (兩側同一條匯流排),
--     false 表示沒接 (slave 側只有上拉); SW 的 bit 3 是內部迴路
--   SW = 開關 (bit 0 凍結波形, 1 只抓仲裁, 2 M2 錯開, 3 內部迴路, 4 / 5 LED 頁)
--   PS = true: Zynq PS 的 I2C1 (slave 0x50) 也接在 master 側 (上板是 26-19、28-21 兩條杜邦線), 用 ps_slave_model 代替,
--     回覆值 PSVAL; false = PS 沒接, M3 收到 NACK
--   按鍵 (經 M1 走 I2C, 每個 frame 才送一次, 所以按下 / 放開都要撐過幾個 frame):
--     DROPS 次: 往左或往右 (交替) 按住 MOVE 個 frame, 再按 C 放下; 之後按住 BTN (C U D L R = 1 2 4 8 16)
--     HOLD 個 frame, 再等 SKIP 個 frame 才擷取
--   TICKS = fm_core 的 GAME_TICKS: 每個 frame 遊戲走幾步; PRELOAD = 箱子一開始就有 16 顆
--   直接驅動像素時脈, 跳過 MMCM, CLK 週期不影響畫面內容
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use std.textio.all;
use work.vga_pkg.all;

entity fm_frame_tb is
    Generic ( SW      : integer := 0;
              BTN     : integer := 0;
              HOLD    : integer := 0;
              DROPS   : integer := 0;
              MOVE    : integer := 2;
              TICKS   : integer := 1;
              SKIP    : integer := 1;
              PRELOAD : boolean := false;
              JUMPER  : boolean := true;
              PS      : boolean := true;
              PSVAL   : integer := 16#7E# );
end fm_frame_tb;

architecture Behavioral of fm_frame_tb is
    signal CLK      : STD_LOGIC := '0';
    signal RST      : STD_LOGIC := '0';
    signal sw_v     : STD_LOGIC_VECTOR (5 downto 0);
    signal p_scl_l  : STD_LOGIC;
    signal p_sda_l  : STD_LOGIC;
    signal btn_v    : STD_LOGIC_VECTOR (4 downto 0) := (others => '0');
    signal m_scl_o  : STD_LOGIC;
    signal m_sda_o  : STD_LOGIC;
    signal s_sda_o  : STD_LOGIC;
    signal scl_bus  : STD_LOGIC;
    signal sda_bus  : STD_LOGIC;
    signal m_scl_i  : STD_LOGIC;
    signal m_sda_i  : STD_LOGIC;
    signal s_scl_i  : STD_LOGIC;
    signal s_sda_i  : STD_LOGIC;
    signal vga_r, vga_g, vga_b : STD_LOGIC_VECTOR (3 downto 0);
    signal vga_hs, vga_vs      : STD_LOGIC;
    signal de       : STD_LOGIC;
    signal score_lo : STD_LOGIC_VECTOR (7 downto 0);
    signal stat     : STD_LOGIC_VECTOR (4 downto 0);
    signal done     : boolean := false;

    constant CLK_PERIOD : time := 10 ns;
    constant T          : timing_type := TIMINGS(2);
begin
    sw_v <= STD_LOGIC_VECTOR(to_unsigned(SW, 6));

    -- 上拉: 沒人拉低就是 1
    scl_bus <= '0' when m_scl_o = '1' or p_scl_l = '1' else '1';
    sda_bus <= '0' when m_sda_o = '1' or p_sda_l = '1' or (JUMPER and s_sda_o = '1') else '1';
    m_scl_i <= scl_bus;
    m_sda_i <= sda_bus;
    s_scl_i <= scl_bus when JUMPER else '1';
    s_sda_i <= sda_bus when JUMPER else
               '0'     when s_sda_o = '1' else
               '1';

    ps_slave: entity work.ps_slave_model
        generic map ( STRETCH => 3 us )
        port map ( scl_in  => scl_bus,
                   sda_in  => sda_bus,
                   scl_low => p_scl_l,
                   sda_low => p_sda_l,
                   present => PS,
                   reply   => STD_LOGIC_VECTOR(to_unsigned(PSVAL, 8)),
                   wr_cnt  => open,
                   wr_len  => open,
                   last_wr => open,
                   rd_cnt  => open );

    uut: entity work.fm_core
        generic map ( GAME_TICKS => TICKS, PRELOAD => PRELOAD )
        port map ( CLK      => CLK,
                   RST      => RST,
                   sw       => sw_v,
                   btn      => btn_v,
                   m_scl_o  => m_scl_o,
                   m_sda_o  => m_sda_o,
                   m_scl_i  => m_scl_i,
                   m_sda_i  => m_sda_i,
                   s_sda_o  => s_sda_o,
                   s_scl_i  => s_scl_i,
                   s_sda_i  => s_sda_i,
                   vga_r    => vga_r,
                   vga_g    => vga_g,
                   vga_b    => vga_b,
                   vga_hs   => vga_hs,
                   vga_vs   => vga_vs,
                   de       => de,
                   score_lo => score_lo,
                   ps_val   => open,
                   led_go   => '0',
                   led_d0   => x"00",
                   led_d1   => x"00",
                   m4_stat  => open,
                   led44    => open,
                   stat     => stat );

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

    stim_process: process
        file f    : text;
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

            for d in 1 to DROPS loop
                if d mod 2 = 0 then
                    btn_v <= "01000";                                 -- L
                else
                    btn_v <= "10000";                                 -- R
                end if;
                wait_frames(MOVE * (1 + d mod 3));
                btn_v <= "00000";
                wait_frames(1);
                btn_v <= "00001";                                     -- C
                wait_frames(2);
                btn_v <= "00000";
                wait_frames(1);
            end loop;

            btn_v <= STD_LOGIC_VECTOR(to_unsigned(BTN, 5));
            wait_frames(HOLD);
            btn_v <= (others => '0');
            wait_frames(SKIP);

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

            report "frame captured, score_lo = " & integer'image(to_integer(unsigned(score_lo))) &
                   ", stat = " & integer'image(to_integer(unsigned(stat))) severity note;
            done <= true;
            wait;
        end process;
end Behavioral;
