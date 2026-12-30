----------------------------------------------------------------------------------
-- Module Name: fm_phys - Behavioral
-- Description: 合成水果的物理引擎: 最多 NSLOT 顆圓, 重力、牆、互相推開, 同等級相碰就合成
--   每個 step (frame_tick) 從頭到尾依序做一次, 一個 CLK 只處理 1 顆或 1 對, 全部共用同一組加法器 / 乘法器:
--     1. SPAWN  有放下要求就放進第一個空位
--     2. INT    Verlet 積分: v = pos - old (不另外存速度), v 減掉 1/16 (阻尼), vy 加重力 gravity, old = pos, pos += v
--               gravity 從外面來 (fm_core: M3 經 I2C 從 PS slave 0x50 讀回的值), 所以在終端機打的值會改變水果落下的快慢
--     3. 重複 ITER 次: WALL (夾回箱子裡) + 所有配對 (i < j) 的碰撞, 最後再 WALL 一次
--        配對: 先比 |dx|、|dy| 快速排除 -> 算 d^2 和 R^2 比 -> 有重疊:
--          同等級: 合成 (中點、等級 +1、速度歸零, j 消失); 最大級 + 最大級 = 兩顆都消失 (給大獎)
--          不同級: 開根號求距離 d, 重疊量 ov = R - d, 兩顆沿連心線各退 ov/2 (除法求 dx * ov / 2d)
--   Verlet 的好處: 推開只改位置, 速度自然跟著變; old 也跟著移一半, 推開造成的反彈才不會太大
--   位置 Q4 定點 (1/16 像素, 16-bit), 估計每個 step 不到 20k 個 CLK, 一個 frame 有 1M 個 CLK, 很寬裕
--   snap: frame_tick 時 (這時一定已經做完) 把位置抄到輸出, 繪圖整個 frame 看到同一份, 畫面不會撕裂
--   PRELOAD: 模擬用, 重置後箱子裡就有 16 顆, 少跑幾個 frame 就能截到堆起來的畫面
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

entity fm_phys is
    Generic ( ITER    : integer := 4;
              PRELOAD : boolean := false );
    Port ( CLK      : in  STD_LOGIC;
           RST      : in  STD_LOGIC;
           step     : in  STD_LOGIC;
           gravity  : in  unsigned (3 downto 0);                     -- 重力, 1/16 像素 / frame^2
           snap     : in  STD_LOGIC;
           clear    : in  STD_LOGIC;
           spawn    : in  STD_LOGIC;
           spawn_x  : in  unsigned (9 downto 0);
           spawn_lv : in  unsigned (3 downto 0);
           busy     : out STD_LOGIC;
           merge    : out STD_LOGIC;
           merge_lv : out unsigned (3 downto 0);
           danger   : out STD_LOGIC;
           full     : out STD_LOGIC;
           sx       : out u10_arr (0 to NSLOT - 1);
           sy       : out u10_arr (0 to NSLOT - 1);
           slv      : out u4_arr (0 to NSLOT - 1);
           son      : out STD_LOGIC_VECTOR (NSLOT - 1 downto 0));
end fm_phys;

architecture Behavioral of fm_phys is
    subtype state_type is STD_LOGIC_VECTOR (3 downto 0);
    constant P_IDLE  : state_type := "0000";
    constant P_SPAWN : state_type := "0001";
    constant P_INT   : state_type := "0010";
    constant P_WALL  : state_type := "0011";
    constant P_PA    : state_type := "0100";   -- 讀一對, 算 dx dy R
    constant P_PB    : state_type := "0101";   -- 快速排除
    constant P_PC    : state_type := "0110";   -- d^2, R^2
    constant P_PD    : state_type := "0111";   -- 有沒有重疊
    constant P_MERGE : state_type := "1000";
    constant P_SQRT  : state_type := "1001";
    constant P_DPREP : state_type := "1010";
    constant P_DMUL  : state_type := "1011";
    constant P_DIV   : state_type := "1100";
    constant P_PUSH  : state_type := "1101";
    constant P_NEXT  : state_type := "1110";

    constant N      : integer := NSLOT;
    constant XL16    : integer := BOX_L * 16;
    constant XR16    : integer := BOX_R * 16;
    constant XF16    : integer := BOX_F * 16;
    constant LINE16 : integer := LINE_Y * 16;
    constant ALL_ON : STD_LOGIC_VECTOR (N - 1 downto 0) := (others => '1');

    ---------------------------------------------------------------- 模擬用的初始狀態
    function pre_on return STD_LOGIC_VECTOR is
        variable v : STD_LOGIC_VECTOR (N - 1 downto 0) := (others => '0');
    begin
        if PRELOAD then
            v(15 downto 0) := (others => '1');
        end if;
        return v;
    end function;

    function pre_x return s16_arr is
        variable a : s16_arr (0 to N - 1) := (others => to_signed(XL16 + 400, 16));
    begin
        for k in 0 to 15 loop
            a(k) := to_signed((BOX_L + 40 + (k mod 6) * 64) * 16 + k * 5, 16);
        end loop;
        return a;
    end function;

    function pre_y return s16_arr is
        variable a : s16_arr (0 to N - 1) := (others => to_signed(XF16 - 400, 16));
    begin
        for k in 0 to 15 loop
            a(k) := to_signed((BOX_F - 60 - (k / 6) * 110) * 16, 16);
        end loop;
        return a;
    end function;

    function pre_lv return u4_arr is
        type lv_list is array (0 to 15) of integer;
        constant L : lv_list := (5, 3, 4, 2, 6, 1, 3, 0, 2, 4, 1, 7, 0, 3, 2, 1);
        variable a : u4_arr (0 to N - 1) := (others => (others => '0'));
    begin
        for k in 0 to 15 loop
            a(k) := to_unsigned(L(k), 4);
        end loop;
        return a;
    end function;

    function first_free(a : STD_LOGIC_VECTOR (N - 1 downto 0)) return integer is
    begin
        for k in 0 to N - 1 loop
            if a(k) = '0' then
                return k;
            end if;
        end loop;
        return 0;
    end function;

    -- 阻尼: 大小減 1/16 再減 1 (往 0 截), 正負對稱; 只減 1/16 的話 |v| < 16 的小速度永遠不會停
    function damp(v : signed (16 downto 0)) return signed is
        variable a : signed (16 downto 0);
    begin
        a := abs(v);
        a := a - shift_right(a, 4);
        if a > 0 then
            a := a - 1;
        end if;
        if v < 0 then
            return -a;
        end if;
        return a;
    end function;

    function rad16(lv : unsigned (3 downto 0)) return signed is
    begin
        return to_signed(RADIUS(to_integer(lv)) * 16, 17);
    end function;

    signal state, nxt : state_type;
    signal px, py     : s16_arr (0 to N - 1);
    signal ox, oy     : s16_arr (0 to N - 1);
    signal lv         : u4_arr (0 to N - 1);
    signal act        : STD_LOGIC_VECTOR (N - 1 downto 0);
    signal age        : u7_arr (0 to N - 1);

    signal ii, jj     : integer range 0 to N - 1;
    signal ph         : unsigned (1 downto 0);
    signal ph_done    : STD_LOGIC;
    signal it_n       : integer range 0 to ITER;
    signal cnt        : integer range 0 to 15;
    signal pair_end   : STD_LOGIC;

    signal spawn_pend : STD_LOGIC;
    signal free_k     : integer range 0 to N - 1;
    signal is_full    : STD_LOGIC;

    -- 目前這顆 (ii) / 這一對的另一顆 (jj), 每拍從陣列讀出來暫存, 下一拍才用 (陣列多工器很寬, 拆開時序才夠)
    signal ci_px, ci_py, ci_ox, ci_oy : signed (15 downto 0);
    signal cj_px, cj_py, cj_ox, cj_oy : signed (15 downto 0);
    signal ci_lv, cj_lv               : unsigned (3 downto 0);
    signal ci_act, cj_act             : STD_LOGIC;
    signal ci_age                     : unsigned (6 downto 0);

    -- 積分 / 牆
    signal vx, vy           : signed (16 downto 0);
    signal vxd, vyd         : signed (16 downto 0);
    signal nvx, nvy         : signed (16 downto 0);
    signal ri               : signed (16 downto 0);
    signal wall_x, wall_y   : signed (16 downto 0);
    signal on_floor         : STD_LOGIC;
    signal fric_ox          : signed (16 downto 0);
    signal nvx_r, nvy_r     : signed (16 downto 0);
    signal wall_x_r         : signed (16 downto 0);
    signal wall_y_r         : signed (16 downto 0);
    signal floor_r          : STD_LOGIC;
    signal dvx_r            : signed (16 downto 0);
    signal ri_r             : signed (16 downto 0);

    -- 配對
    signal dx_r, dy_r       : signed (16 downto 0);
    signal rr               : unsigned (12 downto 0);
    signal both, same       : STD_LOGIC;
    signal adx, ady         : unsigned (12 downto 0);
    signal rej           : STD_LOGIC;
    signal d2, r2           : unsigned (25 downto 0);
    signal sq_op, sq_res    : unsigned (25 downto 0);
    signal sq_one           : unsigned (25 downto 0);
    signal sq_try           : unsigned (25 downto 0);
    signal ov               : unsigned (12 downto 0);
    signal dzero            : STD_LOGIC;
    signal nx, ny           : unsigned (25 downto 0);
    signal dsh              : unsigned (25 downto 0);
    signal qx, qy           : unsigned (11 downto 0);
    signal pushx, pushy     : signed (16 downto 0);
    signal mid_x, mid_y     : signed (16 downto 0);
    signal top_lv           : STD_LOGIC;

    signal danger_acc       : STD_LOGIC;
    signal danger_r         : STD_LOGIC;
    signal merge_r          : STD_LOGIC;
    signal merge_lv_r       : unsigned (3 downto 0);
    signal sx_r, sy_r       : u10_arr (0 to N - 1);
    signal slv_r            : u4_arr (0 to N - 1);
    signal son_r            : STD_LOGIC_VECTOR (N - 1 downto 0);
begin
    ---------------------------------------------------------------- 狀態機
    pair_end <= '1' when ii = N - 2 and jj = N - 1 else '0';

    nxt <= P_IDLE  when clear = '1' else
           P_SPAWN when state = P_IDLE and step = '1' else
           P_INT   when state = P_SPAWN else
           P_WALL  when state = P_INT and ph_done = '1' and ii = N - 1 else
           P_IDLE  when state = P_WALL and ph_done = '1' and ii = N - 1 and it_n = ITER else
           P_PA    when state = P_WALL and ph_done = '1' and ii = N - 1 else
           P_PB    when state = P_PA and ph_done = '1' else
           P_NEXT  when state = P_PB and rej = '1' else
           P_PC    when state = P_PB else
           P_PD    when state = P_PC else
           P_NEXT  when state = P_PD and d2 >= r2 else
           P_MERGE when state = P_PD and same = '1' else
           P_SQRT  when state = P_PD else
           P_NEXT  when state = P_MERGE else
           P_DPREP when state = P_SQRT and cnt = 12 else
           P_DMUL  when state = P_DPREP else
           P_DIV   when state = P_DMUL else
           P_PUSH  when state = P_DIV and cnt = 11 else
           P_NEXT  when state = P_PUSH else
           P_WALL  when state = P_NEXT and pair_end = '1' else
           P_PA    when state = P_NEXT else
           state;

    fsm: process(CLK, RST)
        begin
            if RST = '0' then
                state <= P_IDLE;
            elsif CLK'event and CLK = '1' then
                state <= nxt;
            end if;
        end process;

    -- INT / WALL 每顆三拍: ph 0 讀出暫存 (ci_*), ph 1 算出新速度 / 夾牆結果並暫存, ph 2 寫回
    --   (一拍做完的話「讀 -> 阻尼 -> 限速 -> 加回 -> 寫進 24 選 1 的陣列」有 27 級邏輯, 65 MHz 收不住)
    -- PA 每對兩拍: ph 0 讀出暫存, ph 1 算 dx dy R
    ph_done <= '1' when ((state = P_INT or state = P_WALL) and ph = 2) or (state = P_PA and ph = 1) else '0';

    ph_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ph <= "00";
            elsif CLK'event and CLK = '1' then
                if (state = P_INT or state = P_WALL or state = P_PA) and ph_done = '0' then
                    ph <= ph + 1;
                else
                    ph <= "00";
                end if;
            end if;
        end process;

    ii_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ii <= 0;
            elsif CLK'event and CLK = '1' then
                if state = P_IDLE or state = P_SPAWN then
                    ii <= 0;
                elsif (state = P_INT or state = P_WALL) and ph_done = '1' then
                    if ii = N - 1 then
                        ii <= 0;
                    else
                        ii <= ii + 1;
                    end if;
                elsif state = P_NEXT and jj = N - 1 then
                    if pair_end = '1' then
                        ii <= 0;
                    else
                        ii <= ii + 1;
                    end if;
                end if;
            end if;
        end process;

    jj_reg: process(CLK, RST)
        begin
            if RST = '0' then
                jj <= 1;
            elsif CLK'event and CLK = '1' then
                if state = P_WALL then
                    jj <= 1;
                elsif state = P_NEXT then
                    if pair_end = '1' then
                        jj <= 1;
                    elsif jj = N - 1 then
                        jj <= ii + 2;
                    else
                        jj <= jj + 1;
                    end if;
                end if;
            end if;
        end process;

    iter_reg: process(CLK, RST)
        begin
            if RST = '0' then
                it_n <= 0;
            elsif CLK'event and CLK = '1' then
                if state = P_INT then
                    it_n <= 0;
                elsif state = P_NEXT and pair_end = '1' then
                    it_n <= it_n + 1;
                end if;
            end if;
        end process;

    cnt_reg: process(CLK, RST)
        begin
            if RST = '0' then
                cnt <= 0;
            elsif CLK'event and CLK = '1' then
                if state /= P_SQRT and state /= P_DIV then
                    cnt <= 0;
                else
                    cnt <= cnt + 1;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 放下
    pend_flag: process(CLK, RST)
        begin
            if RST = '0' then
                spawn_pend <= '0';
            elsif CLK'event and CLK = '1' then
                if spawn = '1' then
                    spawn_pend <= '1';
                elsif state = P_SPAWN or clear = '1' then
                    spawn_pend <= '0';
                end if;
            end if;
        end process;

    free_k  <= first_free(act);
    is_full <= '1' when act = ALL_ON else '0';

    ---------------------------------------------------------------- 讀出暫存
    rd_i: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                ci_px  <= px(ii);
                ci_py  <= py(ii);
                ci_ox  <= ox(ii);
                ci_oy  <= oy(ii);
                ci_lv  <= lv(ii);
                ci_act <= act(ii);
                ci_age <= age(ii);
            end if;
        end process;

    rd_j: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                cj_px  <= px(jj);
                cj_py  <= py(jj);
                cj_ox  <= ox(jj);
                cj_oy  <= oy(jj);
                cj_lv  <= lv(jj);
                cj_act <= act(jj);
            end if;
        end process;

    ---------------------------------------------------------------- 積分 / 牆 (組合)
    vx  <= resize(ci_px, 17) - resize(ci_ox, 17);
    vy  <= resize(ci_py, 17) - resize(ci_oy, 17);
    vxd <= damp(vx);
    vyd <= damp(vy) + resize(signed('0' & gravity), 17);
    -- 限速: 推開量很大時 (例如大顆合成在一堆小顆中間) 才不會把旁邊的彈飛出箱子
    nvx <= to_signed(VMAX, 17) when vxd > VMAX else to_signed(-VMAX, 17) when vxd < -VMAX else vxd;
    nvy <= to_signed(VMAX, 17) when vyd > VMAX else to_signed(-VMAX, 17) when vyd < -VMAX else vyd;

    ri       <= rad16(ci_lv);
    wall_x   <= to_signed(XL16, 17) + ri when resize(ci_px, 17) < to_signed(XL16, 17) + ri else
                to_signed(XR16, 17) - ri when resize(ci_px, 17) > to_signed(XR16, 17) - ri else
                resize(ci_px, 17);
    on_floor <= '1' when resize(ci_py, 17) > to_signed(XF16, 17) - ri else '0';
    wall_y   <= to_signed(XF16, 17) - ri when on_floor = '1' else resize(ci_py, 17);
    -- 貼地時每次 WALL 再多一次阻尼 (滾動摩擦), 球才會停下來, 不會在地上一直滑
    fric_ox  <= wall_x_r - damp(dvx_r);

    -- ph 1 結束時存起來, ph 2 才用 (見 ph_reg)
    nv_x_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                nvx_r <= nvx;
            end if;
        end process;

    nv_y_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                nvy_r <= nvy;
            end if;
        end process;

    wall_x_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                wall_x_r <= wall_x;
            end if;
        end process;

    wall_y_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                wall_y_r <= wall_y;
            end if;
        end process;

    floor_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                floor_r <= on_floor;
            end if;
        end process;

    dvx_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                dvx_r <= wall_x - resize(ci_ox, 17);
            end if;
        end process;

    ri_reg: process(CLK)
        begin
            if CLK'event and CLK = '1' then
                ri_r <= ri;
            end if;
        end process;

    ---------------------------------------------------------------- 配對 (組合)
    rej <= '1' when both = '0' or abs(dx_r) >= signed(resize(rr, 17)) or
                       abs(dy_r) >= signed(resize(rr, 17)) else '0';

    sq_try <= sq_res + sq_one;

    mid_x  <= shift_right(resize(ci_px, 17) + resize(cj_px, 17), 1);
    mid_y  <= shift_right(resize(ci_py, 17) + resize(cj_py, 17), 1);
    top_lv <= '1' when ci_lv = MAX_LV else '0';

    -- d = 0 (完全重疊) 時沒有方向, 就往水平方向推開
    pushx  <= signed(resize(shift_right(ov, 1), 17)) when dzero = '1' else signed(resize(qx, 17));
    pushy  <= (others => '0') when dzero = '1' else signed(resize(qy, 17));

    pair_dx: process(CLK, RST)
        begin
            if RST = '0' then
                dx_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PA and ph_done = '1' then
                    dx_r <= resize(cj_px, 17) - resize(ci_px, 17);
                end if;
            end if;
        end process;

    pair_dy: process(CLK, RST)
        begin
            if RST = '0' then
                dy_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PA and ph_done = '1' then
                    dy_r <= resize(cj_py, 17) - resize(ci_py, 17);
                end if;
            end if;
        end process;

    pair_r: process(CLK, RST)
        begin
            if RST = '0' then
                rr <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PA and ph_done = '1' then
                    rr <= resize(unsigned(rad16(ci_lv)) + unsigned(rad16(cj_lv)), 13);
                end if;
            end if;
        end process;

    pair_both: process(CLK, RST)
        begin
            if RST = '0' then
                both <= '0';
            elsif CLK'event and CLK = '1' then
                if state = P_PA and ph_done = '1' then
                    both <= ci_act and cj_act;
                end if;
            end if;
        end process;

    pair_same: process(CLK, RST)
        begin
            if RST = '0' then
                same <= '0';
            elsif CLK'event and CLK = '1' then
                if state = P_PA and ph_done = '1' then
                    if ci_lv = cj_lv then
                        same <= '1';
                    else
                        same <= '0';
                    end if;
                end if;
            end if;
        end process;

    -- 通過快速排除後 |dx|、|dy| < R <= 2688, 13 bit 就夠
    adx_reg: process(CLK, RST)
        begin
            if RST = '0' then
                adx <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PB then
                    adx <= resize(unsigned(abs(dx_r)), 13);
                end if;
            end if;
        end process;

    ady_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ady <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PB then
                    ady <= resize(unsigned(abs(dy_r)), 13);
                end if;
            end if;
        end process;

    d2_reg: process(CLK, RST)
        begin
            if RST = '0' then
                d2 <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PC then
                    d2 <= resize(adx * adx, 26) + resize(ady * ady, 26);
                end if;
            end if;
        end process;

    r2_reg: process(CLK, RST)
        begin
            if RST = '0' then
                r2 <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PC then
                    r2 <= resize(rr * rr, 26);
                end if;
            end if;
        end process;

    -- 逐位開根號: 每拍決定結果的 1 個 bit, 13 拍 (sq_one 從 4^12 開始每次除 4)
    sq_op_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sq_op <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PD then
                    sq_op <= d2;
                elsif state = P_SQRT and sq_op >= sq_try then
                    sq_op <= sq_op - sq_try;
                end if;
            end if;
        end process;

    sq_res_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sq_res <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PD then
                    sq_res <= (others => '0');
                elsif state = P_SQRT then
                    if sq_op >= sq_try then
                        sq_res <= shift_right(sq_res, 1) + sq_one;
                    else
                        sq_res <= shift_right(sq_res, 1);
                    end if;
                end if;
            end if;
        end process;

    sq_one_reg: process(CLK, RST)
        begin
            if RST = '0' then
                sq_one <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_PD then
                    sq_one <= to_unsigned(2 ** 24, 26);
                elsif state = P_SQRT then
                    sq_one <= shift_right(sq_one, 2);
                end if;
            end if;
        end process;

    ov_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ov <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_DPREP then
                    ov <= rr - resize(sq_res, 13);
                end if;
            end if;
        end process;

    dz_reg: process(CLK, RST)
        begin
            if RST = '0' then
                dzero <= '0';
            elsif CLK'event and CLK = '1' then
                if state = P_DPREP then
                    if sq_res = 0 then
                        dzero <= '1';
                    else
                        dzero <= '0';
                    end if;
                end if;
            end if;
        end process;

    -- 推開量 q = |dx| * ov / (2 d): 長除法, 商最多 12 bit (q <= ov/2 < 4096), 12 拍
    nx_reg: process(CLK, RST)
        begin
            if RST = '0' then
                nx <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_DMUL then
                    nx <= resize(adx * ov, 26);
                elsif state = P_DIV and nx >= dsh then
                    nx <= nx - dsh;
                end if;
            end if;
        end process;

    ny_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ny <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_DMUL then
                    ny <= resize(ady * ov, 26);
                elsif state = P_DIV and ny >= dsh then
                    ny <= ny - dsh;
                end if;
            end if;
        end process;

    dsh_reg: process(CLK, RST)
        begin
            if RST = '0' then
                dsh <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_DMUL then
                    dsh <= shift_left(resize(sq_res(12 downto 0), 26), 12);   -- (2 d) << 11
                elsif state = P_DIV then
                    dsh <= shift_right(dsh, 1);
                end if;
            end if;
        end process;

    qx_reg: process(CLK, RST)
        begin
            if RST = '0' then
                qx <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_DMUL then
                    qx <= (others => '0');
                elsif state = P_DIV then
                    if nx >= dsh then
                        qx <= qx(10 downto 0) & '1';
                    else
                        qx <= qx(10 downto 0) & '0';
                    end if;
                end if;
            end if;
        end process;

    qy_reg: process(CLK, RST)
        begin
            if RST = '0' then
                qy <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_DMUL then
                    qy <= (others => '0');
                elsif state = P_DIV then
                    if ny >= dsh then
                        qy <= qy(10 downto 0) & '1';
                    else
                        qy <= qy(10 downto 0) & '0';
                    end if;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 寫回陣列
    -- dx_r = xj - xi: i 往負方向退, j 往正方向退
    px_reg: process(CLK, RST)
        begin
            if RST = '0' then
                px <= pre_x;
            elsif CLK'event and CLK = '1' then
                case state is
                    when P_SPAWN =>
                        if spawn_pend = '1' and is_full = '0' then
                            px(free_k) <= signed(shift_left(resize(spawn_x, 16), 4));
                        end if;
                    when P_INT =>
                        if ph_done = '1' and ci_act = '1' then
                            px(ii) <= resize(resize(ci_px, 17) + nvx_r, 16);
                        end if;
                    when P_WALL =>
                        if ph_done = '1' and ci_act = '1' then
                            px(ii) <= resize(wall_x_r, 16);
                        end if;
                    when P_MERGE =>
                        px(ii) <= resize(mid_x, 16);
                    when P_PUSH =>
                        if dx_r < 0 then
                            px(ii) <= resize(resize(ci_px, 17) + pushx, 16);
                            px(jj) <= resize(resize(cj_px, 17) - pushx, 16);
                        else
                            px(ii) <= resize(resize(ci_px, 17) - pushx, 16);
                            px(jj) <= resize(resize(cj_px, 17) + pushx, 16);
                        end if;
                    when others =>
                        null;
                end case;
            end if;
        end process;

    py_reg: process(CLK, RST)
        begin
            if RST = '0' then
                py <= pre_y;
            elsif CLK'event and CLK = '1' then
                case state is
                    when P_SPAWN =>
                        if spawn_pend = '1' and is_full = '0' then
                            py(free_k) <= to_signed(DROP_Y * 16, 16);
                        end if;
                    when P_INT =>
                        if ph_done = '1' and ci_act = '1' then
                            py(ii) <= resize(resize(ci_py, 17) + nvy_r, 16);
                        end if;
                    when P_WALL =>
                        if ph_done = '1' and ci_act = '1' then
                            py(ii) <= resize(wall_y_r, 16);
                        end if;
                    when P_MERGE =>
                        py(ii) <= resize(mid_y, 16);
                    when P_PUSH =>
                        if dy_r < 0 then
                            py(ii) <= resize(resize(ci_py, 17) + pushy, 16);
                            py(jj) <= resize(resize(cj_py, 17) - pushy, 16);
                        else
                            py(ii) <= resize(resize(ci_py, 17) - pushy, 16);
                            py(jj) <= resize(resize(cj_py, 17) + pushy, 16);
                        end if;
                    when others =>
                        null;
                end case;
            end if;
        end process;

    -- old 跟著推開移一半: 推開量只有一半變成速度, 堆疊比較穩、不會一直抖
    ox_reg: process(CLK, RST)
        begin
            if RST = '0' then
                ox <= pre_x;
            elsif CLK'event and CLK = '1' then
                case state is
                    when P_SPAWN =>
                        if spawn_pend = '1' and is_full = '0' then
                            ox(free_k) <= signed(shift_left(resize(spawn_x, 16), 4));
                        end if;
                    when P_INT =>
                        if ph_done = '1' and ci_act = '1' then
                            ox(ii) <= ci_px;
                        end if;
                    when P_WALL =>
                        if ph_done = '1' and ci_act = '1' and floor_r = '1' then
                            ox(ii) <= resize(fric_ox, 16);
                        end if;
                    when P_MERGE =>
                        ox(ii) <= resize(mid_x, 16);
                    when P_PUSH =>
                        if dx_r < 0 then
                            ox(ii) <= resize(resize(ci_ox, 17) + shift_right(pushx, 1), 16);
                            ox(jj) <= resize(resize(cj_ox, 17) - shift_right(pushx, 1), 16);
                        else
                            ox(ii) <= resize(resize(ci_ox, 17) - shift_right(pushx, 1), 16);
                            ox(jj) <= resize(resize(cj_ox, 17) + shift_right(pushx, 1), 16);
                        end if;
                    when others =>
                        null;
                end case;
            end if;
        end process;

    oy_reg: process(CLK, RST)
        begin
            if RST = '0' then
                oy <= pre_y;
            elsif CLK'event and CLK = '1' then
                case state is
                    when P_SPAWN =>
                        if spawn_pend = '1' and is_full = '0' then
                            oy(free_k) <= to_signed(DROP_Y * 16, 16);
                        end if;
                    when P_INT =>
                        if ph_done = '1' and ci_act = '1' then
                            oy(ii) <= ci_py;
                        end if;
                    when P_MERGE =>
                        oy(ii) <= resize(mid_y, 16);
                    when P_PUSH =>
                        if dy_r < 0 then
                            oy(ii) <= resize(resize(ci_oy, 17) + shift_right(pushy, 1), 16);
                            oy(jj) <= resize(resize(cj_oy, 17) - shift_right(pushy, 1), 16);
                        else
                            oy(ii) <= resize(resize(ci_oy, 17) - shift_right(pushy, 1), 16);
                            oy(jj) <= resize(resize(cj_oy, 17) + shift_right(pushy, 1), 16);
                        end if;
                    when others =>
                        null;
                end case;
            end if;
        end process;

    lv_reg: process(CLK, RST)
        begin
            if RST = '0' then
                lv <= pre_lv;
            elsif CLK'event and CLK = '1' then
                if state = P_SPAWN and spawn_pend = '1' and is_full = '0' then
                    lv(free_k) <= spawn_lv;
                elsif state = P_MERGE and top_lv = '0' then
                    lv(ii) <= ci_lv + 1;
                end if;
            end if;
        end process;

    act_reg: process(CLK, RST)
        begin
            if RST = '0' then
                act <= pre_on;
            elsif CLK'event and CLK = '1' then
                if clear = '1' then
                    act <= (others => '0');
                elsif state = P_SPAWN and spawn_pend = '1' and is_full = '0' then
                    act(free_k) <= '1';
                elsif state = P_MERGE then
                    act(jj) <= '0';
                    if top_lv = '1' then
                        act(ii) <= '0';
                    end if;
                end if;
            end if;
        end process;

    -- 剛放下 / 剛合成的不算警戒線 (還在掉落或彈跳)
    age_reg: process(CLK, RST)
        begin
            if RST = '0' then
                age <= (others => to_unsigned(127, 7));
            elsif CLK'event and CLK = '1' then
                if state = P_SPAWN and spawn_pend = '1' and is_full = '0' then
                    age(free_k) <= (others => '0');
                elsif state = P_INT and ph_done = '1' and ci_act = '1' and ci_age /= 127 then
                    age(ii) <= ci_age + 1;
                elsif state = P_MERGE then
                    age(ii) <= (others => '0');
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 輸出
    -- 最後一次 WALL 之後的位置才算: 頂端高過警戒線而且已經放下夠久
    dacc_flag: process(CLK, RST)
        begin
            if RST = '0' then
                danger_acc <= '0';
            elsif CLK'event and CLK = '1' then
                if state = P_SPAWN then
                    danger_acc <= '0';
                elsif state = P_WALL and ph_done = '1' and it_n = ITER and ci_act = '1' and
                      ci_age >= AGE_OK and wall_y_r - ri_r < LINE16 then
                    danger_acc <= '1';
                end if;
            end if;
        end process;

    danger_flag: process(CLK, RST)
        begin
            if RST = '0' then
                danger_r <= '0';
            elsif CLK'event and CLK = '1' then
                if clear = '1' then
                    danger_r <= '0';
                elsif state /= P_IDLE and nxt = P_IDLE then
                    danger_r <= danger_acc;
                end if;
            end if;
        end process;

    merge_pulse: process(CLK, RST)
        begin
            if RST = '0' then
                merge_r <= '0';
            elsif CLK'event and CLK = '1' then
                if state = P_MERGE then
                    merge_r <= '1';
                else
                    merge_r <= '0';
                end if;
            end if;
        end process;

    merge_lv_reg: process(CLK, RST)
        begin
            if RST = '0' then
                merge_lv_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if state = P_MERGE then
                    merge_lv_r <= ci_lv;
                end if;
            end if;
        end process;

    snap_x: process(CLK, RST)
        begin
            if RST = '0' then
                sx_r <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if snap = '1' and state = P_IDLE then
                    for k in 0 to N - 1 loop
                        sx_r(k) <= unsigned(px(k)(13 downto 4));
                    end loop;
                end if;
            end if;
        end process;

    snap_y: process(CLK, RST)
        begin
            if RST = '0' then
                sy_r <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if snap = '1' and state = P_IDLE then
                    for k in 0 to N - 1 loop
                        sy_r(k) <= unsigned(py(k)(13 downto 4));
                    end loop;
                end if;
            end if;
        end process;

    snap_lv: process(CLK, RST)
        begin
            if RST = '0' then
                slv_r <= (others => (others => '0'));
            elsif CLK'event and CLK = '1' then
                if snap = '1' and state = P_IDLE then
                    slv_r <= lv;
                end if;
            end if;
        end process;

    snap_on: process(CLK, RST)
        begin
            if RST = '0' then
                son_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if snap = '1' and state = P_IDLE then
                    son_r <= act;
                end if;
            end if;
        end process;

    busy     <= '0' when state = P_IDLE else '1';
    merge    <= merge_r;
    merge_lv <= merge_lv_r;
    danger   <= danger_r;
    full     <= is_full;
    sx       <= sx_r;
    sy       <= sy_r;
    slv      <= slv_r;
    son      <= son_r;
end Behavioral;
