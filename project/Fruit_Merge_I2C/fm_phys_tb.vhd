----------------------------------------------------------------------------------
-- Module Name: fm_phys_tb - Behavioral
-- Description: fm_phys 自我檢查 testbench: 每做完一個 step 就馬上給下一個 (不用等 frame), 很快跑完幾百步
--   1. 放一顆 2 級的, 落地後要停在底板上 (圓心 = BOX_F - r, 誤差 1 像素內), 而且停住不再動
--   2. 同一個位置再放一顆 2 級: 要合成 1 次 (merge_lv = 2), 箱子裡只剩 1 顆 3 級的
--   3. 在不同位置放 14 顆大小不一的: 每一顆都在牆內, 兩兩重疊不超過 TOL 像素 (堆疊穩定)
--   4. clear 後箱子要清空
--   5. 重力從 port 來 (上板時是 M3 從 PS 讀回的值): 同樣放一顆、走 20 步, 重力 15 要比重力 1 掉得遠很多;
--      重力 15 時再堆 14 顆, 一樣要在牆內、重疊不超過 TOL (重力大, 往下壓的力量也大)
--   全部通過印 "fm_phys_tb PASS"
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use IEEE.math_real.all;
use work.fm_pkg.all;

entity fm_phys_tb is
    Generic ( TOL : integer := 3 );
end fm_phys_tb;

architecture Behavioral of fm_phys_tb is
    constant CLK_PERIOD : time := 10 ns;

    signal CLK      : STD_LOGIC := '0';
    signal RST      : STD_LOGIC := '0';
    signal done     : boolean := false;
    signal step     : STD_LOGIC := '0';
    signal gravity  : unsigned (3 downto 0) := to_unsigned(GRAV, 4);
    signal clear    : STD_LOGIC := '0';
    signal spawn    : STD_LOGIC := '0';
    signal spawn_x  : unsigned (9 downto 0) := (others => '0');
    signal spawn_lv : unsigned (3 downto 0) := (others => '0');
    signal busy     : STD_LOGIC;
    signal merge    : STD_LOGIC;
    signal merge_lv : unsigned (3 downto 0);
    signal danger   : STD_LOGIC;
    signal full     : STD_LOGIC;
    signal sx, sy   : u10_arr (0 to NSLOT - 1);
    signal slv      : u4_arr (0 to NSLOT - 1);
    signal son      : STD_LOGIC_VECTOR (NSLOT - 1 downto 0);
    signal merges   : integer := 0;
    signal last_mlv : integer := -1;
    signal max_clk  : integer := 0;
begin
    uut: entity work.fm_phys
        port map ( CLK => CLK, RST => RST, step => step, gravity => gravity, snap => step, clear => clear,
                   spawn => spawn, spawn_x => spawn_x, spawn_lv => spawn_lv,
                   busy => busy, merge => merge, merge_lv => merge_lv, danger => danger, full => full,
                   sx => sx, sy => sy, slv => slv, son => son );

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

    merge_count: process(CLK)
        begin
            if CLK'event and CLK = '1' and merge = '1' then
                merges   <= merges + 1;
                last_mlv <= to_integer(merge_lv);
            end if;
        end process;

    -- 一個 step 最多花幾個 CLK (要遠小於一個 frame 的 1M)
    step_len: process(CLK)
        variable n : integer := 0;
        begin
            if CLK'event and CLK = '1' then
                if busy = '1' then
                    n := n + 1;
                    if n > max_clk then
                        max_clk <= n;
                    end if;
                else
                    n := 0;
                end if;
            end if;
        end process;

    stim_process: process
        variable errors : integer := 0;
        variable cnt    : integer;
        variable y0     : integer;
        variable dx, dy : real;
        variable ovl    : real;
        variable worst  : real;
        variable y_lo   : integer;

        procedure check(ok : boolean; msg : string) is
            begin
                if not ok then
                    report "FAIL: " & msg severity error;
                    errors := errors + 1;
                end if;
            end procedure;

        -- 跑 n 個 step; snap 和 step 同一拍, 下一個 step 開始時才看得到上一步的結果
        procedure run_steps(n : integer) is
            begin
                for k in 1 to n loop
                    wait until CLK'event and CLK = '1' and busy = '0';
                    step <= '1';
                    wait until CLK'event and CLK = '1';
                    step <= '0';
                    wait until CLK'event and CLK = '1';
                end loop;
                wait until CLK'event and CLK = '1' and busy = '0';
                step <= '1';                                        -- 只為了 snap, 多走一步沒關係
                wait until CLK'event and CLK = '1';
                step <= '0';
                wait until CLK'event and CLK = '1';
            end procedure;

        procedure drop(x, l : integer) is
            begin
                wait until CLK'event and CLK = '1';
                spawn_x  <= to_unsigned(x, 10);
                spawn_lv <= to_unsigned(l, 4);
                spawn    <= '1';
                wait until CLK'event and CLK = '1';
                spawn    <= '0';
            end procedure;

        function count_on(v : STD_LOGIC_VECTOR) return integer is
            variable c : integer := 0;
        begin
            for k in v'range loop
                if v(k) = '1' then
                    c := c + 1;
                end if;
            end loop;
            return c;
        end function;

        procedure clear_box is
            begin
                wait until CLK'event and CLK = '1';
                clear <= '1';
                wait until CLK'event and CLK = '1';
                clear <= '0';
                run_steps(1);
            end procedure;

        -- 在不同位置放 14 顆大小不一的: 少數會合成, 其他要堆好不互相陷進去, 也不能跑出牆外
        procedure stack_test(tag : string) is
            begin
                for k in 0 to 13 loop
                    drop(BOX_L + 40 + (k * 97) mod 320, (k * 3) mod 5);
                    run_steps(25);
                end loop;
                run_steps(250);
                cnt   := count_on(son);
                worst := 0.0;
                report tag & ": " & integer'image(cnt) & " fruits, " & integer'image(merges) & " merges, " &
                       "longest step " & integer'image(max_clk) & " CLK" severity note;
                for a in 0 to NSLOT - 1 loop
                    if son(a) = '1' then
                        check(to_integer(sx(a)) - RADIUS(to_integer(slv(a))) >= BOX_L - 1 and
                              to_integer(sx(a)) + RADIUS(to_integer(slv(a))) <= BOX_R + 1 and
                              to_integer(sy(a)) + RADIUS(to_integer(slv(a))) <= BOX_F + 1,
                              tag & ": fruit " & integer'image(a) & " outside the box");
                        for b in a + 1 to NSLOT - 1 loop
                            if son(b) = '1' then
                                dx  := real(to_integer(sx(a)) - to_integer(sx(b)));
                                dy  := real(to_integer(sy(a)) - to_integer(sy(b)));
                                ovl := real(RADIUS(to_integer(slv(a))) + RADIUS(to_integer(slv(b)))) -
                                       sqrt(dx * dx + dy * dy);
                                if ovl > worst then
                                    worst := ovl;
                                end if;
                            end if;
                        end loop;
                    end if;
                end loop;
                report tag & ": worst overlap " & integer'image(integer(worst * 10.0)) & " / 10 px" severity note;
                check(worst <= real(TOL), tag & ": overlap too large");
                check(max_clk < 200000, tag & ": step too long");
            end procedure;
        begin
            wait for CLK_PERIOD * 5;
            RST <= '1';
            wait for CLK_PERIOD * 5;

            -- 1. 落地停住
            drop(500, 2);
            run_steps(120);
            check(son(0) = '1' and slv(0) = 2, "1: slot 0 must hold level 2");
            check(abs(to_integer(sy(0)) - (BOX_F - RADIUS(2))) <= 1,
                  "1: resting y = " & integer'image(to_integer(sy(0))));
            y0 := to_integer(sy(0));
            run_steps(30);
            check(to_integer(sy(0)) = y0 and to_integer(sx(0)) = 500, "1: must stay put");

            -- 2. 合成
            drop(500, 2);
            run_steps(150);
            check(merges = 1 and last_mlv = 2, "2: one merge of level 2, got " & integer'image(merges));
            check(count_on(son) = 1, "2: one fruit left");
            for k in 0 to NSLOT - 1 loop
                if son(k) = '1' then
                    check(slv(k) = 3, "2: merged fruit must be level 3");
                    check(abs(to_integer(sy(k)) - (BOX_F - RADIUS(3))) <= 1, "2: merged fruit on floor");
                end if;
            end loop;

            -- 3. 堆疊: 等級交錯排, 少數會合成, 其他要堆好不互相陷進去
            stack_test("3");

            -- 4. 清空
            clear_box;
            check(count_on(son) = 0, "4: clear");

            -- 5. 重力: 1 = 慢慢飄, 15 = 往下衝 (上限 VMAX); 20 步後的高度要差很多
            gravity <= to_unsigned(1, 4);
            drop(500, 0);
            run_steps(20);
            y_lo := to_integer(sy(0));
            clear_box;
            gravity <= to_unsigned(15, 4);
            drop(500, 0);
            run_steps(20);
            report "5: after 20 steps y = " & integer'image(y_lo) & " (gravity 1), " &
                   integer'image(to_integer(sy(0))) & " (gravity 15)" severity note;
            check(to_integer(sy(0)) > y_lo + 80, "5: gravity 15 must fall much further than gravity 1");
            clear_box;
            stack_test("5 gravity 15");

            if errors = 0 then
                report "fm_phys_tb PASS" severity note;
            else
                report "fm_phys_tb FAILED: " & integer'image(errors) & " errors" severity error;
            end if;
            done <= true;
            wait;
        end process;
end Behavioral;
