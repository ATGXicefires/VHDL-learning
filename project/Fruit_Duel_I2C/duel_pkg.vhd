----------------------------------------------------------------------------------
-- Package Name: duel_pkg
-- Description: 雙板合成水果對戰的共用常數: I2C 位址 / 暫存器、對戰狀態、攻擊表
--   尺寸、水果、字型、按鈕 bit 沿用 ../Fruit_Merge_I2C/fm_pkg.vhd
----------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fm_pkg.all;

package duel_pkg is
    -- 兩塊板燒同一個 bitstream, 位址由 SW0 選; 只差最低 bit, 所以兩個 master 同時起跑時一定在位址 byte 就分出勝負
    constant P1_ADDR  : integer := 16#42#;
    constant P2_ADDR  : integer := 16#43#;

    -- 累計在前、狀態在後: 收方看到狀態 byte 才一起更新, 這時累計一定已經是同一筆的新值
    constant REG_TOTAL : integer := 16#00#;
    constant REG_STATE : integer := 16#01#;
    constant REG_VIEW  : integer := 16#10#;                        -- 讀: 分數高 / 低, {警戒, 滿, 00, 最高等級}, 顆數

    subtype duel_state is STD_LOGIC_VECTOR (2 downto 0);
    constant G_WAIT  : duel_state := "000";                        -- 剛開機 / 對方離開; 必須是 0, 對方重置後送出的就是它
    constant G_READY : duel_state := "001";
    constant G_PLAY  : duel_state := "010";
    constant G_LOSE  : duel_state := "011";
    constant G_WIN   : duel_state := "100";

    -- index = 相碰那兩顆的等級 (合成結果是 index + 1); L0 ~ L3 到處都是, 合成它們不算攻擊
    constant ATTACK : int_arr (0 to NLV - 1) := (0, 0, 0, 1, 1, 2, 2, 3, 4, 6);
end duel_pkg;
