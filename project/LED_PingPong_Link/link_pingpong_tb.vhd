----------------------------------------------------------------------------------
-- Module Name: link_pingpong_tb - Behavioral
-- Description: 兩個 link_top 接同一條線的自我檢查 testbench
--   a = 主機 (EGO-XZ7), b = 從機 (ZedBoard); 另外 c / d 兩個都設成主機, 確認不會誤連
--   線用 resolved std_logic + 'H' 模擬兩端的內部上拉; cut = true 時把線拉死在 '0' 模擬斷線
--   CLK_FREQ 設 100_000、LINK_BIT 設 8 讓模擬加速:
--     取樣 1000 CLK, 初速一格 12500 CLK, 比分顯示 100000 CLK,
--     一框週期 400 CLK, 斷線判定 20000 CLK
--   只看兩塊板子的 led 判斷遊戲狀態, 和玩家在板子上看到的一樣
--   打一整局: 主機發球 -> 從機擊回 -> 主機漏接 -> 從機發球主機太早按 -> 斷線凍結再接回
--             -> 主機擊回從機漏接 -> 主機連得到 4 分 -> 輸家不能開新局, 贏家開新局
--   線上出現強 '1' / 'X', 或 c / d 曾經離開等待圖樣, 都算錯
--   全部通過最後印出 "link_pingpong_tb PASS"
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;

entity link_pingpong_tb is
end link_pingpong_tb;

architecture Behavioral of link_pingpong_tb is
    component link_top
        Generic ( CLK_FREQ : integer := 100_000_000;
                  LINK_BIT : integer := 2000 );
        Port ( CLK   : in    STD_LOGIC;
               RST   : in    STD_LOGIC;
               role  : in    STD_LOGIC;
               dbg_sw : in   STD_LOGIC;
               btn_d : in    STD_LOGIC;
               led   : out   STD_LOGIC_VECTOR (7 downto 0);
               link  : inout STD_LOGIC);
    end component;

    constant FREQ       : integer := 100_000;
    constant LBIT       : integer := 8;
    constant CLK_PERIOD : time := 10 ns;
    constant SAMP       : time := CLK_PERIOD * (FREQ / 100);
    constant STEP0      : time := CLK_PERIOD * (FREQ / 8);
    constant SHOW       : time := CLK_PERIOD * FREQ;
    constant FRAME_T    : time := CLK_PERIOD * (LBIT * 50);
    constant TIMEOUT    : time := FRAME_T * 50;

    constant WAIT1 : STD_LOGIC_VECTOR (7 downto 0) := "01000010";
    constant WAIT2 : STD_LOGIC_VECTOR (7 downto 0) := "00011000";

    signal CLK   : STD_LOGIC := '0';
    signal RST   : STD_LOGIC := '0';
    signal RST_D : STD_LOGIC := '0';
    signal btn_a : STD_LOGIC := '0';
    signal btn_b : STD_LOGIC := '0';
    signal dbg_a : STD_LOGIC := '0';
    signal dbg_b : STD_LOGIC := '0';
    signal led_a : STD_LOGIC_VECTOR (7 downto 0);
    signal led_b : STD_LOGIC_VECTOR (7 downto 0);
    signal led_c : STD_LOGIC_VECTOR (7 downto 0);
    signal led_d : STD_LOGIC_VECTOR (7 downto 0);
    signal wire  : STD_LOGIC;
    signal wire2 : STD_LOGIC;
    signal cut   : boolean := false;
    signal done  : boolean := false;

    signal line_bad : boolean := false;
    signal pair_bad : boolean := false;

    function is_wait(v : STD_LOGIC_VECTOR (7 downto 0)) return boolean is
    begin
        return v = WAIT1 or v = WAIT2;
    end function;
begin
    wire  <= '0' when cut else 'H';
    wire2 <= 'H';

    -- d 晚 25 位元才開始: 同時 reset 的兩個主機框會完全重疊、彼此都收不到,
    -- 測不出誤連; 真的兩塊板子也不可能剛好同步
    RST_D <= transport RST after CLK_PERIOD * (LBIT * 25);

    uut_a: link_top
        generic map ( CLK_FREQ => FREQ, LINK_BIT => LBIT )
        port map ( CLK => CLK, RST => RST, role => '1', dbg_sw => dbg_a, btn_d => btn_a, led => led_a, link => wire );
    uut_b: link_top
        generic map ( CLK_FREQ => FREQ, LINK_BIT => LBIT )
        port map ( CLK => CLK, RST => RST, role => '0', dbg_sw => dbg_b, btn_d => btn_b, led => led_b, link => wire );

    uut_c: link_top
        generic map ( CLK_FREQ => FREQ, LINK_BIT => LBIT )
        port map ( CLK => CLK, RST => RST, role => '1', dbg_sw => '0', btn_d => '0', led => led_c, link => wire2 );
    uut_d: link_top
        generic map ( CLK_FREQ => FREQ, LINK_BIT => LBIT )
        port map ( CLK => CLK, RST => RST_D, role => '1', dbg_sw => '0', btn_d => '0', led => led_d, link => wire2 );

    -- done 後停掉時脈, 事件佇列清空模擬才會自己結束
    clk_process: process
        begin
            if done then
                wait;
            end if;
            CLK <= '0';
            wait for CLK_PERIOD / 2;
            CLK <= '1';
            wait for CLK_PERIOD / 2;
        end process;

    -- 強 '1' 代表有一端推高, 真的板子上和另一端拉低撞在一起就是短路
    line_mon: process(wire, wire2)
        begin
            if now > 0 ns and (wire = '1' or wire = 'X' or wire = 'U' or
                               wire2 = '1' or wire2 = 'X' or wire2 = 'U') then
                line_bad <= true;
            end if;
        end process;

    pair_mon: process
        begin
            wait for SAMP;
            loop
                if not (is_wait(led_c) and is_wait(led_d)) then
                    pair_bad <= true;
                end if;
                wait on led_c, led_d, done;
                exit when done;
            end loop;
            wait;
        end process;

    stim_process: process
        variable errors : integer := 0;

        -- 放開也要撐過 2 次取樣, 不然下一次按下會被當成沒放開
        procedure press(signal b : out STD_LOGIC) is
        begin
            b <= '1';
            wait for SAMP * 3;
            b <= '0';
            wait for SAMP * 3;
        end procedure;

        procedure expect(signal s : in STD_LOGIC_VECTOR (7 downto 0);
                         v : STD_LOGIC_VECTOR (7 downto 0); timeout : time; msg : string) is
        begin
            if s /= v then
                wait until s = v for timeout;
            end if;
            if s /= v then
                report msg severity error;
                errors := errors + 1;
            end if;
        end procedure;

        procedure check(ok : boolean; msg : string) is
        begin
            if not ok then
                report msg severity error;
                errors := errors + 1;
            end if;
        end procedure;
    begin
        RST <= '0';
        wait for CLK_PERIOD * 5;
        RST <= '1';

        -- 開機: 連上後主機發球, 球在主機 LD0 閃, 從機全暗
        expect(led_a, "00000001", SHOW, "link up: ball not at master LD0");
        wait for FRAME_T * 3;
        check(led_b = "00000000", "link up: slave LEDs are not blank");

        -- 第 1 球: 主機發球, 球跑過主機 8 格再進從機, 從機在自己的 LD0 擊回, 主機漏接 -> 從機 1 分
        press(btn_a);
        expect(led_a, "10000000", STEP0 * 9, "rally 1: ball did not reach master LD7");
        expect(led_b, "10000000", STEP0 * 2, "rally 1: ball did not cross to slave LD7");
        check(led_a = "00000000", "rally 1: ball shown on both boards at once");
        expect(led_b, "00000001", STEP0 * 8, "rally 1: ball did not reach slave LD0");
        wait for STEP0 / 4;
        press(btn_b);
        expect(led_b, "00000010", STEP0 * 2, "rally 1: slave hit did not send the ball back");
        expect(led_a, "10000000", STEP0 * 8, "rally 1: ball did not come back to master LD7");
        expect(led_a, "00000001", STEP0 * 8, "rally 1: ball did not reach master LD0");
        expect(led_a, "10000000", STEP0 * 2, "rally 1: master miss did not show 0:1 on master");
        expect(led_b, "00000001", FRAME_T * 3, "rally 1: slave does not show its own point at LD0");

        -- 第 2 球: 得分的從機發球, 主機按不能發; 從機發球後主機太早按 -> 0:2
        expect(led_a, "00000000", SHOW * 2, "rally 2: score display did not end");
        check(led_b = "00000001" or led_b = "00000000", "rally 2: slave (scorer) is not serving");
        press(btn_a);
        wait for STEP0 * 2;
        check(led_a = "00000000" and (led_b = "00000001" or led_b = "00000000"),
              "rally 2: master BTND served for the slave");
        press(btn_b);
        expect(led_b, "00000100", STEP0 * 3, "rally 2: slave serve did not move the ball");
        press(btn_a);
        expect(led_a, "11000000", STEP0, "rally 2: early press did not give the slave a point");
        expect(led_b, "00000011", FRAME_T * 3, "rally 2: slave does not show 2 own points");

        -- 第 3 球: 球在主機這邊時斷線 -> 兩塊都顯示等待圖樣, 遊戲凍結; 接回後球還在主機半邊
        expect(led_a, "00000000", SHOW * 2, "rally 3: score display did not end");
        press(btn_b);
        expect(led_a, "00100000", STEP0 * 12, "rally 3: ball did not reach master LD5");
        cut <= true;
        wait for TIMEOUT * 2;
        check(is_wait(led_a) and is_wait(led_b), "cut: boards do not show the wait pattern");
        -- 這段時間夠球走完剩下的格數再漏接, 沒凍結的話接回來會看到比分
        wait for STEP0 * 12;
        check(is_wait(led_a) and is_wait(led_b), "cut: boards left the wait pattern while cut");
        cut <= false;
        if is_wait(led_a) then
            wait until not is_wait(led_a) for TIMEOUT;
        end if;
        check(led_a = "00100000" or led_a = "00010000" or led_a = "00001000" or
              led_a = "00000100" or led_a = "00000010",
              "reconnect: game did not resume where it froze");
        expect(led_a, "00000001", STEP0 * 8, "rally 3: ball did not reach master LD0 after reconnect");
        wait for STEP0 / 4;
        press(btn_a);
        expect(led_b, "00000001", STEP0 * 20, "rally 3: master hit did not reach slave LD0");
        expect(led_a, "11000001", STEP0 * 2, "rally 3: slave miss did not show 1:2 on master");
        expect(led_b, "10000011", FRAME_T * 3, "rally 3: slave does not show 1:2 mirrored");

        -- 第 4 ~ 6 球: 主機連續發球, 從機太早按 -> 主機連得到 4 分
        for i in 2 to 4 loop
            expect(led_a, "00000001", SHOW * 2, "master (scorer) is not serving");
            press(btn_a);
            expect(led_a, "00001000", STEP0 * 5, "ball did not reach master LD3");
            if i = 2 then
                -- 球飛離主機時主機亂按不算犯規
                press(btn_a);
                check(led_a /= "11000011", "pressing BTND while the ball moves away scored a point");
            end if;
            press(btn_b);
            case i is
                when 2 =>
                    expect(led_a, "11000011", STEP0, "score is not 2:2 on master");
                    expect(led_b, "11000011", FRAME_T * 3, "score is not 2:2 on slave");
                when 3 =>
                    expect(led_a, "11000111", STEP0, "score is not 3:2 on master");
                    expect(led_b, "11100011", FRAME_T * 3, "score is not 3:2 on slave");
                when others =>
                    expect(led_a, "11001111", STEP0, "score is not 4:2 on master");
                    expect(led_b, "11110011", FRAME_T * 3, "score is not 4:2 on slave");
            end case;
        end loop;

        -- 結束: 贏家 (主機) 的 4 顆在兩塊板子上都閃, 從機的 2 分常亮
        wait for SHOW + STEP0;
        expect(led_a, "11000000", SHOW, "game over: master half never blinks off on master");
        expect(led_a, "11001111", SHOW, "game over: master half never blinks on on master");
        expect(led_b, "00000011", SHOW, "game over: master half never blinks off on slave");
        expect(led_b, "11110011", SHOW, "game over: master half never blinks on on slave");

        -- 輸家 (從機) 按不能開新局
        press(btn_b);
        check(led_a = "11000000" or led_a = "11001111", "game over: loser's BTND left the game-over state");

        -- 贏家 (主機) 按 BTND 開新局: 清分, 贏家先發
        press(btn_a);
        wait for SAMP;
        expect(led_a, "00000001", SHOW, "new game: winner (master) is not serving");
        wait for FRAME_T * 3;
        check(led_b = "00000000", "new game: scores were not cleared on the slave");
        wait for SHOW;
        check(led_a = "00000001" or led_a = "00000000", "new game: serve state left without a press");

        -- 偵錯模式: 連上時兩塊都該看到 已連線 / 有送 / 收到有效框 / 對方拉線,
        -- 只有主機的 LD7 亮; 線平常是上拉的高電位, 一框只佔 1 ms 的 36%
        dbg_a <= '1';
        dbg_b <= '1';
        wait for FRAME_T * 5;
        check(led_a(7 downto 6) = "11" and led_a(4 downto 0) = "11111",
              "debug: master does not show a healthy link");
        check(led_b(7 downto 6) = "01" and led_b(4 downto 0) = "11111",
              "debug: slave does not show a healthy link");
        dbg_a <= '0';
        dbg_b <= '0';
        wait for FRAME_T;
        check(led_a = "00000001" or led_a = "00000000", "debug off: master did not return to the game display");

        check(not line_bad, "a strong '1' / 'X' appeared on the link wire");
        check(not pair_bad, "two masters left the wait pattern (false link)");

        if errors = 0 then
            report "link_pingpong_tb PASS" severity note;
        else
            report "link_pingpong_tb FAIL: " & integer'image(errors) & " error(s)" severity error;
        end if;
        done <= true;
        wait;
    end process;
end Behavioral;
