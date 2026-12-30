----------------------------------------------------------------------------------
-- Module Name: duel_draw - Behavioral
-- Description: 對戰畫面 (1024x768), 由 ../Fruit_Merge_I2C/fm_draw.vhd 改寫, 4 級管線不變: 輸入 x, y 之後第 4 拍輸出 rgb
--   版面: 中間是自己的箱子; 左邊等級表、對手面板 (分數、顆數、最高等級、狀態) 和排隊中的垃圾 (INCOMING);
--         右邊 NEXT / SCORE / 連線統計; 最下面是 I2C 波形
--   文字: 小寫字母和 [ ] { } | ~ 是變數, 由 duel_core 的 dyn / dyn2 給 (見那邊的對照)
--   msg: 箱子中間的訊息框, 0 = 不顯示 (編號見 duel_core)
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;
use work.duel_pkg.all;

entity duel_draw is
    Port ( CLK       : in  STD_LOGIC;
           RST       : in  STD_LOGIC;
           x         : in  unsigned (10 downto 0);
           y         : in  unsigned (10 downto 0);
           spans     : in  span_arr (0 to NCIRC - 1);
           wave_addr : out unsigned (9 downto 0);
           wave_q    : in  STD_LOGIC_VECTOR (5 downto 0);
           wave_len  : in  unsigned (10 downto 0);
           cap_lost  : in  STD_LOGIC;
           lab_n     : in  unsigned (3 downto 0);
           lab_pos   : in  u10_arr (0 to NLAB - 1);
           lab_val   : in  b8_arr (0 to NLAB - 1);
           lab_addr  : in  STD_LOGIC_VECTOR (NLAB - 1 downto 0);
           lab_nack  : in  STD_LOGIC_VECTOR (NLAB - 1 downto 0);
           cursor_x  : in  unsigned (9 downto 0);
           can_drop  : in  STD_LOGIC;
           msg       : in  integer range 0 to 7;
           warn      : in  STD_LOGIC;
           best_lv   : in  unsigned (3 downto 0);
           linked    : in  STD_LOGIC;
           hear      : in  STD_LOGIC;
           op_state  : in  STD_LOGIC_VECTOR (2 downto 0);
           op_warn   : in  STD_LOGIC;
           pend_on   : in  STD_LOGIC;
           sw        : in  STD_LOGIC_VECTOR (5 downto 0);
           blink     : in  STD_LOGIC;
           dyn       : in  STD_LOGIC_VECTOR (103 downto 0);
           dyn2      : in  STD_LOGIC_VECTOR (31 downto 0);
           rgb       : out STD_LOGIC_VECTOR (11 downto 0));
end duel_draw;

architecture Behavioral of duel_draw is
    ---------------------------------------------------------------- 版面
    constant BAND_T  : integer := 604;                             -- 波形帶
    constant BAND_B  : integer := 672;
    constant SCL_HI  : integer := 612;
    constant SCL_LO  : integer := 630;
    constant SDA_HI  : integer := 644;
    constant SDA_LO  : integer := 662;
    constant ANN_ROW : integer := 84;                              -- byte 標籤 (L1 第 84 列, y 672..679)
    constant LAD_X   : integer := 48;                              -- 等級表的圓心 x
    constant LAD_Y0  : integer := 116;                             -- 第 0 格上緣; 每格 32, 圓心在格子中間

    constant C_BG    : STD_LOGIC_VECTOR (11 downto 0) := x"113";
    constant C_BOX   : STD_LOGIC_VECTOR (11 downto 0) := x"224";
    constant C_WALL  : STD_LOGIC_VECTOR (11 downto 0) := x"9AB";
    constant C_BAND  : STD_LOGIC_VECTOR (11 downto 0) := x"012";
    constant C_SCL   : STD_LOGIC_VECTOR (11 downto 0) := x"FF4";
    constant C_SDA   : STD_LOGIC_VECTOR (11 downto 0) := x"4EF";
    constant C_LOST  : STD_LOGIC_VECTOR (11 downto 0) := x"F2F";

    -- tag 底色 (暗) / 圖例和標籤文字 (亮), index = TG_*
    constant TINT : rgb_arr (0 to 7) := (x"012", x"444", x"226", x"424", x"141", x"611", x"431", x"012");
    constant TAGC : rgb_arr (0 to 7) := (x"888", x"FFF", x"79F", x"C7F", x"6F6", x"F66", x"FB5", x"888");

    function make_dim return rgb_arr is
        variable a : rgb_arr (0 to NLV - 1);
    begin
        for k in 0 to NLV - 1 loop
            a(k) := dim(FRUIT_C(k));
        end loop;
        return a;
    end function;

    function make_lit return rgb_arr is
        variable a : rgb_arr (0 to NLV - 1);
    begin
        for k in 0 to NLV - 1 loop
            a(k) := lit(FRUIT_C(k));
        end loop;
        return a;
    end function;

    constant DIM_C : rgb_arr (0 to NLV - 1) := make_dim;
    constant LIT_C : rgb_arr (0 to NLV - 1) := make_lit;

    ---------------------------------------------------------------- 文字
    -- s 放在第 c0 格開始; 不在範圍內就是空白
    function pick(s : string; c0, col : integer) return character is
    begin
        if col >= c0 and col < c0 + s'length then
            return s(col - c0 + s'low);
        end if;
        return ' ';
    end function;

    type str_list is array (0 to NLV - 1) of string (1 to 6);
    constant LADDER : str_list := ("L0  +1", "L1  +3", "L2  +6", "L3 +10", "L4 +15",
                                   "L5 +21", "L6 +28", "L7 +36", "L8 +45", "L9+100");

    -- 小字 (8x8 格, 128 x 96 格)
    -- 左邊: 第 0..18 欄等級表 (下面是開關說明), 第 19..37 欄對手面板; 右邊欄從第 93 欄開始
    function l1_text(row, col : integer; role, solo, link, hear, op_warn, lost, hold : STD_LOGIC;
                     op : STD_LOGIC_VECTOR (2 downto 0)) return character is
    begin
        if row >= 12 and row <= 72 and col < 19 then
            case row is
                when 12 => return pick("LEVELS", 2, col);
                when 16 | 20 | 24 | 28 | 32 | 36 | 40 | 44 | 48 | 52 =>
                    return pick(LADDER((row - 16) / 4), 9, col);
                when 56 => return pick("SW0 PLAYER 2", 2, col);
                when 58 => return pick("SW1 LOST ONLY", 2, col);
                when 60 => return pick("SW2 COLLIDE", 2, col);
                when 62 => return pick("SW3 SOLO", 2, col);
                when 64 => return pick("SW4 LED STATUS", 2, col);
                when 66 => return pick("SW5 HOLD WAVE", 2, col);
                when others => return ' ';
            end case;
        end if;
        if row >= 12 and row <= 72 and col < 38 then
            case row is
                when 20 => return pick("FRUITS  {}/24", 22, col);
                when 22 => return pick("BEST    L|", 22, col);
                when 24 =>
                    if link = '0' then
                        return pick("OFFLINE", 22, col);
                    end if;
                    case op is
                        when G_READY => return pick("READY", 22, col);
                        when G_PLAY  =>
                            if op_warn = '1' then
                                return pick("IN DANGER", 22, col);
                            end if;
                            return pick("PLAYING", 22, col);
                        when G_LOSE  => return pick("LOST", 22, col);
                        when G_WIN   => return pick("WON", 22, col);
                        when others  => return pick("NOT READY", 22, col);
                    end case;
                when 26 =>
                    if role = '0' then
                        return pick("READ FROM 43", 22, col);
                    end if;
                    return pick("READ FROM 42", 22, col);
                when 56 => return pick("L R  MOVE", 22, col);
                when 58 => return pick("C    DROP", 22, col);
                when 60 => return pick("U    READY", 22, col);
                when others => return ' ';
            end case;
        end if;
        case row is
            when 34 =>
                if role = '0' then
                    return pick("YOU ARE P1   SLAVE 42", 93, col);
                end if;
                return pick("YOU ARE P2   SLAVE 43", 93, col);
            when 36 => return pick("BEST LEVEL  L~", 93, col);
            when 40 => return pick("I2C TRAFFIC", 93, col);
            when 42 => return pick("RIVAL ACKED   klmn", 93, col);
            when 44 => return pick("RIVAL WROTE   opqr", 93, col);
            when 46 => return pick("ARB LOST      stuv", 93, col);
            when 48 => return pick("NACK          wxyz", 93, col);
            when 52 =>
                if solo = '1' then
                    return pick("SOLO PRACTICE", 93, col);
                elsif link = '1' then
                    return pick("LINK OK", 93, col);
                elsif hear = '1' then
                    return pick("RIVAL DOES NOT ACK", 93, col);
                end if;
                return pick("RIVAL NOT HEARD", 93, col);
            when 54 =>
                if solo = '0' and link = '0' then
                    return pick("CHECK GND SCL SDA AND SW0", 93, col);
                end if;
                return ' ';
            when 74 =>
                if col < 64 then
                    return pick("I2C BUS  SCL = JA2-19 / JA1   SDA = JA2-21 / JA3", 1, col);
                end if;
                return pick("42W = P2 TO P1   43W = P1 TO P2", 66, col);
            when 77 => return pick("SCL", 0, col);
            when 81 => return pick("SDA", 0, col);
            when 86 =>
                if hold = '1' and col >= 100 then
                    return pick("HOLD", 110, col);
                end if;
                return pick("S/P  ADDR  R/W  ACK  NACK  DATA  LOST   ONE CAPTURE PER FRAME", 1, col);
            when 88 =>
                if lost = '1' then
                    return pick("BOTH BOARDS STARTED TOGETHER - THIS ONE LET GO AT THE PINK LINE AND RETRIES", 1, col);
                end if;
                return pick("THIS BOARD LOST NO ARBITRATION IN THIS CAPTURE", 1, col);
            when 90 => return pick("1 PX = 0.62 US   1 BIT = 16 PX   ABOUT 100 KHZ", 1, col);
            when others => return ' ';
        end case;
    end function;

    -- 大字 (16x16 格, 64 x 48 格); 第 10..18 欄 = 對手面板, 第 24..39 欄 = 訊息框
    type msg_list is array (0 to 7) of string (1 to 14);
    constant MSG_1 : msg_list := ("              ", "   PRESS U    ", "    READY     ", "   NO RIVAL   ",
                                  "  LINK LOST   ", "   YOU LOSE   ", "   YOU WIN    ", "     DRAW     ");
    constant MSG_2 : msg_list := ("              ", " TO GET READY ", "WAIT FOR RIVAL", " CHECK WIRES  ",
                                  "    PAUSED    ", "   PRESS U    ", "   PRESS U    ", "   PRESS U    ");

    function l2_text(row, col, m : integer; pend_on : STD_LOGIC) return character is
    begin
        if row >= 6 and row <= 20 and col < 19 then
            case row is
                when 6  => return pick("RIVAL", 11, col);
                when 8  => return pick("fghij", 11, col);
                when 16 =>
                    if pend_on = '1' then
                        return pick("INCOMING", 10, col);
                    end if;
                    return ' ';
                when 18 =>
                    if pend_on = '1' then
                        return pick("[]", 13, col);
                    end if;
                    return ' ';
                when others => return ' ';
            end case;
        end if;
        case row is
            when 1 =>
                if col < 40 then
                    return pick("FRUIT DUEL", 2, col);
                end if;
                return pick("I2C  2 BOARDS", 46, col);
            when 6  => return pick("NEXT", 52, col);
            when 13 => return pick("SCORE", 51, col);
            when 15 => return pick("abcde", 51, col);
            when 18 => return pick(MSG_1(m), 25, col);
            when 20 => return pick(MSG_2(m), 25, col);
            when others => return ' ';
        end case;
    end function;

    -- 小寫 = 變數: 'a' 是 dyn 最高的 nibble (103..100), 'z' 是最低的; 多位數照字母順序由高位寫到低位
    -- dyn2 的符號: 第 k 個 = 第 7 - k 個 nibble
    constant SYM2 : string (1 to 8) := "[]{}|~^`";

    function to_code(c : character; d : STD_LOGIC_VECTOR (103 downto 0);
                     d2 : STD_LOGIC_VECTOR (31 downto 0)) return integer is
        variable i : integer;
    begin
        if c >= 'a' and c <= 'z' then
            i := 25 - (character'pos(c) - character'pos('a'));
            return to_integer(unsigned(d(4 * i + 3 downto 4 * i)));
        end if;
        for k in SYM2'range loop
            if c = SYM2(k) then
                i := 8 - k;
                return to_integer(unsigned(d2(4 * i + 3 downto 4 * i)));
            end if;
        end loop;
        return char_code(c);
    end function;

    function hex_code(v : unsigned (3 downto 0)) return integer is
    begin
        return to_integer(v);                                      -- 字碼 0..15 剛好是 0..9, A..F
    end function;

    ---------------------------------------------------------------- 訊號
    signal x1, y1, x2, y2           : unsigned (10 downto 0);
    signal row1, col1               : integer range 0 to 127;
    signal row2, col2               : integer range 0 to 63;

    -- 第 1 拍
    signal hit1, rim1, shn1         : STD_LOGIC_VECTOR (NCIRC - 1 downto 0);
    signal ch1, ch2                 : character;
    signal ann_code                 : integer range 0 to 63;
    signal ann_on                   : STD_LOGIC;
    signal ann_col                  : STD_LOGIC_VECTOR (11 downto 0);
    signal code1_n, code2_n         : integer range 0 to 63;
    signal code1, code2             : integer range 0 to 63;
    signal tcol1_n, tcol2_n         : STD_LOGIC_VECTOR (11 downto 0);
    signal tcol1, tcol2             : STD_LOGIC_VECTOR (11 downto 0);
    signal tcol1_2, tcol2_2         : STD_LOGIC_VECTOR (11 downto 0);
    signal tcol1_3, tcol2_3         : STD_LOGIC_VECTOR (11 downto 0);
    signal gx1, gy1                 : unsigned (2 downto 0);
    signal gx2, gy2                 : unsigned (2 downto 0);
    signal gx1_2, gx2_2             : unsigned (2 downto 0);
    signal wq_prev                  : STD_LOGIC_VECTOR (5 downto 0);
    signal lad_dx, lad_dy           : signed (11 downto 0);
    signal lad_k, lad_kt            : integer range 0 to 15;

    -- 第 2 拍
    signal sel_any, sel_rim, sel_sh : STD_LOGIC;
    signal sel_lv                   : integer range 0 to NLV - 1;
    signal grow1, grow2             : unsigned (4 downto 0);
    signal f_box, f_wall, f_line    : STD_LOGIC;
    signal f_guide, f_band, f_obox  : STD_LOGIC;
    signal f_lad, f_lad_rim         : STD_LOGIC;
    signal f_lad_k                  : integer range 0 to 15;
    signal w_in, w_scl, w_sda       : STD_LOGIC;
    signal w_lost                   : STD_LOGIC;
    signal w_tag                    : integer range 0 to 7;

    -- 第 3 拍
    signal circ3                    : STD_LOGIC;
    signal ccol3                    : STD_LOGIC_VECTOR (11 downto 0);
    signal t1_3, t2_3               : STD_LOGIC;
    signal stat3                    : STD_LOGIC_VECTOR (10 downto 0);   -- 第 2 拍的旗標延遲一拍
    signal lad_col3                 : STD_LOGIC_VECTOR (11 downto 0);
    signal tint3                    : STD_LOGIC_VECTOR (11 downto 0);
    signal rgb_n                    : STD_LOGIC_VECTOR (11 downto 0);
    signal rgb_r                    : STD_LOGIC_VECTOR (11 downto 0);
begin
    ---------------------------------------------------------------- 座標管線
    xy1: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                x1 <= x;
            end if;
        end process;

    yy1: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                y1 <= y;
            end if;
        end process;

    xy2: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                x2 <= x1;
            end if;
        end process;

    yy2: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                y2 <= y1;
            end if;
        end process;

    row1 <= to_integer(y(9 downto 3));
    col1 <= to_integer(x(9 downto 3));
    row2 <= to_integer(y(9 downto 4));
    col2 <= to_integer(x(9 downto 4));

    ---------------------------------------------------------------- 第 1 拍: 圓的區間
    hits: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                for k in 0 to NCIRC - 1 loop
                    if spans(k)(SP_ON) = '1' and
                       x >= unsigned(spans(k)(SP_X0 + 10 downto SP_X0)) and
                       x <= unsigned(spans(k)(SP_X1 + 10 downto SP_X1)) then
                        hit1(k) <= '1';
                    else
                        hit1(k) <= '0';
                    end if;
                end loop;
            end if;
        end process;

    rims: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                for k in 0 to NCIRC - 1 loop
                    if spans(k)(SP_RIM) = '1' or
                       x < unsigned(spans(k)(SP_X0R + 10 downto SP_X0R)) or
                       x > unsigned(spans(k)(SP_X1R + 10 downto SP_X1R)) then
                        rim1(k) <= '1';
                    else
                        rim1(k) <= '0';
                    end if;
                end loop;
            end if;
        end process;

    shines: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                for k in 0 to NCIRC - 1 loop
                    if spans(k)(SP_SHON) = '1' and
                       x >= unsigned(spans(k)(SP_SH0 + 10 downto SP_SH0)) and
                       x <= unsigned(spans(k)(SP_SH1 + 10 downto SP_SH1)) then
                        shn1(k) <= '1';
                    else
                        shn1(k) <= '0';
                    end if;
                end loop;
            end if;
        end process;

    ---------------------------------------------------------------- 第 1 拍: 字元
    ch1 <= l1_text(row1, col1, sw(0), sw(3), linked, hear, op_warn, cap_lost, sw(5), op_state);
    ch2 <= l2_text(row2, col2, msg, pend_on);

    -- byte 標籤: 位址 byte 顯示「7 bit 位址 hex + W/R」, 資料 byte 顯示 hex; 沒有 ACK 再加 N
    ann_gen: process(row1, col1, lab_n, lab_pos, lab_val, lab_addr, lab_nack)
        variable off : integer;
        variable v   : unsigned (7 downto 0);
        begin
            ann_on   <= '0';
            ann_code <= CH_SPACE;
            ann_col  <= TAGC(TG_DATA);
            for k in 0 to NLAB - 1 loop
                off := col1 - to_integer(shift_right(resize(lab_pos(k), 11) + WAVE_X, 3));
                v   := unsigned(lab_val(k));
                if row1 = ANN_ROW and k < to_integer(lab_n) and off >= 0 and off <= 3 then
                    ann_on <= '1';
                    if lab_addr(k) = '1' then
                        ann_col <= TAGC(TG_ADDR);
                        case off is
                            when 0      => ann_code <= hex_code('0' & v(7 downto 5));
                            when 1      => ann_code <= hex_code(v(4 downto 1));
                            when 2      =>
                                if v(0) = '1' then
                                    ann_code <= char_code('R');
                                else
                                    ann_code <= char_code('W');
                                end if;
                            when others =>
                                if lab_nack(k) = '1' then
                                    ann_code <= char_code('N');
                                end if;
                        end case;
                    else
                        ann_col <= TAGC(TG_DATA);
                        case off is
                            when 0 => ann_code <= hex_code(v(7 downto 4));
                            when 1 => ann_code <= hex_code(v(3 downto 0));
                            when 2 =>
                                if lab_nack(k) = '1' then
                                    ann_code <= char_code('N');
                                end if;
                            when others => null;
                        end case;
                    end if;
                    if lab_nack(k) = '1' then
                        ann_col <= TAGC(TG_NACK);
                    end if;
                end if;
            end loop;
        end process;

    code1_n <= ann_code when ann_on = '1' else to_code(ch1, dyn, dyn2);
    code2_n <= to_code(ch2, dyn, dyn2);

    -- 小字的顏色: 依列 (有些依欄) 決定
    tcol1_n <= ann_col                                   when ann_on = '1' else
               FRUIT_C(lad_kt mod NLV)                   when row1 >= 16 and row1 <= 52 and col1 < 19 and
                                                              lad_kt <= to_integer(best_lv) else
               x"666"                                    when row1 >= 16 and row1 <= 52 and col1 < 19 else
               x"8CF"                                    when row1 = 12 or row1 = 34 or row1 = 36 or row1 = 74 else
               x"F44"                                    when row1 = 24 and col1 < 40 and (linked = '0' or op_warn = '1') else
               x"888"                                    when row1 = 26 and col1 < 40 else
               x"FD6"                                    when row1 = 40 else
               x"6F6"                                    when row1 = 56 and sw(0) = '1' and col1 < 19 else
               x"6F6"                                    when row1 = 58 and sw(1) = '1' and col1 < 19 else
               x"6F6"                                    when row1 = 60 and sw(2) = '1' and col1 < 19 else
               x"6F6"                                    when row1 = 62 and sw(3) = '1' and col1 < 19 else
               x"6F6"                                    when row1 = 64 and sw(4) = '1' and col1 < 19 else
               x"6F6"                                    when row1 = 66 and sw(5) = '1' and col1 < 19 else
               x"777"                                    when row1 >= 56 and row1 <= 66 and col1 < 19 else
               x"6F6"                                    when row1 = 52 and (linked = '1' or sw(3) = '1') else
               x"F44"                                    when row1 = 52 or row1 = 54 else
               C_SCL                                     when row1 = 77 else
               C_SDA                                     when row1 = 81 else
               TAGC(TG_SP)                               when row1 = 86 and col1 < 5 else
               TAGC(TG_ADDR)                             when row1 = 86 and col1 < 11 else
               TAGC(TG_RW)                               when row1 = 86 and col1 < 16 else
               TAGC(TG_ACK)                              when row1 = 86 and col1 < 21 else
               TAGC(TG_NACK)                             when row1 = 86 and col1 < 27 else
               TAGC(TG_DATA)                             when row1 = 86 and col1 < 33 else
               C_LOST                                    when row1 = 86 and col1 < 39 else
               x"FF6"                                    when row1 = 86 and col1 >= 100 else
               C_LOST                                    when row1 = 88 and cap_lost = '1' else
               x"777"                                    when row1 = 88 or row1 = 90 else
               x"DDD";

    tcol2_n <= x"FD6" when row2 = 1 else
               x"F44" when row2 >= 16 and col2 < 19 else
               x"FF6" when row2 = 15 or row2 = 8 else
               x"6F6" when row2 = 18 and msg = 6 else
               x"F44" when row2 = 18 and (msg = 3 or msg = 4 or msg = 5) else
               x"FFF";

    -- 等級表: 第 lad_k 格, 圓心 (48, 132 + 32k); dx、dy 小於 16 才可能在圓裡
    -- lad_kt 給文字顏色 (第 0 拍的 y); lad_k / dx / dy 給畫圓 (第 1 拍的 x1, y1, 和其他固定圖形同一拍)
    lad_kt <= to_integer(shift_right(y - LAD_Y0, 5)) when y >= LAD_Y0 and y < LAD_Y0 + 32 * NLV else 15;
    lad_k  <= to_integer(shift_right(y1 - LAD_Y0, 5)) when y1 >= LAD_Y0 and y1 < LAD_Y0 + 32 * NLV else 15;
    lad_dx <= signed(resize(x1, 12)) - LAD_X;
    lad_dy <= signed(resize((y1 - LAD_Y0) and to_unsigned(31, 11), 12)) - 16;

    code1_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                code1 <= code1_n;
            end if;
        end process;

    code2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                code2 <= code2_n;
            end if;
        end process;

    tcol1_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                tcol1 <= tcol1_n;
            end if;
        end process;

    tcol2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                tcol2 <= tcol2_n;
            end if;
        end process;

    -- 字元格裡的位置: L1 每點 1 像素, L2 每點 2x2 像素
    gx1_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                gx1 <= x(2 downto 0);
            end if;
        end process;

    gy1_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                gy1 <= y(2 downto 0);
            end if;
        end process;

    gx2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                gx2 <= x(3 downto 1);
            end if;
        end process;

    gy2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                gy2 <= y(3 downto 1);
            end if;
        end process;

    -- 波形記憶體: 這一拍給位址, 下一拍 (第 1 拍) 拿到資料
    wave_addr <= resize(x - WAVE_X, 10);

    wprev_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                wq_prev <= wave_q;
            end if;
        end process;

    ---------------------------------------------------------------- 第 2 拍
    -- 最上面的圓 = index 最小的; 從大往小掃, 最後留下的就是最小的
    sel_gen: process(CLK)
        variable any_v, rim_v, sh_v : STD_LOGIC;
        variable lv_v               : integer range 0 to NLV - 1;
        begin
            if CLK'event and CLK = '1' then
                any_v := '0';
                rim_v := '0';
                sh_v  := '0';
                lv_v  := 0;
                for k in NCIRC - 1 downto 0 loop
                    if hit1(k) = '1' then
                        any_v := '1';
                        rim_v := rim1(k);
                        sh_v  := shn1(k);
                        lv_v  := to_integer(unsigned(spans(k)(SP_LV + 3 downto SP_LV))) mod NLV;
                    end if;
                end loop;
                sel_any <= any_v;
                sel_rim <= rim_v;
                sel_sh  <= sh_v;
                sel_lv  <= lv_v;
            end if;
        end process;

    grow1_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if gy1 < 7 then
                    grow1 <= to_unsigned(FONT(code1)(to_integer(gy1)), 5);
                else
                    grow1 <= (others => '0');
                end if;
            end if;
        end process;

    grow2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if gy2 < 7 then
                    grow2 <= to_unsigned(FONT(code2)(to_integer(gy2)), 5);
                else
                    grow2 <= (others => '0');
                end if;
            end if;
        end process;

    gx1_2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                gx1_2 <= gx1;
            end if;
        end process;

    gx2_2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                gx2_2 <= gx2;
            end if;
        end process;

    tcol1_2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                tcol1_2 <= tcol1;
            end if;
        end process;

    tcol2_2_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                tcol2_2 <= tcol2;
            end if;
        end process;

    -- 固定圖形 (用第 1 拍的 x1, y1)
    box_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if x1 >= BOX_L and x1 < BOX_R and y1 >= BOX_T and y1 < BOX_F then
                    f_box <= '1';
                else
                    f_box <= '0';
                end if;
            end if;
        end process;

    wall_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if (((x1 >= BOX_L - WALL and x1 < BOX_L) or (x1 >= BOX_R and x1 < BOX_R + WALL)) and
                    y1 >= BOX_T - WALL and y1 < BOX_F + WALL) or
                   (y1 >= BOX_F and y1 < BOX_F + WALL and x1 >= BOX_L - WALL and x1 < BOX_R + WALL) then
                    f_wall <= '1';
                else
                    f_wall <= '0';
                end if;
            end if;
        end process;

    -- 警戒線: 虛線 (每 8 像素亮一段)
    line_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if y1 >= LINE_Y and y1 < LINE_Y + 2 and x1 >= BOX_L and x1 < BOX_R and x1(3) = '0' then
                    f_line <= '1';
                else
                    f_line <= '0';
                end if;
            end if;
        end process;

    -- 導引線: 從游標往下的點線, 可以放的時候才畫
    guide_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if can_drop = '1' and x1 = resize(cursor_x, 11) and y1 >= BOX_T and y1 < BOX_F and y1(2) = '0' then
                    f_guide <= '1';
                else
                    f_guide <= '0';
                end if;
            end if;
        end process;

    band_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if y1 >= BAND_T and y1 < BAND_B then
                    f_band <= '1';
                else
                    f_band <= '0';
                end if;
            end if;
        end process;

    obox_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if msg /= 0 and x1 >= 384 and x1 < 640 and y1 >= 272 and y1 < 352 then
                    f_obox <= '1';
                else
                    f_obox <= '0';
                end if;
            end if;
        end process;

    -- 等級表: 半徑 12 的小圓 (d^2 <= 144), 外圈 (d^2 > 100) 用暗色
    lad_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if lad_k < NLV and abs(lad_dx) < 13 and
                   lad_dx * lad_dx + lad_dy * lad_dy <= 144 then
                    f_lad <= '1';
                else
                    f_lad <= '0';
                end if;
            end if;
        end process;

    lad_rim_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if lad_dx * lad_dx + lad_dy * lad_dy > 100 then
                    f_lad_rim <= '1';
                else
                    f_lad_rim <= '0';
                end if;
            end if;
        end process;

    lad_k_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                f_lad_k <= lad_k;
            end if;
        end process;

    -- 波形: 第 1 拍拿到這一點 (wave_q) 和前一點 (wq_prev); 值變了就畫垂直的邊
    w_in_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if x1 >= WAVE_X and x1 - WAVE_X < wave_len and y1 >= BAND_T and y1 < BAND_B then
                    w_in <= '1';
                else
                    w_in <= '0';
                end if;
            end if;
        end process;

    w_scl_flag: process(CLK)
        variable lvl, edge : boolean;
        begin
            if CLK'event and CLK = '1' then
                lvl  := (wave_q(0) = '1' and (y1 = SCL_HI or y1 = SCL_HI + 1)) or
                        (wave_q(0) = '0' and (y1 = SCL_LO or y1 = SCL_LO + 1));
                edge := x1 > WAVE_X and wave_q(0) /= wq_prev(0) and y1 >= SCL_HI and y1 <= SCL_LO + 1;
                if x1 >= WAVE_X and x1 - WAVE_X < wave_len and (lvl or edge) then
                    w_scl <= '1';
                else
                    w_scl <= '0';
                end if;
            end if;
        end process;

    w_sda_flag: process(CLK)
        variable lvl, edge : boolean;
        begin
            if CLK'event and CLK = '1' then
                lvl  := (wave_q(1) = '1' and (y1 = SDA_HI or y1 = SDA_HI + 1)) or
                        (wave_q(1) = '0' and (y1 = SDA_LO or y1 = SDA_LO + 1));
                edge := x1 > WAVE_X and wave_q(1) /= wq_prev(1) and y1 >= SDA_HI and y1 <= SDA_LO + 1;
                if x1 >= WAVE_X and x1 - WAVE_X < wave_len and (lvl or edge) then
                    w_sda <= '1';
                else
                    w_sda <= '0';
                end if;
            end if;
        end process;

    w_lost_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if wave_q(5) = '1' or (x1 > WAVE_X and wq_prev(5) = '1') then
                    w_lost <= '1';
                else
                    w_lost <= '0';
                end if;
            end if;
        end process;

    w_tag_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                w_tag <= to_integer(unsigned(wave_q(4 downto 2)));
            end if;
        end process;

    ---------------------------------------------------------------- 第 3 拍
    circ_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                circ3 <= sel_any;
            end if;
        end process;

    ccol_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if sel_rim = '1' then
                    ccol3 <= DIM_C(sel_lv);
                elsif sel_sh = '1' then
                    ccol3 <= LIT_C(sel_lv);
                else
                    ccol3 <= FRUIT_C(sel_lv);
                end if;
            end if;
        end process;

    t1_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if gx1_2 < 5 then
                    t1_3 <= grow1(4 - to_integer(gx1_2));
                else
                    t1_3 <= '0';
                end if;
            end if;
        end process;

    t2_flag: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if gx2_2 < 5 then
                    t2_3 <= grow2(4 - to_integer(gx2_2));
                else
                    t2_3 <= '0';
                end if;
            end if;
        end process;

    tcol1_3_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                tcol1_3 <= tcol1_2;
            end if;
        end process;

    tcol2_3_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                tcol2_3 <= tcol2_2;
            end if;
        end process;

    stat_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                stat3 <= f_box & f_wall & f_line & f_guide & f_band & f_obox & f_lad &
                         w_in & w_scl & w_sda & (w_lost and w_in);
            end if;
        end process;

    lad_col_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if f_lad_rim = '1' then
                    lad_col3 <= DIM_C(f_lad_k mod NLV);
                else
                    lad_col3 <= FRUIT_C(f_lad_k mod NLV);
                end if;
            end if;
        end process;

    tint_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                tint3 <= TINT(w_tag);
            end if;
        end process;

    ---------------------------------------------------------------- 第 4 拍: 疊圖 (越前面越上層)
    -- stat3: 10 box, 9 wall, 8 line, 7 guide, 6 band, 5 obox, 4 lad, 3 w_in, 2 w_scl, 1 w_sda, 0 w_lost
    rgb_n <= tcol2_3              when t2_3 = '1' else
             x"311"               when stat3(5) = '1' else
             tcol1_3              when t1_3 = '1' else
             ccol3                when circ3 = '1' else
             lad_col3             when stat3(4) = '1' else
             x"668"               when stat3(7) = '1' else
             x"F33"               when stat3(8) = '1' and warn = '1' and blink = '1' else
             x"A44"               when stat3(8) = '1' else
             C_WALL               when stat3(9) = '1' else
             C_BOX                when stat3(10) = '1' else
             C_LOST               when stat3(0) = '1' else
             C_SCL                when stat3(2) = '1' else
             C_SDA                when stat3(1) = '1' else
             tint3                when stat3(3) = '1' else
             C_BAND               when stat3(6) = '1' else
             C_BG;

    rgb_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                rgb_r <= rgb_n;
            end if;
        end process;

    rgb <= rgb_r;
end Behavioral;
