----------------------------------------------------------------------------------
-- Module Name: duel_top - Behavioral
-- Description: 雙板合成水果對戰的頂層; EGO-XZ7 和 ZedBoard 用到的腳位完全相同, 兩塊燒同一個 bitstream, SW0 選玩家
--   只用 PL (沒有 Zynq PS): 接 ZedBoard 的那台電腦只需要一個 .bit
--   板間 I2C 是 open-drain: 只拉低或放開, 不管兩塊怎麼設定都不會有一邊推高、一邊拉低
--   HDMI 路徑 (hdmi_422、adv7511_cfg、ODDR 轉送時脈) 和 ../Fruit_Merge_I2C/fm_top.vhd 相同
--   LED: SW4 = 0 排隊的垃圾有幾顆就亮幾顆; SW4 = 1 狀態
--        LD7 偵測到螢幕, LD6 ADV7511 設定完成, LD5 剛輸掉仲裁, LD4 對方有回 ACK, LD3 收得到對方,
--        LD2 SDA 電位, LD1 SCL 電位, LD0 時脈鎖定
--   CLK_INVERT: HDMI 畫面有雜點時改成 true, 時脈和資料的相位差半個週期
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
library UNISIM;
use UNISIM.vcomponents.all;

entity duel_top is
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
           link_scl : inout STD_LOGIC;
           link_sda : inout STD_LOGIC;
           hdmi_clk : out   STD_LOGIC;
           hdmi_d   : out   STD_LOGIC_VECTOR (15 downto 0);
           hdmi_de  : out   STD_LOGIC;
           hdmi_hs  : out   STD_LOGIC;
           hdmi_vs  : out   STD_LOGIC;
           hdmi_scl : out   STD_LOGIC;
           hdmi_sda : inout STD_LOGIC);
end duel_top;

architecture Behavioral of duel_top is
    signal pix_clk          : STD_LOGIC;
    signal locked           : STD_LOGIC;
    signal core_rst         : STD_LOGIC;
    signal btn              : STD_LOGIC_VECTOR (4 downto 0);
    signal scl_low, sda_low : STD_LOGIC;
    signal scl_in, sda_in   : STD_LOGIC;
    signal r4, g4, b4       : STD_LOGIC_VECTOR (3 downto 0);
    signal hs, vs, de       : STD_LOGIC;
    signal pend_bar         : STD_LOGIC_VECTOR (7 downto 0);
    signal stat             : STD_LOGIC_VECTOR (4 downto 0);
    signal hd               : STD_LOGIC_VECTOR (15 downto 0);
    signal hde, hhs, hvs    : STD_LOGIC;
    signal clk_d1, clk_d2   : STD_LOGIC;
    signal clk_fwd          : STD_LOGIC;
    signal cfg_ok           : STD_LOGIC;
    signal hpd              : STD_LOGIC;
    signal vid_en           : STD_LOGIC;
begin
    clocks: entity work.clk65
        port map ( CLK     => CLK,
                   pix_clk => pix_clk,
                   locked  => locked );

    -- MMCM 鎖定前像素時脈不穩, 讓核心保持重置 (這時兩條線都是放開的, 不會卡住對方)
    core_rst <= RST and locked;

    -- vga_pkg 的 BTN_* 順序: C U D L R
    btn <= btn_r & btn_l & btn_d & btn_u & btn_c;

    link_scl <= '0' when scl_low = '1' else 'Z';
    link_sda <= '0' when sda_low = '1' else 'Z';
    scl_in   <= '0' when link_scl = '0' else '1';
    sda_in   <= '0' when link_sda = '0' else '1';

    core: entity work.duel_core
        port map ( CLK      => pix_clk,
                   RST      => core_rst,
                   sw       => sw,
                   btn      => btn,
                   scl_low  => scl_low,
                   sda_low  => sda_low,
                   scl_in   => scl_in,
                   sda_in   => sda_in,
                   vga_r    => r4,
                   vga_g    => g4,
                   vga_b    => b4,
                   vga_hs   => hs,
                   vga_vs   => vs,
                   de       => de,
                   pend_bar => pend_bar,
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

    -- ADV7511 回應之前影像腳都是高阻抗: 萬一這塊板的 HDMI 接法不同, 不會和別的輸出對推
    hdmi_clk <= clk_fwd when vid_en = '1' else 'Z';
    hdmi_d   <= hd      when vid_en = '1' else (others => 'Z');
    hdmi_de  <= hde     when vid_en = '1' else 'Z';
    hdmi_hs  <= hhs     when vid_en = '1' else 'Z';
    hdmi_vs  <= hvs     when vid_en = '1' else 'Z';

    -- LED 頁只是給人看的, 直接用開關不必同步
    led <= pend_bar when sw(4) = '0' else hpd & cfg_ok & stat & locked;
end Behavioral;
