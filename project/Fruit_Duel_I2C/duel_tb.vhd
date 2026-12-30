----------------------------------------------------------------------------------
-- Module Name: duel_tb - Behavioral
-- Description: 整場對戰的自我檢查: 兩組 duel_link + duel_game 掛同一條匯流排, 時脈和 frame 長度都不同
--   物理用 testbench 的 merge / danger / full 代替 (物理本身在 ../Fruit_Merge_I2C/fm_phys_tb 測過),
--     這樣才能準確算「送了幾顆、收到幾顆」
--   1. 只有一邊準備: 不開局; 兩邊都準備: 一起進 PLAY
--   2. A 送攻擊, B 掉下來的顆數完全相同; 低等級合成不算攻擊; 玩家自己放下的不算進垃圾
--   3. 斷線: 兩邊暫停; 斷線瞬間的攻擊在接回後補上, 不多不少
--   4. 累計值繞過 255 -> 0: 顆數仍然對
--   5. 箱子滿: 垃圾繼續排隊, 有空位才掉
--   6. A 爆掉: A LOSE、B WIN; 再按 U 開新局, 沒有殘留的垃圾
--   7. 同時爆掉: 兩邊都 LOSE (平手)
--   8. PLAY 中對方重置: 回到 WAIT, 沒有冒出垃圾
--   9. 拔線 -> 對方重置並按好準備 -> 接回: 一樣要退出這一局, 沒有冒出垃圾
--  10. 單機模式: 不用對手就能玩, 對方不會因此開局
--   全部通過印 "duel_tb PASS"
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;
use work.duel_pkg.all;

entity duel_tb is
end duel_tb;

architecture Behavioral of duel_tb is
    constant QUARTER : integer := 4;
    constant FILT    : integer := 1;
    constant TOUT    : integer := 1000;
    constant LINK_T  : integer := 4;
    constant GGAP    : integer := 3;
    constant OVER_T  : integer := 6;
    constant FRAME_A : integer := 4000;
    constant FRAME_B : integer := 4130;

    type sl2   is array (0 to 1) of STD_LOGIC;
    type u4x2  is array (0 to 1) of unsigned (3 downto 0);
    type u8x2  is array (0 to 1) of unsigned (7 downto 0);
    type u10x2 is array (0 to 1) of unsigned (9 downto 0);
    type u16x2 is array (0 to 1) of unsigned (15 downto 0);
    type st2   is array (0 to 1) of STD_LOGIC_VECTOR (2 downto 0);
    type b5x2  is array (0 to 1) of STD_LOGIC_VECTOR (4 downto 0);
    type b8x2  is array (0 to 1) of STD_LOGIC_VECTOR (7 downto 0);
    type int2  is array (0 to 1) of integer;

    signal done     : boolean := false;
    signal CLK      : sl2 := ('0', '0');
    signal RST      : sl2 := ('0', '0');
    signal tick     : sl2 := ('0', '0');
    signal cut      : boolean := false;
    signal scl_i, sda_i, scl_l, sda_l : sl2;
    signal role     : sl2 := ('0', '1');

    signal btn      : b5x2 := (others => "00000");
    signal solo     : sl2 := ('0', '0');
    signal merge    : sl2 := ('0', '0');
    signal merge_lv : u4x2 := (others => "0000");
    signal danger   : sl2 := ('0', '0');
    signal full     : sl2 := ('0', '0');

    signal tx_total, rx_total, op_count, pend : u8x2;
    signal tx_state, rx_state, state          : st2;
    signal rx_new, linked, hear, acked        : sl2;
    signal op_score, score                    : u16x2;
    signal op_flags                           : b8x2;
    signal tx_ok, rx_ok, lost_cnt, nack_cnt   : u16x2;
    signal lost_ev, spawn, clear, run         : sl2;
    signal spawn_x, cursor_x                  : u10x2;
    signal spawn_lv, cur_lv, next_lv, best_lv : u4x2;
    signal can_drop, warn                     : sl2;

    signal spawns   : int2 := (0, 0);
    signal bad_x    : natural := 0;
begin
    scl_i(0) <= '0' when scl_l(0) = '1' or (scl_l(1) = '1' and not cut) else '1';
    scl_i(1) <= '0' when scl_l(1) = '1' or (scl_l(0) = '1' and not cut) else '1';
    sda_i(0) <= '0' when sda_l(0) = '1' or (sda_l(1) = '1' and not cut) else '1';
    sda_i(1) <= '0' when sda_l(1) = '1' or (sda_l(0) = '1' and not cut) else '1';

    boards: for b in 0 to 1 generate
        link: entity work.duel_link
            generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT, LINK_T => LINK_T )
            port map ( CLK => CLK(b), RST => RST(b), tick => tick(b), role => role(b), collide => '0',
                       scl_in => scl_i(b), sda_in => sda_i(b), scl_low => scl_l(b), sda_low => sda_l(b),
                       tx_total => tx_total(b), tx_state => tx_state(b), my_score => score(b),
                       my_flags => x"00", my_count => x"00",
                       rx_total => rx_total(b), rx_state => rx_state(b), rx_new => rx_new(b),
                       op_score => op_score(b), op_flags => op_flags(b), op_count => op_count(b),
                       linked => linked(b), hear => hear(b), acked => acked(b),
                       tx_ok => tx_ok(b), rx_ok => rx_ok(b), lost_cnt => lost_cnt(b),
                       nack_cnt => nack_cnt(b), lost_ev => lost_ev(b), begin_ev => open );

        game: entity work.duel_game
            generic map ( COOL => 2, GGAP => GGAP, OVER_T => OVER_T )
            port map ( CLK => CLK(b), RST => RST(b), tick => tick(b), btn => btn(b), solo => solo(b),
                       linked => linked(b), rx_total => rx_total(b), rx_state => rx_state(b),
                       rx_new => rx_new(b), tx_total => tx_total(b), tx_state => tx_state(b),
                       spawn => spawn(b), spawn_x => spawn_x(b), spawn_lv => spawn_lv(b), clear => clear(b),
                       merge => merge(b), merge_lv => merge_lv(b), danger => danger(b), full => full(b),
                       run => run(b), state => state(b), cursor_x => cursor_x(b), cur_lv => cur_lv(b),
                       next_lv => next_lv(b), can_drop => can_drop(b), warn => warn(b), pend => pend(b),
                       score => score(b), best_lv => best_lv(b) );

        spawn_ctr: process(CLK(b))
            begin
                if CLK(b)'event and CLK(b) = '1' then
                    if spawn(b) = '1' then
                        spawns(b) <= spawns(b) + 1;
                    end if;
                end if;
            end process;
    end generate;

    x_check: process(CLK(1))
        begin
            if CLK(1)'event and CLK(1) = '1' then
                if spawn(1) = '1' and (to_integer(spawn_x(1)) < BOX_L + RADIUS(to_integer(spawn_lv(1))) or
                                       to_integer(spawn_x(1)) > BOX_R - RADIUS(to_integer(spawn_lv(1)))) then
                    bad_x <= bad_x + 1;
                end if;
            end if;
        end process;

    clk_a: process
        begin
            while not done loop
                CLK(0) <= '0';
                wait for 5 ns;
                CLK(0) <= '1';
                wait for 5 ns;
            end loop;
            wait;
        end process;

    clk_b: process
        begin
            wait for 3 ns;
            while not done loop
                CLK(1) <= '0';
                wait for 5015 ps;
                CLK(1) <= '1';
                wait for 5015 ps;
            end loop;
            wait;
        end process;

    tick_a: process
        begin
            while not done loop
                for k in 1 to FRAME_A - 1 loop
                    wait until CLK(0)'event and CLK(0) = '1';
                end loop;
                tick(0) <= '1';
                wait until CLK(0)'event and CLK(0) = '1';
                tick(0) <= '0';
            end loop;
            wait;
        end process;

    tick_b: process
        begin
            while not done loop
                for k in 1 to FRAME_B - 1 loop
                    wait until CLK(1)'event and CLK(1) = '1';
                end loop;
                tick(1) <= '1';
                wait until CLK(1)'event and CLK(1) = '1';
                tick(1) <= '0';
            end loop;
            wait;
        end process;

    stim_process: process
        variable errors : integer := 0;
        variable s0, s1 : integer;

        procedure check(ok : boolean; msg : string) is
            begin
                if not ok then
                    report "FAIL: " & msg severity error;
                    errors := errors + 1;
                end if;
            end procedure;

        procedure wait_frames(n : integer) is
            begin
                for k in 1 to n loop
                    wait until CLK(1)'event and CLK(1) = '1' and tick(1) = '1';
                end loop;
            end procedure;

        procedure press(b, key : integer) is
            begin
                btn(b)(key) <= '1';
                wait_frames(2);
                btn(b)(key) <= '0';
                wait_frames(2);
            end procedure;

        -- 'event 只能用在固定 index 的訊號上, 所以兩塊的時脈分開寫
        procedure edge(b : integer) is
            begin
                if b = 0 then
                    wait until CLK(0)'event and CLK(0) = '1';
                else
                    wait until CLK(1)'event and CLK(1) = '1';
                end if;
            end procedure;

        procedure hit(b, lv : integer) is
            begin
                edge(b);
                merge(b)    <= '1';
                merge_lv(b) <= to_unsigned(lv, 4);
                edge(b);
                merge(b)    <= '0';
            end procedure;

        procedure start_round(tag : string) is
            begin
                press(0, B_U);
                press(1, B_U);
                wait_frames(4);
                check(state = (G_PLAY, G_PLAY), tag & ": both in PLAY");
                check(pend(0) = 0 and pend(1) = 0, tag & ": no leftover garbage");
                check(score(0) = 0 and score(1) = 0, tag & ": scores cleared");
            end procedure;
        begin
            wait for 100 ns;
            RST <= ('1', '1');
            wait_frames(4);

            -- 1
            check(linked = ('1', '1') and state = (G_WAIT, G_WAIT), "1: linked, both waiting");
            press(0, B_U);
            wait_frames(3);
            check(state = (G_READY, G_WAIT), "1: one side ready must not start");
            press(1, B_U);
            wait_frames(3);
            check(state = (G_PLAY, G_PLAY), "1: both ready starts both");

            -- 2
            s0 := spawns(0);
            s1 := spawns(1);
            hit(0, 0);
            hit(0, 2);
            wait_frames(4);
            check(spawns(1) = s1, "2: small merges do not attack");
            hit(0, 3);
            hit(0, 6);
            hit(0, 9);
            wait_frames(4 + 9 * (GGAP + 1));
            check(spawns(1) = s1 + 9, "2: B got 1 + 2 + 6 garbage, saw " & integer'image(spawns(1) - s1));
            check(spawns(0) = s0, "2: A got none");
            check(op_score(1) = score(0) and score(0) = 1 + 6 + 10 + 28 + 100, "2: B reads A's score");
            press(0, B_C);
            check(spawns(0) = s0 + 1 and spawns(1) = s1 + 9, "2: player drop is local");

            -- 3
            s1 := spawns(1);
            cut <= true;
            hit(0, 8);
            wait_frames(LINK_T + 3);
            check(run = ('0', '0') and state = (G_PLAY, G_PLAY), "3: both paused while cut");
            check(spawns(1) = s1, "3: nothing falls while cut");
            cut <= false;
            wait_frames(4 + 4 * (GGAP + 1));
            check(run = ('1', '1'), "3: resumed");
            check(spawns(1) = s1 + 4, "3: the attack made during the cut arrives exactly once");

            -- 4: 目前累計 13, 再送 43 x 6 = 258 -> 繞過 0
            s1 := spawns(1);
            for k in 1 to 43 loop
                hit(0, 9);
                if k mod 11 = 0 then
                    wait_frames(3);
                end if;
            end loop;
            wait_frames(3);
            check(to_integer(tx_total(0)) = (13 + 258) mod 256, "4: total wrapped");
            check(spawns(1) - s1 + to_integer(pend(1)) = 258, "4: wrap keeps the count");
            report "4: dropped " & integer'image(spawns(1) - s1) & ", pending " &
                   integer'image(to_integer(pend(1))) severity note;

            -- 5
            full(1) <= '1';
            wait_frames(1);
            s1 := spawns(1);
            s0 := to_integer(pend(1));
            wait_frames(OVER_T - 3);
            check(spawns(1) = s1 and to_integer(pend(1)) = s0, "5: garbage queues while the box is full");
            full(1) <= '0';
            wait_frames(GGAP + 1);
            check(spawns(1) > s1 and state(1) = G_PLAY, "5: falls again when there is room");

            -- 6
            danger(0) <= '1';
            wait_frames(OVER_T + 5);
            check(state = (G_LOSE, G_WIN), "6: A loses, B wins");
            danger(0) <= '0';
            start_round("6");
            s0 := spawns(0);
            s1 := spawns(1);
            wait_frames(8);
            check(spawns(0) = s0 and spawns(1) = s1, "6: no garbage from the previous round");

            -- 7: 箱子全滿也算輸
            danger(0) <= '1';
            full(1)   <= '1';
            wait_frames(OVER_T + 5);
            check(state = (G_LOSE, G_LOSE), "7: draw");
            danger(0) <= '0';
            full(1)   <= '0';
            start_round("7");

            -- 8
            hit(0, 9);
            wait_frames(3 + 6 * (GGAP + 1));
            s1 := spawns(1);
            RST(0) <= '0';
            wait for 1 us;
            RST(0) <= '1';
            wait_frames(LINK_T + 6);
            check(state = (G_WAIT, G_WAIT), "8: peer reset ends the round");
            check(spawns(1) = s1, "8: no fake garbage");
            start_round("8");

            -- 9
            hit(0, 9);
            wait_frames(3 + 6 * (GGAP + 1));
            cut <= true;
            wait_frames(LINK_T + 2);
            RST(0) <= '0';
            wait for 1 us;
            RST(0) <= '1';
            wait_frames(2);
            press(0, B_U);
            check(state = (G_READY, G_PLAY), "9: setup");
            s1 := spawns(1);
            cut <= false;
            wait_frames(8);
            check(state(1) = G_WAIT, "9: B leaves the old round");
            check(spawns(1) = s1 and pend(1) = 0, "9: no fake garbage");
            wait_frames(4);
            check(state(0) /= G_PLAY, "9: A must not play alone");
            RST <= ('0', '0');
            wait for 1 us;
            RST <= ('1', '1');
            wait_frames(4);

            -- 10
            solo(0) <= '1';
            press(1, B_U);
            press(0, B_U);
            wait_frames(3);
            check(state(0) = G_PLAY and run(0) = '1', "10: solo plays");
            check(state(1) = G_READY, "10: solo never starts the peer");
            cut <= true;
            wait_frames(LINK_T + 3);
            check(run(0) = '1', "10: solo ignores the link");

            check(bad_x = 0, "garbage always inside the walls");
            if errors = 0 then
                report "duel_tb PASS" severity note;
            else
                report "duel_tb FAILED: " & integer'image(errors) & " errors" severity error;
            end if;
            done <= true;
            wait;
        end process;
end Behavioral;
