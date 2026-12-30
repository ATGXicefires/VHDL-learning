----------------------------------------------------------------------------------
-- Package Name: fm_pkg
-- Description: 合成水果 (Fruit_Merge_I2C) 共用定義: 箱子尺寸、10 個等級的半徑 / 顏色 / 分數、
--   圓的半寬表 (畫圓用)、5x7 字型、I2C 位址與暫存器表
--   物理 (fm_phys)、遊戲規則 (fm_game)、繪圖 (fm_spans / fm_draw) 都從這裡取尺寸, 碰撞和畫面才會一致
--   畫面固定 1024x768 (65 MHz); 物理的位置用 Q4 定點 (1/16 像素), 慢慢滾動時才不會一格一格跳
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

package fm_pkg is
    ---------------------------------------------------------------- I2C
    constant GAME_ADDR  : integer := 16#42#;                       -- 遊戲引擎 slave
    constant SCORE_ADDR : integer := 16#43#;                       -- 記分板 slave
    constant PS_ADDR    : integer := 16#50#;                       -- Zynq PS 的硬體 I2C1 (slave), 不是自己寫的
    constant LED_ADDR   : integer := 16#44#;                       -- LED slave (PS 經 APB -> M4 寫)
    constant REG_BTN    : integer := 16#00#;                       -- 寫: 按鈕 (bit 見下面 B_*)
    constant REG_REMOTE : integer := 16#01#;                       -- 寫: 遠端指令 (PS 的硬體 master 寫), bit 同按鈕
    constant REG_SCORE  : integer := 16#10#;                       -- 讀: 分數高 / 低, 狀態, 等級
    constant REG_ID     : integer := 16#1F#;                       -- 讀: 固定 0xA5, 確認叫對裝置
    constant B_C        : integer := 0;                            -- 放下
    constant B_U        : integer := 1;                            -- 重開
    constant B_D        : integer := 2;
    constant B_L        : integer := 3;
    constant B_R        : integer := 4;

    ---------------------------------------------------------------- 箱子 (像素)
    constant NSLOT   : integer := 24;                              -- 箱子裡最多幾顆
    constant NCIRC   : integer := NSLOT + 2;                       -- 畫圓清單: 箱子裡的 + 游標上的 + NEXT
    constant NLV     : integer := 10;
    constant MAX_LV  : integer := NLV - 1;
    constant BOX_L   : integer := 312;                             -- 內側左緣
    constant BOX_R   : integer := 712;                             -- 內側右緣
    constant BOX_T   : integer := 112;                             -- 箱子上緣 (開口)
    constant BOX_F   : integer := 576;                             -- 底板上緣
    constant WALL    : integer := 8;
    constant LINE_Y  : integer := 160;                             -- 警戒線
    constant DROP_Y  : integer := 76;                              -- 游標上那顆的高度 (也是放下的起點)
    constant NEXT_X  : integer := 864;
    constant NEXT_Y  : integer := 168;

    ---------------------------------------------------------------- 物理 (Q4)
    constant FRAC    : integer := 4;
    constant GRAV    : integer := 6;                               -- 預設重力 0.375 像素 / frame^2 (PS 回 x0 時用)
    constant VMAX    : integer := 160;                             -- 10 像素 / frame
    constant AGE_OK  : integer := 60;                              -- 放下 1 秒後才算警戒線

    type int_arr is array (natural range <>) of integer;
    constant RADIUS : int_arr (0 to NLV - 1) := (12, 16, 21, 27, 34, 42, 51, 61, 72, 84);
    -- 合成一次的分數 = 兩顆的等級 lv 查表; 最大的兩顆合成會一起消失, 給大獎
    constant POINTS : int_arr (0 to NLV - 1) := (1, 3, 6, 10, 15, 21, 28, 36, 45, 100);

    type u4_arr  is array (natural range <>) of unsigned (3 downto 0);
    type u10_arr is array (natural range <>) of unsigned (9 downto 0);
    type u11_arr is array (natural range <>) of unsigned (10 downto 0);
    type s16_arr is array (natural range <>) of signed (15 downto 0);
    type u7_arr  is array (natural range <>) of unsigned (6 downto 0);
    type b8_arr  is array (natural range <>) of STD_LOGIC_VECTOR (7 downto 0);

    ---------------------------------------------------------------- 掃描線上的圓 (fm_spans -> fm_draw)
    -- 每個圓在目前這條掃描線上的資料打包成一個向量 (每條線前 fm_spans 算好, fm_draw 每個像素平行比較)
    --   x0..x1 = 圓蓋住的範圍; x0r / x1r 以外是外框; sh0..sh1 = 反光 (左上方); on / rim (整行都是外框) / shon / 等級
    constant SP_X0   : integer := 0;
    constant SP_X1   : integer := 11;
    constant SP_X0R  : integer := 22;
    constant SP_X1R  : integer := 33;
    constant SP_SH0  : integer := 44;
    constant SP_SH1  : integer := 55;
    constant SP_ON   : integer := 66;
    constant SP_RIM  : integer := 67;
    constant SP_SHON : integer := 68;
    constant SP_LV   : integer := 69;
    constant SP_W    : integer := 73;
    type span_arr is array (natural range <>) of STD_LOGIC_VECTOR (SP_W - 1 downto 0);

    ---------------------------------------------------------------- 波形擷取 (i2c_sniffer)
    -- 每個取樣 6 bit: lost & tag(3) & sda & scl; tag = 這個時間點是哪一種 bit (畫底色用)
    constant NLAB    : integer := 8;                               -- 一次擷取最多標幾個 byte
    constant WAVE_X  : integer := 40;                              -- 波形從螢幕 x = 40 開始, 1 個取樣 1 像素 (1 bit 約 16 個)
    constant TG_IDLE : integer := 0;
    constant TG_SP   : integer := 1;                               -- START / STOP
    constant TG_ADDR : integer := 2;
    constant TG_RW   : integer := 3;
    constant TG_ACK  : integer := 4;
    constant TG_NACK : integer := 5;
    constant TG_DATA : integer := 6;

    ---------------------------------------------------------------- 顏色 (R G B 各 4 bit)
    type rgb_arr is array (natural range <>) of STD_LOGIC_VECTOR (11 downto 0);
    constant FRUIT_C : rgb_arr (0 to NLV - 1) := (
        x"E23", x"F7A", x"A6F", x"FA3", x"F62", x"9D3", x"FE5", x"FCA", x"4C6", x"3BE");
    function dim(c : STD_LOGIC_VECTOR (11 downto 0)) return STD_LOGIC_VECTOR;   -- 外框: 約 5/8 亮度
    function lit(c : STD_LOGIC_VECTOR (11 downto 0)) return STD_LOGIC_VECTOR;   -- 反光: 往白色走一半

    ---------------------------------------------------------------- 圓的半寬表
    -- HW(HW_BASE(lv) + dy) = 第 lv 級的圓在距圓心 dy 那一行的半寬 (dy = 0..r); 畫圓時每行只要查表不用乘法
    constant HW_SIZE : integer := 512;
    type hw_rom_type is array (0 to HW_SIZE - 1) of unsigned (6 downto 0);
    function hw_base(lv : integer) return integer;
    function make_hw return hw_rom_type;

    ---------------------------------------------------------------- 5x7 字型
    -- 字碼 0..9 = 數字, 10..35 = A..Z, 36 = 空白, 之後是幾個符號 (見 char_code)
    -- 每個字 7 列, 每列 5 bit (bit 4 = 最左邊)
    type glyph_type is array (0 to 6) of integer range 0 to 31;
    type font_type  is array (0 to 63) of glyph_type;
    constant FONT : font_type;
    constant CH_SPACE : integer := 36;
    function char_code(c : character) return integer;
end fm_pkg;

package body fm_pkg is
    function dim(c : STD_LOGIC_VECTOR (11 downto 0)) return STD_LOGIC_VECTOR is
        variable o : STD_LOGIC_VECTOR (11 downto 0);
    begin
        for k in 0 to 2 loop
            o(4 * k + 3 downto 4 * k) := STD_LOGIC_VECTOR(to_unsigned(
                to_integer(unsigned(c(4 * k + 3 downto 4 * k))) * 5 / 8, 4));
        end loop;
        return o;
    end function;

    function lit(c : STD_LOGIC_VECTOR (11 downto 0)) return STD_LOGIC_VECTOR is
        variable o : STD_LOGIC_VECTOR (11 downto 0);
        variable v : integer;
    begin
        for k in 0 to 2 loop
            v := to_integer(unsigned(c(4 * k + 3 downto 4 * k)));
            o(4 * k + 3 downto 4 * k) := STD_LOGIC_VECTOR(to_unsigned(v + (15 - v + 1) / 2, 4));
        end loop;
        return o;
    end function;

    function hw_base(lv : integer) return integer is
        variable b : integer := 0;
    begin
        for k in 0 to NLV - 1 loop
            if k < lv then
                b := b + RADIUS(k) + 1;
            end if;
        end loop;
        return b;
    end function;

    function isqrt(n : integer) return integer is
        variable r : integer := 0;
    begin
        while (r + 1) * (r + 1) <= n loop
            r := r + 1;
        end loop;
        return r;
    end function;

    -- 用 (r + 0.5)^2 = r^2 + r 當半徑平方, 圓的上下端才不會只剩一個點
    function make_hw return hw_rom_type is
        variable t : hw_rom_type := (others => (others => '0'));
        variable r : integer;
    begin
        for lv in 0 to NLV - 1 loop
            r := RADIUS(lv);
            for dy in 0 to r loop
                t(hw_base(lv) + dy) := to_unsigned(isqrt(r * r + r - dy * dy), 7);
            end loop;
        end loop;
        return t;
    end function;

    function char_code(c : character) return integer is
    begin
        case c is
            when '0' to '9' => return character'pos(c) - character'pos('0');
            when 'A' to 'Z' => return character'pos(c) - character'pos('A') + 10;
            when ':' => return 37;
            when '-' => return 38;
            when '.' => return 39;
            when '>' => return 40;
            when '/' => return 41;
            when '=' => return 42;
            when '@' => return 43;
            when '(' => return 44;
            when ')' => return 45;
            when '+' => return 46;
            when '!' => return 47;
            when '?' => return 48;
            when '#' => return 49;
            when '*' => return 50;
            when '<' => return 51;
            when '_' => return 52;
            when others => return CH_SPACE;
        end case;
    end function;

    constant FONT : font_type := (
        (16#0E#, 16#11#, 16#13#, 16#15#, 16#19#, 16#11#, 16#0E#),   -- 0
        (16#04#, 16#0C#, 16#04#, 16#04#, 16#04#, 16#04#, 16#0E#),   -- 1
        (16#0E#, 16#11#, 16#01#, 16#02#, 16#04#, 16#08#, 16#1F#),   -- 2
        (16#1F#, 16#02#, 16#04#, 16#02#, 16#01#, 16#11#, 16#0E#),   -- 3
        (16#02#, 16#06#, 16#0A#, 16#12#, 16#1F#, 16#02#, 16#02#),   -- 4
        (16#1F#, 16#10#, 16#1E#, 16#01#, 16#01#, 16#11#, 16#0E#),   -- 5
        (16#06#, 16#08#, 16#10#, 16#1E#, 16#11#, 16#11#, 16#0E#),   -- 6
        (16#1F#, 16#01#, 16#02#, 16#04#, 16#08#, 16#08#, 16#08#),   -- 7
        (16#0E#, 16#11#, 16#11#, 16#0E#, 16#11#, 16#11#, 16#0E#),   -- 8
        (16#0E#, 16#11#, 16#11#, 16#0F#, 16#01#, 16#02#, 16#0C#),   -- 9
        (16#0E#, 16#11#, 16#11#, 16#11#, 16#1F#, 16#11#, 16#11#),   -- A
        (16#1E#, 16#11#, 16#11#, 16#1E#, 16#11#, 16#11#, 16#1E#),   -- B
        (16#0E#, 16#11#, 16#10#, 16#10#, 16#10#, 16#11#, 16#0E#),   -- C
        (16#1C#, 16#12#, 16#11#, 16#11#, 16#11#, 16#12#, 16#1C#),   -- D
        (16#1F#, 16#10#, 16#10#, 16#1E#, 16#10#, 16#10#, 16#1F#),   -- E
        (16#1F#, 16#10#, 16#10#, 16#1E#, 16#10#, 16#10#, 16#10#),   -- F
        (16#0E#, 16#11#, 16#10#, 16#17#, 16#11#, 16#11#, 16#0F#),   -- G
        (16#11#, 16#11#, 16#11#, 16#1F#, 16#11#, 16#11#, 16#11#),   -- H
        (16#0E#, 16#04#, 16#04#, 16#04#, 16#04#, 16#04#, 16#0E#),   -- I
        (16#07#, 16#02#, 16#02#, 16#02#, 16#02#, 16#12#, 16#0C#),   -- J
        (16#11#, 16#12#, 16#14#, 16#18#, 16#14#, 16#12#, 16#11#),   -- K
        (16#10#, 16#10#, 16#10#, 16#10#, 16#10#, 16#10#, 16#1F#),   -- L
        (16#11#, 16#1B#, 16#15#, 16#15#, 16#11#, 16#11#, 16#11#),   -- M
        (16#11#, 16#11#, 16#19#, 16#15#, 16#13#, 16#11#, 16#11#),   -- N
        (16#0E#, 16#11#, 16#11#, 16#11#, 16#11#, 16#11#, 16#0E#),   -- O
        (16#1E#, 16#11#, 16#11#, 16#1E#, 16#10#, 16#10#, 16#10#),   -- P
        (16#0E#, 16#11#, 16#11#, 16#11#, 16#15#, 16#12#, 16#0D#),   -- Q
        (16#1E#, 16#11#, 16#11#, 16#1E#, 16#14#, 16#12#, 16#11#),   -- R
        (16#0F#, 16#10#, 16#10#, 16#0E#, 16#01#, 16#01#, 16#1E#),   -- S
        (16#1F#, 16#04#, 16#04#, 16#04#, 16#04#, 16#04#, 16#04#),   -- T
        (16#11#, 16#11#, 16#11#, 16#11#, 16#11#, 16#11#, 16#0E#),   -- U
        (16#11#, 16#11#, 16#11#, 16#11#, 16#11#, 16#0A#, 16#04#),   -- V
        (16#11#, 16#11#, 16#11#, 16#15#, 16#15#, 16#15#, 16#0A#),   -- W
        (16#11#, 16#11#, 16#0A#, 16#04#, 16#0A#, 16#11#, 16#11#),   -- X
        (16#11#, 16#11#, 16#11#, 16#0A#, 16#04#, 16#04#, 16#04#),   -- Y
        (16#1F#, 16#01#, 16#02#, 16#04#, 16#08#, 16#10#, 16#1F#),   -- Z
        (16#00#, 16#00#, 16#00#, 16#00#, 16#00#, 16#00#, 16#00#),   -- 36 空白
        (16#00#, 16#0C#, 16#0C#, 16#00#, 16#0C#, 16#0C#, 16#00#),   -- 37 :
        (16#00#, 16#00#, 16#00#, 16#1F#, 16#00#, 16#00#, 16#00#),   -- 38 -
        (16#00#, 16#00#, 16#00#, 16#00#, 16#00#, 16#0C#, 16#0C#),   -- 39 .
        (16#08#, 16#04#, 16#02#, 16#01#, 16#02#, 16#04#, 16#08#),   -- 40 >
        (16#00#, 16#01#, 16#02#, 16#04#, 16#08#, 16#10#, 16#00#),   -- 41 /
        (16#00#, 16#00#, 16#1F#, 16#00#, 16#1F#, 16#00#, 16#00#),   -- 42 =
        (16#0E#, 16#11#, 16#01#, 16#0D#, 16#15#, 16#15#, 16#0E#),   -- 43 @
        (16#02#, 16#04#, 16#08#, 16#08#, 16#08#, 16#04#, 16#02#),   -- 44 (
        (16#08#, 16#04#, 16#02#, 16#02#, 16#02#, 16#04#, 16#08#),   -- 45 )
        (16#00#, 16#04#, 16#04#, 16#1F#, 16#04#, 16#04#, 16#00#),   -- 46 +
        (16#04#, 16#04#, 16#04#, 16#04#, 16#04#, 16#00#, 16#04#),   -- 47 !
        (16#0E#, 16#11#, 16#01#, 16#02#, 16#04#, 16#00#, 16#04#),   -- 48 ?
        (16#0A#, 16#0A#, 16#1F#, 16#0A#, 16#1F#, 16#0A#, 16#0A#),   -- 49 #
        (16#00#, 16#04#, 16#15#, 16#0E#, 16#15#, 16#04#, 16#00#),   -- 50 *
        (16#02#, 16#04#, 16#08#, 16#10#, 16#08#, 16#04#, 16#02#),   -- 51 <
        (16#00#, 16#00#, 16#00#, 16#00#, 16#00#, 16#00#, 16#1F#),   -- 52 _
        others => (others => 0));
end fm_pkg;
