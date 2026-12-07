----------------------------------------------------------------------------------
-- Module Name: fm_top - Behavioral
-- Description: LAB 8 I2C: 合成水果小遊戲 (單板 I2C, 2 master + 2 slave), 經板上 HDMI 輸出 1024x768 @ 60 Hz
--   HDMI 的部分 (hdmi_422、adv7511_cfg、ODDR 轉送像素時脈、設定成功前影像腳高阻抗) 和 Pong_HDMI 一樣,
--     那一版已經上板驗證過; 注意 ADV7511 的設定 I2C (AA18 / Y16) 是另一條匯流排, 和 LAB 8 的匯流排無關
--   LAB 8 的 I2C 匯流排拉到 JA2 (Pi-CON, bank 13, 3.3 V), 只會拉低或放開 (open-drain), 高電位靠上拉:
--     master 側 SCL = JA2-19 (Y11), SDA = JA2-21 (Y10)
--     slave 側  SCL = JA2-23 (AB6), SDA = JA2-24 (AB4)
--     兩條杜邦線 19-23、21-24 接起來就是一條完整的匯流排; 示波器 / 邏輯分析儀接 19、21, 地線接 JA2-20
--     不接線時撥 SW3 (內部迴路) 也能玩
--   開關: SW7 = RST (上 = 運作), SW0 波形凍結, SW1 只抓仲裁, SW2 M2 錯開, SW3 內部迴路, SW4 LED 頁
--   按鈕: L / R 移動, C 放下, U 重開 (經 M1 走 I2C 寫進遊戲 slave)
--   LED: SW4 = 0 時是分數低 8 bit (記分板 slave 0x43 收到的, 證明資料走過 I2C)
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
           sw       : in    STD_LOGIC_VECTOR (4 downto 0);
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
           hdmi_sda : inout STD_LOGIC);
end fm_top;

architecture Behavioral of fm_top is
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
                   stat     => stat );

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
    led <= score_lo when sw(4) = '0' else
           hpd & cfg_ok & stat & locked;
end Behavioral;
