----------------------------------------------------------------------------------
-- Module Name: duel_link_tb - Behavioral
-- Description: 板間 I2C 協定的自我檢查: 兩個 duel_link 掛同一條匯流排 (wired-AND)
--   兩塊的時脈週期故意不同 (10 ns / 10.03 ns), frame 長度也不同, 相位會一直漂, 和真的兩塊板一樣
--   RISE0 / RISE1: 上拉很弱, 上升邊慢, 而且兩顆晶片的門檻不同, 看到變高的時間不一樣;
--     50 ns 相當於半個 QUARTER, 換算到上板約 1.2 us
--   SCL、SDA 可以各自剪斷; 剪斷後每一塊只看得到自己拉低的 (上拉各自都有)
--   1. 雙向寫 / 讀的值都對, 沒有 NACK
--   2. 相位漂過整個 frame 的過程中連線不斷、值一直正確
--   3. A 開碰撞模式: 真的發生仲裁, 資料照樣正確
--   4. 兩塊都開碰撞模式: 不會互等, 連線維持
--   5. 只剪 SDA / 只剪 SCL / 全剪: 兩邊都判定斷線; 接回後恢復
--   6. SW0 撥成一樣: 連不上, 只有 NACK; 撥回來恢復
--   7. B 重置: A 判定斷線; B 回來後恢復, 且 A 從來沒看到「狀態 PLAY 但累計是 0」這種拼湊的值
--   PART = 1 另外跑: B 的起跑時間對著 A 第 1 筆的 STOP 一拍一拍掃過去 (0 ~ 79 拍), 每一種時間差兩邊的交易都要成功
--     這是兩塊板時脈不同才會出現的情況: 一塊已經決定要送 START, 另一塊剛好先走
--   全部通過印 "duel_link_tb PASS"
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.duel_pkg.all;

entity duel_link_tb is
    Generic ( PART  : integer := 0;
              RISE0 : time := 20 ns;
              RISE1 : time := 50 ns );
end duel_link_tb;

architecture Behavioral of duel_link_tb is
    constant QUARTER : integer := 10;
    constant FILT    : integer := 2;
    constant TOUT    : integer := 2000;
    constant LINK_T  : integer := 5;
    constant FRAME_A : integer := 10000;
    constant FRAME_B : integer := 10270;

    type sl2   is array (0 to 1) of STD_LOGIC;
    type u8x2  is array (0 to 1) of unsigned (7 downto 0);
    type u16x2 is array (0 to 1) of unsigned (15 downto 0);
    type st2   is array (0 to 1) of STD_LOGIC_VECTOR (2 downto 0);
    type b8x2  is array (0 to 1) of STD_LOGIC_VECTOR (7 downto 0);

    signal done     : boolean := false;
    signal CLK      : sl2 := ('0', '0');
    signal RST      : sl2 := ('0', '0');
    signal tick     : sl2 := ('0', '0');
    signal role     : sl2 := ('0', '1');
    signal collide  : sl2 := ('0', '0');
    signal cut_scl  : boolean := false;
    signal cut_sda  : boolean := false;
    signal scl_i, sda_i, scl_l, sda_l : sl2;

    signal tx_total : u8x2  := (x"11", x"22");
    signal tx_state : st2   := (G_PLAY, G_PLAY);
    signal my_score : u16x2 := (x"1234", x"ABCD");
    signal my_flags : b8x2  := (x"85", x"47");
    signal my_count : u8x2  := (x"0C", x"17");
    signal rx_total, op_count : u8x2;
    signal rx_state : st2;
    signal rx_new   : sl2;
    signal op_score : u16x2;
    signal op_flags : b8x2;
    signal linked, hear, acked, lost_ev : sl2;
    signal tx_ok, rx_ok, lost_cnt, nack_cnt : u16x2;

    signal ftick    : sl2 := ('0', '0');                           -- 自己跑的 frame
    signal stick    : sl2 := ('0', '0');                           -- PART 1 由 stim 指定的起跑時間
    signal drops    : natural := 0;                                -- 任一邊的 linked 掉下來幾次
    signal torn     : natural := 0;
begin
    scl_i(0) <= '0' when scl_l(0) = '1' or (scl_l(1) = '1' and not cut_scl) else '1' after RISE0;
    scl_i(1) <= '0' when scl_l(1) = '1' or (scl_l(0) = '1' and not cut_scl) else '1' after RISE1;
    sda_i(0) <= '0' when sda_l(0) = '1' or (sda_l(1) = '1' and not cut_sda) else '1' after RISE0;
    sda_i(1) <= '0' when sda_l(1) = '1' or (sda_l(0) = '1' and not cut_sda) else '1' after RISE1;

    boards: for b in 0 to 1 generate
        link: entity work.duel_link
            generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT, LINK_T => LINK_T )
            port map ( CLK => CLK(b), RST => RST(b), tick => tick(b), role => role(b), collide => collide(b),
                       scl_in => scl_i(b), sda_in => sda_i(b), scl_low => scl_l(b), sda_low => sda_l(b),
                       tx_total => tx_total(b), tx_state => tx_state(b), my_score => my_score(b),
                       my_flags => my_flags(b), my_count => my_count(b),
                       rx_total => rx_total(b), rx_state => rx_state(b), rx_new => rx_new(b),
                       op_score => op_score(b), op_flags => op_flags(b), op_count => op_count(b),
                       linked => linked(b), hear => hear(b), acked => acked(b),
                       tx_ok => tx_ok(b), rx_ok => rx_ok(b), lost_cnt => lost_cnt(b),
                       nack_cnt => nack_cnt(b), lost_ev => lost_ev(b), begin_ev => open );
    end generate;

    tick <= ftick when PART = 0 else stick;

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
                ftick(0) <= '1';
                wait until CLK(0)'event and CLK(0) = '1';
                ftick(0) <= '0';
            end loop;
            wait;
        end process;

    tick_b: process
        begin
            while not done loop
                for k in 1 to FRAME_B - 1 loop
                    wait until CLK(1)'event and CLK(1) = '1';
                end loop;
                ftick(1) <= '1';
                wait until CLK(1)'event and CLK(1) = '1';
                ftick(1) <= '0';
            end loop;
            wait;
        end process;

    drop_ctr: process(linked)
        begin
            if (linked(0)'event and linked(0) = '0') or (linked(1)'event and linked(1) = '0') then
                drops <= drops + 1;
            end if;
        end process;

    -- B 只會送 (22, PLAY) 或重置後的 (00, WAIT); 其他組合就是兩筆交易混在一起了
    torn_ctr: process(CLK(0))
        begin
            if CLK(0)'event and CLK(0) = '1' then
                if RST(0) = '1' and rx_ok(0) /= 0 and rx_state(0) = G_PLAY and rx_total(0) = 0 then
                    torn <= torn + 1;
                end if;
            end if;
        end process;

    stim_process: process
        variable errors : integer := 0;
        variable d0     : natural;
        variable l0, l1 : unsigned (15 downto 0);
        variable n0, n1 : unsigned (15 downto 0);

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

        procedure check_values(tag : string) is
            begin
                for b in 0 to 1 loop
                    check(linked(b) = '1', tag & ": linked");
                    check(rx_total(b) = tx_total(1 - b) and rx_state(b) = tx_state(1 - b), tag & ": written values");
                    check(op_score(b) = my_score(1 - b) and op_flags(b) = my_flags(1 - b) and
                          op_count(b) = my_count(1 - b), tag & ": read values");
                end loop;
            end procedure;
        begin
            wait for 100 ns;
            RST <= ('1', '1');

            if PART = 1 then
                for k in 0 to 79 loop
                    wait until CLK(0)'event and CLK(0) = '1';
                    stick(0) <= '1';
                    wait until CLK(0)'event and CLK(0) = '1';
                    stick(0) <= '0';
                    loop                                           -- STOP: SCL 高的時候 SDA 上升
                        wait until sda_i(1)'event and sda_i(1) = '1';
                        exit when scl_i(1) = '1' and scl_i(1)'last_event > 20 ns;
                    end loop;
                    for j in 0 to k loop
                        wait until CLK(1)'event and CLK(1) = '1';
                    end loop;
                    stick(1) <= '1';
                    wait until CLK(1)'event and CLK(1) = '1';
                    stick(1) <= '0';
                    wait for 85 us;
                    check(tx_ok(0) = k + 1 and tx_ok(1) = k + 1 and rx_ok(0) = k + 1 and rx_ok(1) = k + 1,
                          "sweep " & integer'image(k) & ": every transaction must get through");
                    check(nack_cnt(0) = 0 and nack_cnt(1) = 0, "sweep " & integer'image(k) & ": no NACK");
                    exit when errors > 6;
                end loop;
                check(lost_cnt(0) + lost_cnt(1) > 0, "sweep: some offsets must end in arbitration");
                report "sweep: " & integer'image(to_integer(lost_cnt(0) + lost_cnt(1))) & " arbitrations" severity note;
                if errors = 0 then
                    report "duel_link_tb PASS" severity note;
                end if;
                done <= true;
                wait;
            end if;

            wait_frames(4);
            check_values("1");
            check(nack_cnt(0) = 0 and nack_cnt(1) = 0, "1: no NACK");

            -- frame 差約 300 個 CLK, 35 個 frame 剛好漂過一整圈
            d0 := drops;
            for k in 1 to 20 loop
                tx_total(0) <= tx_total(0) + 7;
                tx_total(1) <= tx_total(1) + 3;
                my_score(0) <= my_score(0) + 1111;
                my_score(1) <= my_score(1) + 257;
                wait_frames(2);
                check_values("2");
            end loop;
            check(drops = d0, "2: link never dropped while the phase drifted");
            check(nack_cnt(0) = 0 and nack_cnt(1) = 0, "2: no NACK");

            collide(0) <= '1';
            wait_frames(2);
            l0 := lost_cnt(0);
            l1 := lost_cnt(1);
            tx_total <= (x"5A", x"A5");
            wait_frames(20);
            check(lost_cnt(0) + lost_cnt(1) >= l0 + l1 + 2, "3: collide mode must cause arbitration");
            check(lost_cnt(1) = l1, "3: P2 writes 0x42 and never loses to 0x43");
            check_values("3");
            report "collide: " & integer'image(to_integer(lost_cnt(0) - l0)) & " losses in 20 frames" severity note;

            collide(1) <= '1';
            d0 := drops;
            wait_frames(20);
            check_values("4");
            check(drops = d0, "4: both collide switches on must not stall the link");
            collide <= ('0', '0');

            cut_sda <= true;
            wait_frames(8);
            check(linked = ('0', '0'), "5: SDA cut");
            cut_sda <= false;
            wait_frames(4);
            check_values("5 SDA back");
            cut_scl <= true;
            wait_frames(8);
            check(linked = ('0', '0'), "5: SCL cut");
            cut_scl <= false;
            wait_frames(4);
            check_values("5 SCL back");
            cut_scl <= true;
            cut_sda <= true;
            tx_total <= (x"77", x"22");
            wait_frames(8);
            check(linked = ('0', '0'), "5: both cut");
            cut_scl <= false;
            cut_sda <= false;
            wait_frames(4);
            check_values("5 both back");

            role(1) <= '0';
            wait_frames(8);
            check(linked = ('0', '0') and hear = ('0', '0') and acked = ('0', '0'), "6: same role never links");
            n0 := nack_cnt(0);
            n1 := nack_cnt(1);
            wait_frames(3);
            check(nack_cnt(0) > n0 and nack_cnt(1) > n1, "6: NACK keeps counting");
            role(1) <= '1';
            wait_frames(4);
            check_values("6 back");

            RST(1)      <= '0';
            tx_state(1) <= G_WAIT;
            tx_total(1) <= x"00";
            wait for 700 us;
            check(linked(0) = '0', "7: A sees B gone");
            RST(1) <= '1';
            wait_frames(4);
            check_values("7 back");
            check(torn = 0, "7: total and state always change together");

            if errors = 0 then
                report "duel_link_tb PASS" severity note;
            else
                report "duel_link_tb FAILED: " & integer'image(errors) & " errors" severity error;
            end if;
            done <= true;
            wait;
        end process;
end Behavioral;
