----------------------------------------------------------------------------------
-- Module Name: i2c_tb - Behavioral
-- Description: i2c_master / i2c_slave 自我檢查 testbench (2 master + 2 slave 掛在同一條匯流排)
--   匯流排: 'H' = 上拉電阻, 每個裝置只會推 '0' 或 'Z' (open-drain), 誰拉低都是低 (wired-AND)
--   QUARTER 縮小加快模擬; slave 後面接 32 個暫存器 (位址取低 5 bit)
--   1. 寫 3 byte 再讀回                     2. 叫不存在的位址 -> NACK
--   3. 兩個 master 同一拍開始, 都叫 0x42: 位址一樣, 第 2 個 byte 0x00 / 0x10 在 bit 4 分勝負 -> M2 lost
--      輸家重試成功, 而且 slave 只收到贏家的資料
--   4. 同時叫 0x42 / 0x43: 位址的最後一個 bit 分勝負 -> 叫 0x43 的輸
--   5. 連續讀 4 byte (repeated START)
--   6. 錯開 3 拍開始: 時脈同步 + 仲裁
--   7. 起跑時間差從 -4 到 +4 個 QUARTER 逐拍掃過: M4 由 PS 隨時叫出發, 和 M1 / M2 差幾拍都有可能,
--      任何一種都不能有交易失敗, 頂多仲裁輸掉再重送
--   全部通過印 "i2c_tb PASS"
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity i2c_tb is
end i2c_tb;

architecture Behavioral of i2c_tb is
    constant CLK_PERIOD : time := 10 ns;
    constant QUARTER    : integer := 10;
    constant FILT       : integer := 2;
    constant TOUT       : integer := 2000;

    type regs_type is array (0 to 31) of STD_LOGIC_VECTOR (7 downto 0);

    signal CLK  : STD_LOGIC := '0';
    signal RST  : STD_LOGIC := '0';
    signal done : boolean := false;

    signal scl, sda       : STD_LOGIC;
    signal scl_i, sda_i   : STD_LOGIC;

    signal m1_go, m2_go           : STD_LOGIC := '0';
    signal m1_addr, m2_addr       : STD_LOGIC_VECTOR (6 downto 0) := (others => '0');
    signal m1_wlen, m2_wlen       : unsigned (2 downto 0) := (others => '0');
    signal m1_rlen, m2_rlen       : unsigned (2 downto 0) := (others => '0');
    signal m1_wdata, m2_wdata     : STD_LOGIC_VECTOR (39 downto 0) := (others => '0');
    signal m1_busy, m2_busy       : STD_LOGIC;
    signal m1_done, m2_done       : STD_LOGIC;
    signal m1_nack, m2_nack       : STD_LOGIC;
    signal m1_lost, m2_lost       : STD_LOGIC;
    signal m1_rdata, m2_rdata     : STD_LOGIC_VECTOR (31 downto 0);
    signal m1_scl_l, m1_sda_l     : STD_LOGIC;
    signal m2_scl_l, m2_sda_l     : STD_LOGIC;

    signal s1_sda_l, s2_sda_l     : STD_LOGIC;
    signal s1_we, s2_we           : STD_LOGIC;
    signal s1_wreg, s2_wreg       : STD_LOGIC_VECTOR (7 downto 0);
    signal s1_wdat, s2_wdat       : STD_LOGIC_VECTOR (7 downto 0);
    signal s1_rreg, s2_rreg       : STD_LOGIC_VECTOR (7 downto 0);
    signal s1_rdat, s2_rdat       : STD_LOGIC_VECTOR (7 downto 0);
    signal s1_sel, s2_sel         : STD_LOGIC;
    signal regs1, regs2           : regs_type;
begin
    ---------------------------------------------------------------- 匯流排
    scl <= 'H';
    sda <= 'H';
    scl <= '0' when m1_scl_l = '1' else 'Z';
    scl <= '0' when m2_scl_l = '1' else 'Z';
    sda <= '0' when m1_sda_l = '1' else 'Z';
    sda <= '0' when m2_sda_l = '1' else 'Z';
    sda <= '0' when s1_sda_l = '1' else 'Z';
    sda <= '0' when s2_sda_l = '1' else 'Z';

    scl_i <= '0' when scl = '0' else '1';
    sda_i <= '0' when sda = '0' else '1';

    m1: entity work.i2c_master
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT )
        port map ( CLK => CLK, RST => RST, go => m1_go, addr => m1_addr, wlen => m1_wlen,
                   wdata => m1_wdata, rlen => m1_rlen, busy => m1_busy, done => m1_done,
                   nack => m1_nack, lost => m1_lost, rdata => m1_rdata,
                   scl_in => scl_i, sda_in => sda_i, scl_low => m1_scl_l, sda_low => m1_sda_l );

    m2: entity work.i2c_master
        generic map ( QUARTER => QUARTER, FILT => FILT, TOUT => TOUT )
        port map ( CLK => CLK, RST => RST, go => m2_go, addr => m2_addr, wlen => m2_wlen,
                   wdata => m2_wdata, rlen => m2_rlen, busy => m2_busy, done => m2_done,
                   nack => m2_nack, lost => m2_lost, rdata => m2_rdata,
                   scl_in => scl_i, sda_in => sda_i, scl_low => m2_scl_l, sda_low => m2_sda_l );

    s1: entity work.i2c_slave
        generic map ( ADDR => 16#42#, FILT => FILT, TOUT => TOUT )
        port map ( CLK => CLK, RST => RST, scl_in => scl_i, sda_in => sda_i, sda_low => s1_sda_l,
                   wr_en => s1_we, wr_reg => s1_wreg, wr_data => s1_wdat,
                   rd_reg => s1_rreg, rd_data => s1_rdat, sel => s1_sel );

    s2: entity work.i2c_slave
        generic map ( ADDR => 16#43#, FILT => FILT, TOUT => TOUT )
        port map ( CLK => CLK, RST => RST, scl_in => scl_i, sda_in => sda_i, sda_low => s2_sda_l,
                   wr_en => s2_we, wr_reg => s2_wreg, wr_data => s2_wdat,
                   rd_reg => s2_rreg, rd_data => s2_rdat, sel => s2_sel );

    -- 0x10..0x13 預先放已知值, 讀取測試用
    regs1_proc: process(CLK, RST)
        begin
            if RST = '0' then
                regs1 <= (16#10# => x"11", 16#11# => x"22", 16#12# => x"33", 16#13# => x"44",
                          others => x"00");
            elsif CLK'event and CLK = '1' then
                if s1_we = '1' then
                    regs1(to_integer(unsigned(s1_wreg(4 downto 0)))) <= s1_wdat;
                end if;
            end if;
        end process;

    regs2_proc: process(CLK, RST)
        begin
            if RST = '0' then
                regs2 <= (others => x"00");
            elsif CLK'event and CLK = '1' then
                if s2_we = '1' then
                    regs2(to_integer(unsigned(s2_wreg(4 downto 0)))) <= s2_wdat;
                end if;
            end if;
        end process;

    s1_rdat <= regs1(to_integer(unsigned(s1_rreg(4 downto 0))));
    s2_rdat <= regs2(to_integer(unsigned(s2_rreg(4 downto 0))));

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
        variable errors : integer := 0;
        variable d1, d2 : boolean;
        variable r1, r2 : boolean;
        variable arbs   : integer := 0;
        variable v      : STD_LOGIC_VECTOR (7 downto 0);

        procedure check(ok : boolean; msg : string) is
            begin
                if not ok then
                    report "FAIL: " & msg severity error;
                    errors := errors + 1;
                end if;
            end procedure;

        -- 兩個 master 都等到 done (只開一個的話另一個旗標一開始就設好)
        procedure wait_done(w1, w2 : boolean) is
            begin
                d1 := not w1;
                d2 := not w2;
                while not (d1 and d2) loop
                    wait until CLK'event and CLK = '1';
                    if m1_done = '1' then
                        d1 := true;
                    end if;
                    if m2_done = '1' then
                        d2 := true;
                    end if;
                end loop;
            end procedure;
        begin
            wait for CLK_PERIOD * 5;
            RST <= '1';
            wait for CLK_PERIOD * 50;
            wait until CLK'event and CLK = '1';

            -- 1. 寫 0x42: 位址 0x05, 資料 5A C3
            m1_addr  <= "1000010";
            m1_wlen  <= to_unsigned(3, 3);
            m1_wdata <= x"055AC30000";
            m1_rlen  <= to_unsigned(0, 3);
            m1_go    <= '1';
            wait until CLK'event and CLK = '1';
            m1_go    <= '0';
            wait_done(true, false);
            check(m1_nack = '0' and m1_lost = '0', "1: write nack/lost");
            wait until CLK'event and CLK = '1';
            check(regs1(5) = x"5A" and regs1(6) = x"C3", "1: slave registers");

            -- 讀回
            m1_wlen  <= to_unsigned(1, 3);
            m1_wdata <= x"0500000000";
            m1_rlen  <= to_unsigned(2, 3);
            m1_go    <= '1';
            wait until CLK'event and CLK = '1';
            m1_go    <= '0';
            wait_done(true, false);
            check(m1_nack = '0' and m1_rdata(31 downto 16) = x"5AC3", "1: read back");

            -- 2. 不存在的位址
            m1_addr  <= "1010101";
            m1_wlen  <= to_unsigned(2, 3);
            m1_wdata <= x"0077_000000";
            m1_rlen  <= to_unsigned(0, 3);
            m1_go    <= '1';
            wait until CLK'event and CLK = '1';
            m1_go    <= '0';
            wait_done(true, false);
            check(m1_nack = '1', "2: no slave must NACK");

            -- 3. 同時開始, 同一個 slave
            m1_addr  <= "1000010";
            m1_wlen  <= to_unsigned(2, 3);
            m1_wdata <= x"0011000000";
            m1_rlen  <= to_unsigned(0, 3);
            m2_addr  <= "1000010";
            m2_wlen  <= to_unsigned(1, 3);
            m2_wdata <= x"1000000000";
            m2_rlen  <= to_unsigned(2, 3);
            m1_go    <= '1';
            m2_go    <= '1';
            wait until CLK'event and CLK = '1';
            m1_go    <= '0';
            m2_go    <= '0';
            wait_done(true, true);
            check(m1_lost = '0' and m1_nack = '0', "3: winner M1 must finish cleanly");
            check(m2_lost = '1', "3: M2 must lose arbitration");
            wait until CLK'event and CLK = '1';
            check(regs1(0) = x"11", "3: winner data reached slave");
            m2_go <= '1';
            wait until CLK'event and CLK = '1';
            m2_go <= '0';
            wait_done(false, true);
            check(m2_lost = '0' and m2_nack = '0' and m2_rdata(31 downto 16) = x"1122", "3: M2 retry");

            -- 4. 同時開始, 不同 slave: 0x42 比 0x43 小, M1 贏
            m1_wdata <= x"01AA000000";
            m2_addr  <= "1000011";
            m2_wlen  <= to_unsigned(2, 3);
            m2_wdata <= x"00BB000000";
            m2_rlen  <= to_unsigned(0, 3);
            m1_go    <= '1';
            m2_go    <= '1';
            wait until CLK'event and CLK = '1';
            m1_go    <= '0';
            m2_go    <= '0';
            wait_done(true, true);
            check(m1_lost = '0' and m2_lost = '1', "4: address arbitration");
            wait until CLK'event and CLK = '1';
            check(regs1(1) = x"AA" and regs2(0) = x"00", "4: only winner wrote");
            m2_go <= '1';
            wait until CLK'event and CLK = '1';
            m2_go <= '0';
            wait_done(false, true);
            wait until CLK'event and CLK = '1';
            check(m2_lost = '0' and regs2(0) = x"BB", "4: M2 retry wrote 0x43");

            -- 5. 讀 4 byte
            m1_addr  <= "1000010";
            m1_wlen  <= to_unsigned(1, 3);
            m1_wdata <= x"1000000000";
            m1_rlen  <= to_unsigned(4, 3);
            m1_go    <= '1';
            wait until CLK'event and CLK = '1';
            m1_go    <= '0';
            wait_done(true, false);
            check(m1_nack = '0' and m1_rdata = x"11223344", "5: 4-byte read");

            -- 5b. 寫滿 5 byte (暫存器位址 + 4 個資料, 記分橋就是這樣寫 0x43)
            m1_wlen  <= to_unsigned(5, 3);
            m1_wdata <= x"08A1B2C3D4";
            m1_rlen  <= to_unsigned(0, 3);
            m1_go    <= '1';
            wait until CLK'event and CLK = '1';
            m1_go    <= '0';
            wait_done(true, false);
            wait until CLK'event and CLK = '1';
            check(m1_nack = '0' and regs1(8) = x"A1" and regs1(9) = x"B2" and
                  regs1(10) = x"C3" and regs1(11) = x"D4", "5b: 5-byte write");

            -- 6. 錯開 3 拍開始: 兩個 SCL 相位不同, 靠時脈同步併成一個; 暫存器 0x02 / 0x03 在最後一個 bit 分勝負
            m1_wlen  <= to_unsigned(2, 3);
            m1_wdata <= x"0277000000";
            m1_rlen  <= to_unsigned(0, 3);
            m2_addr  <= "1000010";
            m2_wdata <= x"0388000000";
            m1_go    <= '1';
            wait until CLK'event and CLK = '1';
            m1_go    <= '0';
            wait for CLK_PERIOD * 2;
            wait until CLK'event and CLK = '1';
            m2_go    <= '1';
            wait until CLK'event and CLK = '1';
            m2_go    <= '0';
            wait_done(true, true);
            check(m1_lost = '0' and m1_nack = '0' and m2_lost = '1', "6: offset start arbitration");
            m2_go <= '1';
            wait until CLK'event and CLK = '1';
            m2_go <= '0';
            wait_done(false, true);
            wait until CLK'event and CLK = '1';
            check(regs1(2) = x"77" and regs1(3) = x"88", "6: both writes landed");

            -- 7. 兩邊的值每輪都不同, 上一輪留下的資料才不會被當成這一輪寫成功
            m1_addr <= "1000010";
            m2_addr <= "1000011";
            m1_wlen <= to_unsigned(2, 3);
            m2_wlen <= to_unsigned(2, 3);
            m1_rlen <= to_unsigned(0, 3);
            m2_rlen <= to_unsigned(0, 3);
            for off in -4 * QUARTER to 4 * QUARTER loop
                v := STD_LOGIC_VECTOR(to_unsigned(off + 128, 8));
                m1_wdata <= x"04" & v & x"000000";
                m2_wdata <= x"04" & not v & x"000000";
                for t in 0 to 4 * QUARTER loop
                    m1_go <= '0';
                    m2_go <= '0';
                    if (off >= 0 and t = 0) or (off < 0 and t = -off) then
                        m1_go <= '1';
                    end if;
                    if (off <= 0 and t = 0) or (off > 0 and t = off) then
                        m2_go <= '1';
                    end if;
                    wait until CLK'event and CLK = '1';
                end loop;
                m1_go <= '0';
                m2_go <= '0';
                wait_done(true, true);
                r1 := m1_lost = '1';
                r2 := m2_lost = '1';
                check((r1 or m1_nack = '0') and (r2 or m2_nack = '0'), "7: NACK at offset " & integer'image(off));
                check(not (r1 and r2), "7: both lost at offset " & integer'image(off));
                if r1 or r2 then
                    arbs := arbs + 1;
                    if r1 then
                        m1_go <= '1';
                    end if;
                    if r2 then
                        m2_go <= '1';
                    end if;
                    wait until CLK'event and CLK = '1';
                    m1_go <= '0';
                    m2_go <= '0';
                    wait_done(r1, r2);
                end if;
                wait for CLK_PERIOD * 2;
                wait until CLK'event and CLK = '1';
                check(regs1(4) = v and regs2(4) = not v, "7: data wrong at offset " & integer'image(off));
                wait for CLK_PERIOD * 4 * QUARTER;
                wait until CLK'event and CLK = '1';
            end loop;
            report "7: arbitrations " & integer'image(arbs) severity note;
            check(arbs > 0, "7: sweep never produced an arbitration");

            wait for CLK_PERIOD * 100;
            check(scl_i = '1' and sda_i = '1', "bus must be released at the end");

            if errors = 0 then
                report "i2c_tb PASS" severity note;
            else
                report "i2c_tb FAILED: " & integer'image(errors) & " errors" severity error;
            end if;
            done <= true;
            wait;
        end process;
end Behavioral;
