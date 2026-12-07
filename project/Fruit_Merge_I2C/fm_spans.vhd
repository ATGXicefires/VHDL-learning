----------------------------------------------------------------------------------
-- Module Name: fm_spans - Behavioral
-- Description: 畫圓的前處理: 每條掃描線開始前, 算出每個圓在「下一條線」蓋住哪一段 [x0, x1]
--   像素時脈下每個像素都要判斷 26 個圓, 若每個都算 (x - cx)^2 + (y - cy)^2 要 52 個乘法器;
--     改成每條線只算一次: 圓心距這條線 dy, 查半寬表 w = HW(lv, |dy|) (fm_pkg, 不用乘法), 得到 x0 = cx - w, x1 = cx + w,
--     像素階段只剩「x 在不在 [x0, x1]」的比較
--   一條線 1344 個 CLK, 可視區 1024 個; 在 x = 1024 (水平遮沒開始) 一個 CLK 處理一個圓, 3 級管線,
--     約 30 個 CLK 做完, 寫在「下一行」那一份; x = 1343 (這行最後一拍) 整份換成目前這一份
--   順便算外框 (邊緣 2 像素、上下兩端整行) 和左上方的反光區, 讓圓看起來像顆球
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

entity fm_spans is
    Generic ( H_ACT : integer := 1024;
              H_TOT : integer := 1344;
              V_TOT : integer := 806 );
    Port ( CLK   : in  STD_LOGIC;
           RST   : in  STD_LOGIC;
           x     : in  unsigned (10 downto 0);
           y     : in  unsigned (10 downto 0);
           cx    : in  u11_arr (0 to NCIRC - 1);
           cy    : in  u11_arr (0 to NCIRC - 1);
           clv   : in  u4_arr (0 to NCIRC - 1);
           con   : in  STD_LOGIC_VECTOR (NCIRC - 1 downto 0);
           spans : out span_arr (0 to NCIRC - 1));
end fm_spans;

architecture Behavioral of fm_spans is
    constant HW : hw_rom_type := make_hw;

    type base_type is array (0 to 15) of integer range 0 to HW_SIZE - 1;
    function make_base return base_type is
        variable b : base_type := (others => 0);
    begin
        for k in 0 to NLV - 1 loop
            b(k) := hw_base(k);
        end loop;
        return b;
    end function;
    constant BASE : base_type := make_base;

    signal pidx                 : integer range 0 to NCIRC;
    signal ty                   : unsigned (10 downto 0);
    signal dy                   : signed (12 downto 0);
    signal ady                  : unsigned (10 downto 0);
    signal rad                  : integer range 0 to 127;

    -- 第 1 級: 算 dy, 查表位址
    signal a_ok                 : STD_LOGIC;
    signal a_idx                : integer range 0 to NCIRC - 1;
    signal a_in, a_neg          : STD_LOGIC;
    signal a_ady                : unsigned (6 downto 0);
    signal a_r                  : unsigned (6 downto 0);
    signal a_cx                 : unsigned (10 downto 0);
    signal a_lv                 : unsigned (3 downto 0);
    signal a_addr               : integer range 0 to HW_SIZE - 1;
    -- 第 2 級: 半寬
    signal b_ok                 : STD_LOGIC;
    signal b_idx                : integer range 0 to NCIRC - 1;
    signal b_in, b_neg          : STD_LOGIC;
    signal b_ady                : unsigned (6 downto 0);
    signal b_r                  : unsigned (6 downto 0);
    signal b_cx                 : unsigned (10 downto 0);
    signal b_lv                 : unsigned (3 downto 0);
    signal b_w                  : unsigned (6 downto 0);
    -- 第 3 級: 組合成一筆
    signal c_x0, c_x1           : unsigned (10 downto 0);
    signal c_sw                 : unsigned (6 downto 0);
    signal c_rim, c_shon        : STD_LOGIC;
    signal c_pack               : STD_LOGIC_VECTOR (SP_W - 1 downto 0);

    signal nxt_sp, cur_sp       : span_arr (0 to NCIRC - 1);
begin
    -- 水平遮沒一開始就算下一行; 最後一行算的是第 0 行
    p_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                pidx <= NCIRC;
            elsif CLK'event and CLK = '1' then
                if x = H_ACT then
                    pidx <= 0;
                elsif pidx /= NCIRC then
                    pidx <= pidx + 1;
                end if;
            end if;
        end process;

    ty_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ty <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if x = H_ACT then
                    if y = V_TOT - 1 then
                        ty <= (others => '0');
                    else
                        ty <= y + 1;
                    end if;
                end if;
            end if;
        end process;

    dy  <= signed(resize(ty, 13)) - signed(resize(cy(pidx mod NCIRC), 13));
    ady <= resize(unsigned(abs(dy)), 11);
    rad <= RADIUS(to_integer(clv(pidx mod NCIRC)) mod NLV);

    ---------------------------------------------------------------- 第 1 級
    a_ok_reg: process(CLK, RST)
        begin
            if RST = '0' then
                a_ok <= '0';
            elsif CLK'event and CLK = '1' then
                if pidx /= NCIRC then
                    a_ok <= '1';
                else
                    a_ok <= '0';
                end if;
            end if;
        end process;

    a_idx_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                a_idx <= pidx mod NCIRC;
            end if;
        end process;

    a_in_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if con(pidx mod NCIRC) = '1' and ady <= rad then
                    a_in <= '1';
                else
                    a_in <= '0';
                end if;
            end if;
        end process;

    a_neg_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if dy < 0 then
                    a_neg <= '1';
                else
                    a_neg <= '0';
                end if;
            end if;
        end process;

    a_ady_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                a_ady <= ady(6 downto 0);
            end if;
        end process;

    a_r_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                a_r <= to_unsigned(rad, 7);
            end if;
        end process;

    a_cx_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                a_cx <= cx(pidx mod NCIRC);
            end if;
        end process;

    a_lv_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                a_lv <= clv(pidx mod NCIRC);
            end if;
        end process;

    -- 不在這條線上時位址隨便 (a_in = 0 不會用到), 只要不超出表
    a_addr_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                if ady <= rad then
                    a_addr <= BASE(to_integer(clv(pidx mod NCIRC))) + to_integer(ady(6 downto 0));
                else
                    a_addr <= 0;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 第 2 級
    b_ok_reg: process(CLK, RST)
        begin
            if RST = '0' then
                b_ok <= '0';
            elsif CLK'event and CLK = '1' then
                b_ok <= a_ok;
            end if;
        end process;

    b_idx_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                b_idx <= a_idx;
            end if;
        end process;

    b_in_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                b_in <= a_in;
            end if;
        end process;

    b_neg_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                b_neg <= a_neg;
            end if;
        end process;

    b_ady_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                b_ady <= a_ady;
            end if;
        end process;

    b_r_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                b_r <= a_r;
            end if;
        end process;

    b_cx_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                b_cx <= a_cx;
            end if;
        end process;

    b_lv_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                b_lv <= a_lv;
            end if;
        end process;

    hw_rom: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                b_w <= HW(a_addr);
            end if;
        end process;

    ---------------------------------------------------------------- 第 3 級
    c_x0   <= b_cx - b_w;
    c_x1   <= b_cx + b_w;
    -- 外框: 上下兩端 (|dy| >= r - 1) 整行都算; 左右邊緣 2 像素由 x0r / x1r 決定
    c_rim  <= '1' when b_ady + 1 >= b_r else '0';
    -- 反光: 上半部 r/4 .. 3r/4 那幾行, 從圓心往左 w/4 .. 3w/4 那一段
    c_shon <= '1' when b_neg = '1' and b_ady >= shift_right(b_r, 2) and
                       b_ady <= shift_right(b_r, 1) + shift_right(b_r, 2) else '0';
    c_sw   <= shift_right(b_w, 1) + shift_right(b_w, 2);

    c_pack(SP_X0 + 10 downto SP_X0)   <= STD_LOGIC_VECTOR(c_x0);
    c_pack(SP_X1 + 10 downto SP_X1)   <= STD_LOGIC_VECTOR(c_x1);
    c_pack(SP_X0R + 10 downto SP_X0R) <= STD_LOGIC_VECTOR(c_x0 + 2);
    c_pack(SP_X1R + 10 downto SP_X1R) <= STD_LOGIC_VECTOR(c_x1 - 2);
    c_pack(SP_SH0 + 10 downto SP_SH0) <= STD_LOGIC_VECTOR(b_cx - c_sw);
    c_pack(SP_SH1 + 10 downto SP_SH1) <= STD_LOGIC_VECTOR(b_cx - shift_right(b_w, 2));
    c_pack(SP_ON)                     <= b_in;
    c_pack(SP_RIM)                    <= c_rim;
    c_pack(SP_SHON)                   <= c_shon;
    c_pack(SP_LV + 3 downto SP_LV)    <= STD_LOGIC_VECTOR(b_lv);

    nxt_reg: process(CLK, RST)
        begin
            if RST = '0' then
                nxt_sp <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if b_ok = '1' then
                    nxt_sp(b_idx) <= c_pack;
                end if;
            end if;
        end process;

    cur_reg: process(CLK, RST)
        begin
            if RST = '0' then
                cur_sp <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if x = H_TOT - 1 then
                    cur_sp <= nxt_sp;
                end if;
            end if;
        end process;

    spans <= cur_sp;
end Behavioral;
