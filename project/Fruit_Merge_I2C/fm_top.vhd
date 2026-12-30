----------------------------------------------------------------------------------
-- Module Name: fm_top - Behavioral
-- Description: LAB 8 I2C: 合成水果小遊戲 (單板 I2C), 經板上 HDMI 輸出 1024x768 @ 60 Hz
--   匯流排上: 自己寫的 3 個 master (M1、M2、M3) + 2 個 slave (0x42、0x43),
--             加上 Zynq PS 的 2 個硬體 I2C 控制器 (Xilinx 做在晶片裡, 不是自己寫的) 當裁判:
--               PS I2C0 = master: 讀 0x42 / 0x43 的 ID 和分數, 把電腦鍵盤的指令寫進 0x42 (驗證自己的 slave)
--               PS I2C1 = slave 0x50: 收 M3 寫的分數, 回終端機上打的值 (驗證自己的 master)
--             PS 的程式在 ps_app/main.c, 結果經板上 USB-UART 印到電腦
--   PS 寫暫存器: PS --AXI GP0--> Xilinx AXI APB Bridge --APB--> apb_regs (自己寫的 APB slave, 2 個暫存器)
--             -> M4 (自己寫的 I2C master) --I2C--> LED slave 0x44 (2 個暫存器) -> LED (SW5 + SW4)
--             AXI / APB 的時脈是 pix_clk (接到 PS 的 M_AXI_GP0_ACLK), 和 fm_core 同一個時脈
--   HDMI 的部分 (hdmi_422、adv7511_cfg、ODDR 轉送像素時脈、設定成功前影像腳高阻抗) 和 Pong_HDMI 一樣,
--     那一版已經上板驗證過; 注意 ADV7511 的設定 I2C (AA18 / Y16) 是另一條匯流排, 和 LAB 8 的匯流排無關
--   LAB 8 的 I2C 匯流排拉到 JA2 (Pi-CON, bank 13, 3.3 V), 只會拉低或放開 (open-drain), 高電位靠上拉:
--     master 側 SCL = JA2-19 (Y11), SDA = JA2-21 (Y10)
--     slave 側  SCL = JA2-23 (AB6), SDA = JA2-24 (AB4)
--     兩條杜邦線 19-23、21-24 接起來就是一條完整的匯流排; 示波器 / 邏輯分析儀接 19、21, 地線接 JA2-20
--     PS 側 SCL = JA2-26 (AB7), SDA = JA2-28 (W6): 再用杜邦線接 26-19、28-21, PS 才在匯流排上
--       (PS 不經過內部迴路: 一定要靠實體的線, 拔線時 PS 才真的離開匯流排, 拔線測試才有意義)
--     不接線時撥 SW3 (內部迴路) 也能玩
--   開關: SW7 = RST (上 = 運作), SW0 波形凍結, SW1 只抓仲裁, SW2 M2 錯開, SW3 內部迴路, SW4 / SW5 LED 頁
--   按鈕: L / R 移動, C 放下, U 重開 (經 M1 走 I2C 寫進遊戲 slave)
--   LED: SW5 = 1、SW4 = 1 時是 LED slave 0x44 的 LED (PS 經 APB 寫的值, 走 M4 和 I2C 過來)
--        SW5 = 1、SW4 = 0 時是 M3 從 PS slave 0x50 讀回的值 (終端機上打的 2 位 hex)
--        SW4 = 0 時是分數低 8 bit (記分板 slave 0x43 收到的, 證明資料走過 I2C)
--        SW4 = 1 時 LD0 MMCM 鎖定, LD1 M1 NACK, LD2 M2 NACK, LD3 剛發生仲裁, LD4 遊戲結束, LD5 警戒,
--                   LD6 ADV7511 設定完成, LD7 偵測到 HDMI 螢幕
--
--   CLK_INVERT: 把轉送給 ADV7511 的像素時脈反相; 畫面有雜點或閃爍時才改成 true
--
--   規定: 1 個 process 只更動 1 個訊號
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;

library UNISIM;
use UNISIM.vcomponents.all;

entity fm_top is
    Generic ( CLK_INVERT : boolean := false );
    Port ( CLK      : in    STD_LOGIC;
           RST      : in    STD_LOGIC;
           sw       : in    STD_LOGIC_VECTOR (5 downto 0);
           btn_c    : in    STD_LOGIC;
           btn_u    : in    STD_LOGIC;
           btn_d    : in    STD_LOGIC;
           btn_l    : in    STD_LOGIC;
           btn_r    : in    STD_LOGIC;
           led      : out   STD_LOGIC_VECTOR (7 downto 0);
           i2c_mscl : inout STD_LOGIC;
           i2c_msda : inout STD_LOGIC;
           i2c_sscl : in    STD_LOGIC;
           i2c_ssda : inout STD_LOGIC;
           hdmi_clk : out   STD_LOGIC;
           hdmi_d   : out   STD_LOGIC_VECTOR (15 downto 0);
           hdmi_de  : out   STD_LOGIC;
           hdmi_hs  : out   STD_LOGIC;
           hdmi_vs  : out   STD_LOGIC;
           hdmi_scl : out   STD_LOGIC;
           hdmi_sda : inout STD_LOGIC;
           ps_scl   : inout STD_LOGIC;
           ps_sda   : inout STD_LOGIC;
           -- Zynq PS 的固定腳 (DDR、MIO), 腳位由 PS IP 自己約束
           DDR_addr          : inout STD_LOGIC_VECTOR (14 downto 0);
           DDR_ba            : inout STD_LOGIC_VECTOR (2 downto 0);
           DDR_cas_n         : inout STD_LOGIC;
           DDR_ck_n          : inout STD_LOGIC;
           DDR_ck_p          : inout STD_LOGIC;
           DDR_cke           : inout STD_LOGIC;
           DDR_cs_n          : inout STD_LOGIC;
           DDR_dm            : inout STD_LOGIC_VECTOR (3 downto 0);
           DDR_dq            : inout STD_LOGIC_VECTOR (31 downto 0);
           DDR_dqs_n         : inout STD_LOGIC_VECTOR (3 downto 0);
           DDR_dqs_p         : inout STD_LOGIC_VECTOR (3 downto 0);
           DDR_odt           : inout STD_LOGIC;
           DDR_ras_n         : inout STD_LOGIC;
           DDR_reset_n       : inout STD_LOGIC;
           DDR_we_n          : inout STD_LOGIC;
           FIXED_IO_ddr_vrn  : inout STD_LOGIC;
           FIXED_IO_ddr_vrp  : inout STD_LOGIC;
           FIXED_IO_mio      : inout STD_LOGIC_VECTOR (53 downto 0);
           FIXED_IO_ps_clk   : inout STD_LOGIC;
           FIXED_IO_ps_porb  : inout STD_LOGIC;
           FIXED_IO_ps_srstb : inout STD_LOGIC);
end fm_top;

architecture Behavioral of fm_top is
    -- block design (tools/create_project.tcl 產生), 只有 Zynq PS
    component ps_bd is
        port ( DDR_addr          : inout STD_LOGIC_VECTOR (14 downto 0);
               DDR_ba            : inout STD_LOGIC_VECTOR (2 downto 0);
               DDR_cas_n         : inout STD_LOGIC;
               DDR_ck_n          : inout STD_LOGIC;
               DDR_ck_p          : inout STD_LOGIC;
               DDR_cke           : inout STD_LOGIC;
               DDR_cs_n          : inout STD_LOGIC;
               DDR_dm            : inout STD_LOGIC_VECTOR (3 downto 0);
               DDR_dq            : inout STD_LOGIC_VECTOR (31 downto 0);
               DDR_dqs_n         : inout STD_LOGIC_VECTOR (3 downto 0);
               DDR_dqs_p         : inout STD_LOGIC_VECTOR (3 downto 0);
               DDR_odt           : inout STD_LOGIC;
               DDR_ras_n         : inout STD_LOGIC;
               DDR_reset_n       : inout STD_LOGIC;
               DDR_we_n          : inout STD_LOGIC;
               FIXED_IO_ddr_vrn  : inout STD_LOGIC;
               FIXED_IO_ddr_vrp  : inout STD_LOGIC;
               FIXED_IO_mio      : inout STD_LOGIC_VECTOR (53 downto 0);
               FIXED_IO_ps_clk   : inout STD_LOGIC;
               FIXED_IO_ps_porb  : inout STD_LOGIC;
               FIXED_IO_ps_srstb : inout STD_LOGIC;
               ps_i2c0_scl_i     : in    STD_LOGIC;
               ps_i2c0_scl_o     : out   STD_LOGIC;
               ps_i2c0_scl_t     : out   STD_LOGIC;
               ps_i2c0_sda_i     : in    STD_LOGIC;
               ps_i2c0_sda_o     : out   STD_LOGIC;
               ps_i2c0_sda_t     : out   STD_LOGIC;
               ps_i2c1_scl_i     : in    STD_LOGIC;
               ps_i2c1_scl_o     : out   STD_LOGIC;
               ps_i2c1_scl_t     : out   STD_LOGIC;
               ps_i2c1_sda_i     : in    STD_LOGIC;
               ps_i2c1_sda_o     : out   STD_LOGIC;
               ps_i2c1_sda_t     : out   STD_LOGIC;
               apb_clk           : in    STD_LOGIC;
               apb_resetn        : in    STD_LOGIC;
               apb_paddr         : out   STD_LOGIC_VECTOR (31 downto 0);
               apb_penable       : out   STD_LOGIC;
               apb_prdata        : in    STD_LOGIC_VECTOR (31 downto 0);
               apb_pready        : in    STD_LOGIC_VECTOR (0 to 0);
               apb_psel          : out   STD_LOGIC_VECTOR (0 to 0);
               apb_pslverr       : in    STD_LOGIC_VECTOR (0 to 0);
               apb_pwdata        : out   STD_LOGIC_VECTOR (31 downto 0);
               apb_pwrite        : out   STD_LOGIC );
    end component;

    signal pix_clk    : STD_LOGIC;
    signal locked     : STD_LOGIC;
    signal core_rst   : STD_LOGIC;
    signal btn        : STD_LOGIC_VECTOR (4 downto 0);
    signal m_scl_o    : STD_LOGIC;
    signal m_sda_o    : STD_LOGIC;
    signal s_sda_o    : STD_LOGIC;
    signal m_scl_i    : STD_LOGIC;
    signal m_sda_i    : STD_LOGIC;
    signal s_scl_i    : STD_LOGIC;
    signal s_sda_i    : STD_LOGIC;
    signal r4, g4, b4 : STD_LOGIC_VECTOR (3 downto 0);
    signal hs, vs, de : STD_LOGIC;
    signal score_lo   : STD_LOGIC_VECTOR (7 downto 0);
    signal stat       : STD_LOGIC_VECTOR (4 downto 0);
    signal hd         : STD_LOGIC_VECTOR (15 downto 0);
    signal hde        : STD_LOGIC;
    signal hhs, hvs   : STD_LOGIC;
    signal clk_d1     : STD_LOGIC;
    signal clk_d2     : STD_LOGIC;
    signal clk_fwd    : STD_LOGIC;
    signal cfg_ok     : STD_LOGIC;
    signal hpd        : STD_LOGIC;
    signal vid_en     : STD_LOGIC;
    signal ps_val     : STD_LOGIC_VECTOR (7 downto 0);
    signal p0_scl_o, p0_scl_t, p0_sda_o, p0_sda_t : STD_LOGIC;
    signal p1_scl_o, p1_scl_t, p1_sda_o, p1_sda_t : STD_LOGIC;
    signal p_scl_low  : STD_LOGIC;
    signal p_sda_low  : STD_LOGIC;
    signal p_scl_i    : STD_LOGIC;
    signal p_sda_i    : STD_LOGIC;
    signal paddr      : STD_LOGIC_VECTOR (31 downto 0);
    signal pwdata     : STD_LOGIC_VECTOR (31 downto 0);
    signal prdata     : STD_LOGIC_VECTOR (31 downto 0);
    signal psel       : STD_LOGIC_VECTOR (0 to 0);
    signal pready     : STD_LOGIC_VECTOR (0 to 0);
    signal pslverr    : STD_LOGIC_VECTOR (0 to 0);
    signal penable    : STD_LOGIC;
    signal pwrite     : STD_LOGIC;
    signal led_go     : STD_LOGIC;
    signal led_d0     : STD_LOGIC_VECTOR (7 downto 0);
    signal led_d1     : STD_LOGIC_VECTOR (7 downto 0);
    signal m4_stat    : STD_LOGIC_VECTOR (31 downto 0);
    signal led44      : STD_LOGIC_VECTOR (7 downto 0);
begin
    clocks: entity work.clk65
        port map ( CLK     => CLK,
                   pix_clk => pix_clk,
                   locked  => locked );

    -- MMCM 鎖定前像素時脈不穩, 讓核心保持重置
    core_rst <= RST and locked;

    -- vga_pkg 的 BTN_* 順序: C U D L R
    btn <= btn_r & btn_l & btn_d & btn_u & btn_c;

    -- open-drain: 只推 0, 放開 (Z) 時由 PULLUP (和外接上拉) 拉高; 讀回的是腳位實際的電位
    i2c_mscl <= '0' when m_scl_o = '1' else 'Z';
    i2c_msda <= '0' when m_sda_o = '1' else 'Z';
    i2c_ssda <= '0' when s_sda_o = '1' else 'Z';
    m_scl_i  <= '0' when i2c_mscl = '0' else '1';
    m_sda_i  <= '0' when i2c_msda = '0' else '1';
    s_scl_i  <= '0' when i2c_sscl = '0' else '1';
    s_sda_i  <= '0' when i2c_ssda = '0' else '1';

    core: entity work.fm_core
        port map ( CLK      => pix_clk,
                   RST      => core_rst,
                   sw       => sw,
                   btn      => btn,
                   m_scl_o  => m_scl_o,
                   m_sda_o  => m_sda_o,
                   m_scl_i  => m_scl_i,
                   m_sda_i  => m_sda_i,
                   s_sda_o  => s_sda_o,
                   s_scl_i  => s_scl_i,
                   s_sda_i  => s_sda_i,
                   vga_r    => r4,
                   vga_g    => g4,
                   vga_b    => b4,
                   vga_hs   => hs,
                   vga_vs   => vs,
                   de       => de,
                   score_lo => score_lo,
                   ps_val   => ps_val,
                   led_go   => led_go,
                   led_d0   => led_d0,
                   led_d1   => led_d1,
                   m4_stat  => m4_stat,
                   led44    => led44,
                   stat     => stat );

    ---------------------------------------------------------------- PS 經 APB 寫的 2 個暫存器
    regs: entity work.apb_regs
        port map ( PCLK    => pix_clk,
                   PRESETn => locked,
                   PSEL    => psel(0),
                   PENABLE => penable,
                   PWRITE  => pwrite,
                   PADDR   => paddr,
                   PWDATA  => pwdata,
                   PRDATA  => prdata,
                   PREADY  => pready(0),
                   PSLVERR => pslverr(0),
                   status  => m4_stat,
                   reg0    => led_d0,
                   reg1    => led_d1,
                   wr      => led_go );

    ---------------------------------------------------------------- Zynq PS 的硬體 I2C
    -- EMIO: _T = 0 表示 PS 要推這條線, 推的值是 _O; I2C 的控制器只會推 0
    -- 兩個控制器在這裡 wired-AND 到同一組腳位 (JA2-26 / 28), 讀回來的都是腳位的實際電位
    p_scl_low <= '1' when (p0_scl_t = '0' and p0_scl_o = '0') or (p1_scl_t = '0' and p1_scl_o = '0') else '0';
    p_sda_low <= '1' when (p0_sda_t = '0' and p0_sda_o = '0') or (p1_sda_t = '0' and p1_sda_o = '0') else '0';
    ps_scl    <= '0' when p_scl_low = '1' else 'Z';
    ps_sda    <= '0' when p_sda_low = '1' else 'Z';
    p_scl_i   <= '0' when ps_scl = '0' else '1';
    p_sda_i   <= '0' when ps_sda = '0' else '1';

    ps: ps_bd
        port map ( DDR_addr          => DDR_addr,
                   DDR_ba            => DDR_ba,
                   DDR_cas_n         => DDR_cas_n,
                   DDR_ck_n          => DDR_ck_n,
                   DDR_ck_p          => DDR_ck_p,
                   DDR_cke           => DDR_cke,
                   DDR_cs_n          => DDR_cs_n,
                   DDR_dm            => DDR_dm,
                   DDR_dq            => DDR_dq,
                   DDR_dqs_n         => DDR_dqs_n,
                   DDR_dqs_p         => DDR_dqs_p,
                   DDR_odt           => DDR_odt,
                   DDR_ras_n         => DDR_ras_n,
                   DDR_reset_n       => DDR_reset_n,
                   DDR_we_n          => DDR_we_n,
                   FIXED_IO_ddr_vrn  => FIXED_IO_ddr_vrn,
                   FIXED_IO_ddr_vrp  => FIXED_IO_ddr_vrp,
                   FIXED_IO_mio      => FIXED_IO_mio,
                   FIXED_IO_ps_clk   => FIXED_IO_ps_clk,
                   FIXED_IO_ps_porb  => FIXED_IO_ps_porb,
                   FIXED_IO_ps_srstb => FIXED_IO_ps_srstb,
                   ps_i2c0_scl_i     => p_scl_i,
                   ps_i2c0_scl_o     => p0_scl_o,
                   ps_i2c0_scl_t     => p0_scl_t,
                   ps_i2c0_sda_i     => p_sda_i,
                   ps_i2c0_sda_o     => p0_sda_o,
                   ps_i2c0_sda_t     => p0_sda_t,
                   ps_i2c1_scl_i     => p_scl_i,
                   ps_i2c1_scl_o     => p1_scl_o,
                   ps_i2c1_scl_t     => p1_scl_t,
                   ps_i2c1_sda_i     => p_sda_i,
                   ps_i2c1_sda_o     => p1_sda_o,
                   ps_i2c1_sda_t     => p1_sda_t,
                   apb_clk           => pix_clk,
                   apb_resetn        => locked,
                   apb_paddr         => paddr,
                   apb_penable       => penable,
                   apb_prdata        => prdata,
                   apb_pready        => pready,
                   apb_psel          => psel,
                   apb_pslverr       => pslverr,
                   apb_pwdata        => pwdata,
                   apb_pwrite        => pwrite );

    conv: entity work.hdmi_422
        port map ( CLK  => pix_clk,
                   r    => r4,
                   g    => g4,
                   b    => b4,
                   de   => de,
                   hs   => hs,
                   vs   => vs,
                   d    => hd,
                   de_o => hde,
                   hs_o => hhs,
                   vs_o => hvs );

    cfg: entity work.adv7511_cfg
        port map ( CLK    => pix_clk,
                   RST    => core_rst,
                   scl    => hdmi_scl,
                   sda    => hdmi_sda,
                   cfg_ok => cfg_ok,
                   hpd    => hpd,
                   vid_en => vid_en );

    -- 用 ODDR 轉送時脈: 和資料一樣從 IOB 出去, 兩者的延遲才會一致
    clk_d1 <= '0' when CLK_INVERT else '1';
    clk_d2 <= not clk_d1;

    fwd: ODDR
        generic map ( DDR_CLK_EDGE => "OPPOSITE_EDGE",
                      INIT         => '0',
                      SRTYPE       => "SYNC" )
        port map ( Q  => clk_fwd,
                   C  => pix_clk,
                   CE => '1',
                   D1 => clk_d1,
                   D2 => clk_d2,
                   R  => '0',
                   S  => '0' );

    -- ADV7511 回應之前影像腳都是高阻抗 (見 adv7511_cfg 的說明)
    hdmi_clk <= clk_fwd when vid_en = '1' else 'Z';
    hdmi_d   <= hd      when vid_en = '1' else (others => 'Z');
    hdmi_de  <= hde     when vid_en = '1' else 'Z';
    hdmi_hs  <= hhs     when vid_en = '1' else 'Z';
    hdmi_vs  <= hvs     when vid_en = '1' else 'Z';

    -- LED 頁只是給人看的, 直接用開關不必同步
    led <= led44    when sw(5) = '1' and sw(4) = '1' else
           ps_val   when sw(5) = '1' else
           score_lo when sw(4) = '0' else
           hpd & cfg_ok & stat & locked;
end Behavioral;
