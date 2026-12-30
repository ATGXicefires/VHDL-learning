----------------------------------------------------------------------------------
-- Module Name: duel_link - Behavioral
-- Description: 板子之間的 I2C: 自己的 master 寫 / 讀對方的 slave, 自己的 slave 等對方來寫 / 讀
--   每個 tick (frame) 兩筆交易:
--     1. W peer [00][攻擊累計][狀態]    一定要送到的東西
--     2. W peer [10] Sr R -> 4 byte     對方的分數 / 狀態 / 顆數, 只供顯示
--   攻擊送「開局到現在一共幾顆」而不是「這次幾顆」: 收方自己相減, 漏一筆或重送一筆都不會算錯
--   role (SW0): 0 = P1 (自己 0x42, 對方 0x43), 1 = P2 (相反)
--     兩塊撥成一樣時, 大家都在叫一個不存在的位址 -> NACK, linked 不會成立
--     兩個位址各放一個 i2c_slave, 沒選到的那個保持重置 (放開 SDA): i2c_slave 的位址是 generic,
--     這樣不必改那個已經上板驗證過的檔案
--   linked 要雙向都通才算: 收得到對方的寫入, 而且自己寫、讀都成功過 (LINK_T 個 tick 內)
--   collide (SW2): 不在自己的 tick 出發, 改成看到對方第 1 筆的 STOP 後, 算好時間和對方的第 2 筆同時起跑
--     兩塊板的 frame 各走各的 (不同石英), 平常幾乎不會剛好撞到, 沒有這個模式很難示範仲裁
--     「同時」要準到約 0.2 us, 而 STOP 的上升邊有多慢要看線和上拉, 沒辦法事先算準,
--     所以提前量每個 tick 換一個 (0 ~ 7 個 FILT 輪流), 幾個 frame 裡一定有一次對得上
--     對方沒動靜時 (或兩塊都撥 SW2) 下一個 tick 照樣出發, 不會互等
--   仲裁輸了 -> 馬上重送; NACK -> 這個 tick 放棄, 下個 tick 再來
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.duel_pkg.all;

entity duel_link is
    Generic ( QUARTER : integer := 163;
              FILT    : integer := 8;
              TOUT    : integer := 65000;
              LINK_T  : integer := 15 );
    Port ( CLK       : in  STD_LOGIC;
           RST       : in  STD_LOGIC;
           tick      : in  STD_LOGIC;
           role      : in  STD_LOGIC;
           collide   : in  STD_LOGIC;
           scl_in    : in  STD_LOGIC;
           sda_in    : in  STD_LOGIC;
           scl_low   : out STD_LOGIC;                              -- 1 = 拉低
           sda_low   : out STD_LOGIC;
           -- 自己的狀況
           tx_total  : in  unsigned (7 downto 0);
           tx_state  : in  STD_LOGIC_VECTOR (2 downto 0);
           my_score  : in  unsigned (15 downto 0);
           my_flags  : in  STD_LOGIC_VECTOR (7 downto 0);
           my_count  : in  unsigned (7 downto 0);
           -- 對方寫進來的
           rx_total  : out unsigned (7 downto 0);
           rx_state  : out STD_LOGIC_VECTOR (2 downto 0);
           rx_new    : out STD_LOGIC;                              -- rx_total / rx_state 剛更新, 一拍
           -- 從對方讀回來的
           op_score  : out unsigned (15 downto 0);
           op_flags  : out STD_LOGIC_VECTOR (7 downto 0);
           op_count  : out unsigned (7 downto 0);
           linked    : out STD_LOGIC;
           hear      : out STD_LOGIC;                              -- 最近收得到對方 (分開看才知道是哪個方向不通)
           acked     : out STD_LOGIC;                              -- 最近叫得到對方
           tx_ok     : out unsigned (15 downto 0);
           rx_ok     : out unsigned (15 downto 0);
           lost_cnt  : out unsigned (15 downto 0);
           nack_cnt  : out unsigned (15 downto 0);
           lost_ev   : out STD_LOGIC;
           begin_ev  : out STD_LOGIC);                             -- 這個 tick 的第 1 筆要出發了, 一拍
end duel_link;

architecture Behavioral of duel_link is
    constant A1 : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(P1_ADDR, 7));
    constant A2 : STD_LOGIC_VECTOR (6 downto 0) := STD_LOGIC_VECTOR(to_unsigned(P2_ADDR, 7));

    -- slave
    signal rst1, rst2         : STD_LOGIC;
    signal sda1, sda2         : STD_LOGIC;
    signal wr1, wr2           : STD_LOGIC;
    signal wreg1, wreg2       : STD_LOGIC_VECTOR (7 downto 0);
    signal wdat1, wdat2       : STD_LOGIC_VECTOR (7 downto 0);
    signal rreg1, rreg2       : STD_LOGIC_VECTOR (7 downto 0);
    signal sel1, sel2         : STD_LOGIC;
    signal wr_en              : STD_LOGIC;
    signal wr_reg, wr_data    : STD_LOGIC_VECTOR (7 downto 0);
    signal rd_reg, rd_data    : STD_LOGIC_VECTOR (7 downto 0);
    signal sel, sel_d         : STD_LOGIC;
    signal view               : STD_LOGIC_VECTOR (31 downto 0);
    signal shadow             : unsigned (7 downto 0);
    signal commit             : STD_LOGIC;
    signal total_r            : unsigned (7 downto 0);
    signal state_r            : STD_LOGIC_VECTOR (2 downto 0);
    signal new_r              : STD_LOGIC;

    -- master
    signal scl_f, sda_f       : STD_LOGIC;
    signal sda_p              : STD_LOGIC;
    signal scl_p              : STD_LOGIC;
    signal peer_stop          : STD_LOGIC;
    signal armed              : STD_LOGIC;
    signal lead               : unsigned (2 downto 0);
    signal aim                : integer range 0 to 2 * QUARTER;
    signal trig               : STD_LOGIC;
    signal go, busy, done     : STD_LOGIC;
    signal nack, lost         : STD_LOGIC;
    signal start_w, start_r   : STD_LOGIC;
    signal retry              : STD_LOGIC;
    signal job, sel_job       : STD_LOGIC;                         -- 0 = 寫, 1 = 讀
    signal addr               : STD_LOGIC_VECTOR (6 downto 0);
    signal wlen, rlen         : unsigned (2 downto 0);
    signal wdata              : STD_LOGIC_VECTOR (39 downto 0);
    signal rdata              : STD_LOGIC_VECTOR (31 downto 0);
    signal m_scl, m_sda       : STD_LOGIC;
    signal w_done, r_done     : STD_LOGIC;
    signal op_r               : STD_LOGIC_VECTOR (31 downto 0);
    signal lost_d, ev         : STD_LOGIC;

    signal rx_age             : integer range 0 to LINK_T;
    signal w_age              : integer range 0 to LINK_T;
    signal r_age              : integer range 0 to LINK_T;
    signal hear_i, acked_i    : STD_LOGIC;
    signal tx_r, rx_r         : unsigned (15 downto 0);
    signal lost_r, nack_r     : unsigned (15 downto 0);
begin
    ---------------------------------------------------------------- 自己的 slave
    rst1 <= RST and not role;
    rst2 <= RST and role;

    slave1: entity work.i2c_slave
        generic map ( ADDR => P1_ADDR, FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => rst1,
                   scl_in  => scl_in,
                   sda_in  => sda_in,
                   sda_low => sda1,
                   wr_en   => wr1,
                   wr_reg  => wreg1,
                   wr_data => wdat1,
                   rd_reg  => rreg1,
                   rd_data => rd_data,
                   sel     => sel1 );

    slave2: entity work.i2c_slave
        generic map ( ADDR => P2_ADDR, FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => rst2,
                   scl_in  => scl_in,
                   sda_in  => sda_in,
                   sda_low => sda2,
                   wr_en   => wr2,
                   wr_reg  => wreg2,
                   wr_data => wdat2,
                   rd_reg  => rreg2,
                   rd_data => rd_data,
                   sel     => sel2 );

    wr_en   <= wr1 or wr2;
    sel     <= sel1 or sel2;
    wr_reg  <= wreg1 when role = '0' else wreg2;
    wr_data <= wdat1 when role = '0' else wdat2;
    rd_reg  <= rreg1 when role = '0' else rreg2;

    sel_dly: process(CLK, RST)
        begin
            if RST = '0' then
                sel_d <= '0';
            elsif CLK'event and CLK = '1' then
                sel_d <= sel;
            end if;
        end process;

    -- 被叫到的那一刻拍下快照: 4 個 byte 要送 0.4 ms, 中途得分的話高低 byte 會兜不起來
    view_reg: process(CLK, RST)
        begin
            if RST = '0' then
                view <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if sel = '1' and sel_d = '0' then
                    view <= STD_LOGIC_VECTOR(my_score) & my_flags & STD_LOGIC_VECTOR(my_count);
                end if;
            end if;
        end process;

    rd_data <= view(31 downto 24) when unsigned(rd_reg) = REG_VIEW else
               view(23 downto 16) when unsigned(rd_reg) = REG_VIEW + 1 else
               view(15 downto 8)  when unsigned(rd_reg) = REG_VIEW + 2 else
               view(7 downto 0)   when unsigned(rd_reg) = REG_VIEW + 3 else
               x"00";

    -- 累計先放一邊, 等同一筆的狀態 byte 到了才一起生效: 對方重置後的第一筆是「累計 0、狀態 WAIT」,
    -- 只先更新累計的話, 會有約 90 us 看起來像「還在 PLAY, 累計卻倒退」, 相減變成兩百多顆
    shadow_reg: process(CLK, RST)
        begin
            if RST = '0' then
                shadow <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if wr_en = '1' and unsigned(wr_reg) = REG_TOTAL then
                    shadow <= unsigned(wr_data);
                end if;
            end if;
        end process;

    commit <= '1' when wr_en = '1' and unsigned(wr_reg) = REG_STATE else '0';

    total_reg: process(CLK, RST)
        begin
            if RST = '0' then
                total_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if commit = '1' then
                    total_r <= shadow;
                end if;
            end if;
        end process;

    state_reg: process(CLK, RST)
        begin
            if RST = '0' then
                state_r <= G_WAIT;
            elsif CLK'event and CLK = '1' then
                if commit = '1' then
                    state_r <= wr_data(2 downto 0);
                end if;
            end if;
        end process;

    new_reg: process(CLK, RST)
        begin
            if RST = '0' then
                new_r <= '0';
            elsif CLK'event and CLK = '1' then
                new_r <= commit;
            end if;
        end process;

    ---------------------------------------------------------------- 什麼時候出發
    scl_flt: entity work.i2c_filter
        generic map ( FILT => FILT )
        port map ( CLK => CLK, RST => RST, din => scl_in, dout => scl_f );

    sda_flt: entity work.i2c_filter
        generic map ( FILT => FILT )
        port map ( CLK => CLK, RST => RST, din => sda_in, dout => sda_f );

    sda_prev: process(CLK, RST)
        begin
            if RST = '0' then
                sda_p <= '1';
            elsif CLK'event and CLK = '1' then
                sda_p <= sda_f;
            end if;
        end process;

    scl_prev: process(CLK, RST)
        begin
            if RST = '0' then
                scl_p <= '1';
            elsif CLK'event and CLK = '1' then
                scl_p <= scl_f;
            end if;
        end process;

    -- 自己的 master 在忙時看到的 STOP 多半是自己送的
    peer_stop <= scl_f and scl_p and not sda_p and sda_f and not busy;

    armed_flag: process(CLK, RST)
        begin
            if RST = '0' then
                armed <= '0';
            elsif CLK'event and CLK = '1' then
                if tick = '1' then
                    armed <= collide;
                elsif peer_stop = '1' then
                    armed <= '0';
                end if;
            end if;
        end process;

    lead_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                lead <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if tick = '1' then
                    lead <= lead + 1;
                end if;
            end if;
        end process;

    -- 對方放開 SDA (STOP) 之後還要 2 個 QUARTER 才會再排下一筆, 自己也等這麼久才會並排
    aim_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                aim <= 0;
            elsif CLK'event and CLK = '1' then
                if armed = '1' and peer_stop = '1' then
                    aim <= 2 * QUARTER - FILT * to_integer(lead);
                elsif aim /= 0 then
                    aim <= aim - 1;
                end if;
            end if;
        end process;

    trig <= tick when collide = '0' else
            '1'  when (armed = '1' and tick = '1') or aim = 1 else
            '0';

    ---------------------------------------------------------------- 自己的 master
    start_w <= trig and not busy;
    start_r <= done and not lost and not nack and not job;
    retry   <= done and lost;
    go      <= start_w or start_r or retry;
    -- job 暫存器下一拍才更新, 這一拍的位址 / 資料要先選對
    sel_job <= start_r or (retry and job);

    job_reg: process(CLK, RST)
        begin
            if RST = '0' then
                job <= '0';
            elsif CLK'event and CLK = '1' then
                if go = '1' then
                    job <= sel_job;
                end if;
            end if;
        end process;

    addr  <= A2 when role = '0' else A1;
    wlen  <= to_unsigned(1, 3) when sel_job = '1' else to_unsigned(3, 3);
    rlen  <= to_unsigned(4, 3) when sel_job = '1' else to_unsigned(0, 3);
    wdata <= STD_LOGIC_VECTOR(to_unsigned(REG_VIEW, 8)) & x"00000000" when sel_job = '1' else
             STD_LOGIC_VECTOR(to_unsigned(REG_TOTAL, 8)) & STD_LOGIC_VECTOR(tx_total) &
             "00000" & tx_state & x"0000";

    master: entity work.duel_i2c_master
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT )
        port map ( CLK     => CLK,
                   RST     => RST,
                   go      => go,
                   addr    => addr,
                   wlen    => wlen,
                   wdata   => wdata,
                   rlen    => rlen,
                   busy    => busy,
                   done    => done,
                   nack    => nack,
                   lost    => lost,
                   rdata   => rdata,
                   scl_in  => scl_in,
                   sda_in  => sda_in,
                   scl_low => m_scl,
                   sda_low => m_sda );

    -- slave 不推 SCL; 自己的 master 和 slave 在晶片裡先 wired-AND, 讀回來的是腳位的實際電位
    scl_low <= m_scl;
    sda_low <= m_sda or sda1 or sda2;

    w_done <= done and not lost and not nack and not job;
    r_done <= done and not lost and not nack and job;

    op_reg: process(CLK, RST)
        begin
            if RST = '0' then
                op_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if r_done = '1' then
                    op_r <= rdata;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------- 連線判斷
    rx_age_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                rx_age <= LINK_T;
            elsif CLK'event and CLK = '1' then
                if commit = '1' then
                    rx_age <= 0;
                elsif tick = '1' and rx_age /= LINK_T then
                    rx_age <= rx_age + 1;
                end if;
            end if;
        end process;

    w_age_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                w_age <= LINK_T;
            elsif CLK'event and CLK = '1' then
                if w_done = '1' then
                    w_age <= 0;
                elsif tick = '1' and w_age /= LINK_T then
                    w_age <= w_age + 1;
                end if;
            end if;
        end process;

    r_age_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                r_age <= LINK_T;
            elsif CLK'event and CLK = '1' then
                if r_done = '1' then
                    r_age <= 0;
                elsif tick = '1' and r_age /= LINK_T then
                    r_age <= r_age + 1;
                end if;
            end if;
        end process;

    hear_i  <= '1' when rx_age /= LINK_T else '0';
    acked_i <= '1' when w_age /= LINK_T and r_age /= LINK_T else '0';

    ---------------------------------------------------------------- 計數 (16 bit, 會繞回)
    tx_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                tx_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if r_done = '1' then
                    tx_r <= tx_r + 1;
                end if;
            end if;
        end process;

    rx_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                rx_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if commit = '1' then
                    rx_r <= rx_r + 1;
                end if;
            end if;
        end process;

    nack_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                nack_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if done = '1' and lost = '0' and nack = '1' then
                    nack_r <= nack_r + 1;
                end if;
            end if;
        end process;

    lost_dly: process(CLK, RST)
        begin
            if RST = '0' then
                lost_d <= '0';
            elsif CLK'event and CLK = '1' then
                lost_d <= lost;
            end if;
        end process;

    ev <= lost and not lost_d;

    lost_ctr: process(CLK, RST)
        begin
            if RST = '0' then
                lost_r <= (others => '0');
            elsif CLK'event and CLK = '1' then
                if ev = '1' then
                    lost_r <= lost_r + 1;
                end if;
            end if;
        end process;

    rx_total <= total_r;
    rx_state <= state_r;
    rx_new   <= new_r;
    op_score <= unsigned(op_r(31 downto 16));
    op_flags <= op_r(15 downto 8);
    op_count <= unsigned(op_r(7 downto 0));
    hear     <= hear_i;
    acked    <= acked_i;
    linked   <= hear_i and acked_i;
    tx_ok    <= tx_r;
    rx_ok    <= rx_r;
    lost_cnt <= lost_r;
    nack_cnt <= nack_r;
    lost_ev  <= ev;
    begin_ev <= start_w;
end Behavioral;
