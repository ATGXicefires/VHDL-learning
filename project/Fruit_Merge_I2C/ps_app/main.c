/******************************************************************************
 * LAB 8 Fruit_Merge_I2C: Zynq PS 當「第三方裁判」(bare metal, 不用 Xilinx BSP)
 *
 * FPGA (PL) 那邊的 I2C master / slave 都是自己用 VHDL 寫的; 為了證明它們講的是標準 I2C,
 * 這裡改用 Zynq PS 裡 Xilinx 做在矽晶片上的硬體 I2C 控制器 (Cadence IP) 和它們溝通, 結果印到電腦終端機:
 *
 *   I2C0 = master:  每秒讀一次 (結果有變才印) 遊戲 slave 0x42 (ID 0x1F = A5, 0x10..0x13 = 分數、狀態、等級)
 *                   和記分板 slave 0x43 (ID 0x1F = 5C)          -> 驗證 FPGA 的 slave
 *                   電腦鍵盤按鍵 -> 寫 0x42 的遠端指令暫存器 0x01 -> 水果真的會動
 *   I2C1 = slave 0x50:  收 FPGA 的 M3 每個 frame 寫來的 4 byte (分數高、低、狀態、等級),
 *                   M3 來讀時回 reply (終端機上打的值)      -> 驗證 FPGA 的 master
 *                   FPGA 把 reply 的低 4 bit 當重力 (0 = 預設 6)  -> M3 讀到的值真的被遊戲用上
 *
 *   APB (路徑: PS -> 2 個暫存器 -> 自己的 I2C master -> slave -> LED):
 *                   PS 寫 0x43C0_0000 / 0x43C0_0004 = 經 M_AXI_GP0 -> Xilinx AXI APB Bridge -> FPGA 自己寫的 APB slave
 *                   的 REG0 / REG1; FPGA 的 M4 就把兩個值寫到 LED slave 0x44 -> 撥 SW5 + SW4 看 LED
 *                   PS 再用 I2C0 讀 0x44 的暫存器, 確認值真的走 I2C 到了 slave
 *
 * 兩個控制器走 EMIO, 在 fm_top 併成同一組腳位 JA2-26 (SCL) / 28 (SDA), 再用杜邦線接到 JA2-19 / 21
 * 終端機: 板上 USB-UART (UART1), 115200 8N1
 *   ← / → 或 A / D   游標左右          空白鍵   放下          R   重新開始
 *   # 再打 2 位 hex (例如 #7E)   改 0x50 回給 FPGA 的值 (撥 SW5 看 LED; 第 2 位 = 重力, #01 飄、#0F 重)
 *   L 再打 2 位 hex (例如 L5A)   經 APB 寫 REG0 -> M4 -> 0x44 的 LED (撥 SW5 + SW4 看)
 *   B                             切換 REG1 bit 0 (0x44 的 LED 閃爍)
 *
 * 為什麼直接寫暫存器、不用 Vitis 的 BSP 和 XIicPs 驅動:
 *   這台電腦的 Vitis 2026.1 缺 Zynq 的支援檔, 建不出 platform; 改用 Arm 官方的 arm-none-eabi-gcc 直接編
 *   (tools/build_ps.py)。控制器還是同一顆 Xilinx 的硬體, 暫存器的用法照 Zynq TRM 和 XIicPs 驅動的流程
 * 不用中斷: 主迴圈和 I2C0 每個等待迴圈都會呼叫 slave_service(), I2C1 被讀時 (控制器拉住 SCL 等資料)
 *   幾 µs 內就會回; 讀寫方向看 SR 的 RXRW, 流程同 Linux i2c-cadence 的 slave 模式
 ******************************************************************************/

#include <stdint.h>

typedef uint8_t  u8;
typedef uint32_t u32;

#define REG(a)          (*(volatile u32 *)(a))

/* ------------------------------------------------------------------ 時脈 (EGO-XZ7 preset)
 * CPU 666.7 MHz (6:2:1): CPU_1X = 111.1 MHz 給 I2C, global timer = CPU / 2 = 333.3 MHz */
#define TICKS_PER_SEC   333333333u
#define GTIMER          0xF8F00200u     /* 0 = 低 32 bit, 8 = 控制 */

/* ------------------------------------------------------------------ UART1 (板上 USB-UART) */
#define UART            0xE0001000u
#define U_CR            0x00u
#define U_MR            0x04u
#define U_BAUDGEN       0x18u
#define U_SR            0x2Cu
#define U_FIFO          0x30u
#define U_BAUDDIV       0x34u
#define U_SR_TXFULL     0x10u
#define U_SR_RXEMPTY    0x02u

/* ------------------------------------------------------------------ I2C (Cadence, Zynq TRM 附錄 B.16) */
#define I2C0            0xE0004000u     /* master */
#define I2C1            0xE0005000u     /* slave 0x50 */
#define I_CR            0x00u
#define I_SR            0x04u
#define I_ADDR          0x08u
#define I_DATA          0x0Cu
#define I_ISR           0x10u
#define I_TSIZE         0x14u
#define I_TO            0x1Cu
#define I_IDR           0x28u

#define CR_CLR_FIFO     0x40u
#define CR_HOLD         0x10u
#define CR_ACKEN        0x08u
#define CR_NEA          0x04u           /* 1 = 7 bit 位址 */
#define CR_MS           0x02u           /* 1 = master */
#define CR_RW           0x01u           /* 1 = master 讀 */
/* SCL = 111.1 MHz / (22 x (A+1) x (B+1)) = 111.1 MHz / (22 x 2 x 27) = 93.5 kHz (不超過 100 kHz) */
#define CR_DIV          ((1u << 14) | (26u << 8))

#define SR_BA           0x100u          /* 匯流排忙 */
#define SR_RXDV         0x20u
#define SR_RXRW         0x08u           /* slave: 1 = master 要讀 */

#define IXR_ARB_LOST    0x200u
#define IXR_RX_UNF      0x080u
#define IXR_TX_OVR      0x040u
#define IXR_RX_OVR      0x020u
#define IXR_TO          0x008u
#define IXR_NACK        0x004u
#define IXR_DATA        0x002u
#define IXR_COMP        0x001u
#define IXR_ALL         0x2FFu

/* ------------------------------------------------------------------ APB (FPGA 自己寫的 apb_regs) */
#define APB             0x43C00000u     /* create_project.tcl 指定的位址 */
#define A_REG0          0x00u           /* 讀寫: 0x44 暫存器 0 的值 (LED) */
#define A_REG1          0x04u           /* 讀寫: 0x44 暫存器 1 的值 (bit 0 閃爍) */
#define A_STAT          0x08u           /* 唯讀: 31..16 M4 成功次數, 1 上次 NACK, 0 忙 */
#define A_ID            0x0Cu           /* 唯讀: 0x41504231 "APB1" */
#define APB_ID          0x41504231u

#define PS_SLAVE_ADDR   0x50u
#define LED_ADDR        0x44u
#define GAME_ADDR       0x42u
#define SCORE_ADDR      0x43u
#define REG_REMOTE      0x01u
#define REG_SCORE       0x10u
#define REG_ID          0x1Fu

/* 遠端指令的 bit, 和 FPGA 的按鈕 byte 相同 (fm_pkg 的 B_*) */
#define B_C             0x01u
#define B_U             0x02u
#define B_L             0x08u
#define B_R             0x10u

#define ST_OK           0
#define ST_NACK         1
#define ST_ARB          2
#define ST_TIMEOUT      3
#define MAX_TRIES       20

/* -O2 有時會自己呼叫這兩個 (陣列初始化 / 結構複製); 不連 C 函式庫, 所以自己給 */
void *memset(void *d, int c, unsigned n)
{
    u8 *p = d;
    while (n--) *p++ = (u8)c;
    return d;
}

void *memcpy(void *d, const void *s, unsigned n)
{
    u8 *p = d;
    const u8 *q = s;
    while (n--) *p++ = *q++;
    return d;
}

/* ------------------------------------------------------------------ 時間 */

static u32 now(void)
{
    return REG(GTIMER + 0x0);
}

/* 32 bit 約 12.9 秒繞一圈, 只拿來量短的間隔, 用差值比較就不怕繞回 */
static int elapsed(u32 t0, u32 ticks)
{
    return (u32)(now() - t0) >= ticks;
}

/* ------------------------------------------------------------------ UART */

static void uart_init(void)
{
    /* ps7_init 已經設好 115200 8N1 (UART 時脈 100 MHz, CD 124, BDIV 6), 這裡再設一次, 不依賴它 */
    REG(UART + U_CR) = 0x28;                    /* TX / RX 關 */
    REG(UART + U_MR) = 0x20;                    /* 8 bit, 無同位, 1 stop */
    REG(UART + U_BAUDGEN) = 124;
    REG(UART + U_BAUDDIV) = 6;
    REG(UART + U_CR) = 0x117;                   /* 重置 TX / RX 路徑, 開 TX / RX, 不送 break */
}

static void slave_service(void);

/* UART 的 FIFO 只有 64 byte, 一次印長一點就要等好幾 ms; 等的時候照樣服務 I2C1,
 * 不然 M3 剛好來讀 0x50 時, I2C1 拉住 SCL 等資料會等到逾時, 整條匯流排跟著停 */
static void putch(char c)
{
    while (REG(UART + U_SR) & U_SR_TXFULL) {
        slave_service();
    }
    REG(UART + U_FIFO) = (u8)c;
}

static void puts_(const char *s)
{
    while (*s) {
        if (*s == '\n') putch('\r');
        putch(*s++);
    }
}

static void hex2(u32 v)
{
    static const char H[] = "0123456789ABCDEF";
    putch(H[(v >> 4) & 15]);
    putch(H[v & 15]);
}

static void dec(u32 v)
{
    char b[11];
    int n = 0;
    do {
        b[n++] = (char)('0' + v % 10);
        v /= 10;
    } while (v);
    while (n) putch(b[--n]);
}

static int getch(void)
{
    if (REG(UART + U_SR) & U_SR_RXEMPTY) return -1;
    return (int)(REG(UART + U_FIFO) & 0xFF);
}

/* ------------------------------------------------------------------ I2C1 = slave 0x50 */

static volatile u8 reply;               /* M3 來讀時回的值 */
static u32 s_wr_cnt, s_rd_cnt, s_err_cnt;
static u8  s_last[4];                   /* M3 最後寫來的 4 byte */
static u32 s_last_len;
static u8  rx_buf[4];
static u32 rx_n;

static void slave_init(void)
{
    REG(I2C1 + I_IDR) = IXR_ALL;                /* 不用中斷; ISR 的狀態位元照樣會設, 用輪詢的 */
    REG(I2C1 + I_CR) = CR_DIV | CR_ACKEN | CR_NEA | CR_CLR_FIFO;    /* MS = 0: slave */
    REG(I2C1 + I_TO) = 0xFF;                    /* 被讀時等資料的上限拉到最大 */
    REG(I2C1 + I_ADDR) = PS_SLAVE_ADDR;
    REG(I2C1 + I_ISR) = REG(I2C1 + I_ISR);
}

static void slave_service(void)
{
    u32 isr = REG(I2C1 + I_ISR);
    u32 sr;

    REG(I2C1 + I_ISR) = isr;
    sr = REG(I2C1 + I_SR);

    if (sr & SR_RXRW) {
        /* master 要讀: 控制器正拉住 SCL 等 FIFO 有資料
         * 等太久 (TO) 時控制器還是在等, DATA 不會再來一次: 照樣補上資料, 不能清 FIFO, 否則會永遠拉住 SCL */
        if (isr & (IXR_DATA | IXR_TO)) {
            REG(I2C1 + I_DATA) = reply;
            if (isr & IXR_DATA) s_rd_cnt++;
            if (isr & IXR_TO) s_err_cnt++;
        }
        isr &= ~IXR_TO;
    } else {
        /* master 在寫: 把收到的拿出來; STOP (COMP) 才算一筆結束 */
        while (REG(I2C1 + I_SR) & SR_RXDV) {
            u8 v = (u8)REG(I2C1 + I_DATA);
            if (rx_n < 4) rx_buf[rx_n] = v;
            rx_n++;
        }
        if ((isr & IXR_COMP) && rx_n > 0) {
            for (int k = 0; k < 4; k++) s_last[k] = rx_buf[k];
            s_last_len = rx_n;
            s_wr_cnt++;
            rx_n = 0;
        }
    }

    /* master 讀完回 NACK、或 FIFO 出錯: 清 FIFO, 下一筆重新開始 */
    if (isr & (IXR_NACK | IXR_RX_OVR | IXR_RX_UNF | IXR_TX_OVR | IXR_TO)) {
        REG(I2C1 + I_CR) |= CR_CLR_FIFO;
        rx_n = 0;
        if (isr & (IXR_RX_OVR | IXR_RX_UNF | IXR_TX_OVR | IXR_TO)) s_err_cnt++;
    }
}

/* ------------------------------------------------------------------ I2C0 = master */

static u32 arb_total;                   /* PS 輸掉仲裁幾次 (和 FPGA 的 master 真的撞到) */

/* 交易失敗 (NACK、仲裁輸、逾時) 後: 放掉 HOLD (送出 STOP / 放開匯流排)、清 FIFO */
static void master_recover(void)
{
    REG(I2C0 + I_CR) = (REG(I2C0 + I_CR) & ~CR_HOLD) | CR_CLR_FIFO;
    REG(I2C0 + I_ISR) = REG(I2C0 + I_ISR);
}

/* 等匯流排空閒 (FPGA 的 master 每個 frame 都在用); 太久就照樣出發, 交給仲裁 */
static void wait_idle(void)
{
    u32 t0 = now();
    while ((REG(I2C0 + I_SR) & SR_BA) && !elapsed(t0, TICKS_PER_SEC / 50)) {
        slave_service();
    }
}

/* 等這一段結束; 等的時候照樣服務 I2C1 slave */
static int master_wait(void)
{
    u32 t0 = now();
    for (;;) {
        u32 isr;
        slave_service();
        isr = REG(I2C0 + I_ISR);
        if (isr & IXR_ARB_LOST) return ST_ARB;
        if (isr & IXR_NACK) return ST_NACK;
        if (isr & IXR_COMP) return ST_OK;
        if (elapsed(t0, TICKS_PER_SEC / 20)) return ST_TIMEOUT;
    }
}

/* 寫 n byte (n <= 16); hold = 1 時結束後不送 STOP, 接著做 repeated START */
static int master_write(u8 addr, const u8 *buf, int n, int hold)
{
    REG(I2C0 + I_CR) = CR_DIV | CR_ACKEN | CR_NEA | CR_MS | CR_CLR_FIFO | (hold ? CR_HOLD : 0u);
    REG(I2C0 + I_ISR) = REG(I2C0 + I_ISR);
    for (int k = 0; k < n; k++) REG(I2C0 + I_DATA) = buf[k];
    REG(I2C0 + I_ADDR) = addr;                  /* 寫位址就開始送 */
    return master_wait();
}

/* 讀 n byte (n <= 4); 前一段如果留著 HOLD, 這裡就是 repeated START; 讀完放掉 HOLD -> STOP */
static int master_read(u8 addr, u8 *buf, int n)
{
    u32 cr = REG(I2C0 + I_CR);
    int got = 0, st;
    u32 t0;

    cr = CR_DIV | CR_ACKEN | CR_NEA | CR_MS | CR_RW | (cr & CR_HOLD) | ((cr & CR_HOLD) ? 0u : CR_CLR_FIFO);
    REG(I2C0 + I_CR) = cr;
    REG(I2C0 + I_ISR) = REG(I2C0 + I_ISR);
    REG(I2C0 + I_TSIZE) = (u32)n;
    REG(I2C0 + I_ADDR) = addr;

    t0 = now();
    while (got < n) {
        u32 isr;
        slave_service();
        if (REG(I2C0 + I_SR) & SR_RXDV) {
            buf[got++] = (u8)REG(I2C0 + I_DATA);
            continue;
        }
        isr = REG(I2C0 + I_ISR);
        if (isr & IXR_ARB_LOST) return ST_ARB;
        if (isr & IXR_NACK) return ST_NACK;
        if (elapsed(t0, TICKS_PER_SEC / 20)) return ST_TIMEOUT;
    }
    st = master_wait();
    REG(I2C0 + I_CR) &= ~CR_HOLD;
    return st;
}

/* 寫暫存器 (START, addr+W, buf..., STOP); 仲裁輸了就重試 */
static int iic_write(u8 addr, const u8 *buf, int n, u32 *lost)
{
    int st = ST_TIMEOUT;
    *lost = 0;
    for (int k = 0; k < MAX_TRIES; k++) {
        wait_idle();
        st = master_write(addr, buf, n, 0);
        if (st == ST_OK) return ST_OK;
        master_recover();
        if (st != ST_ARB) return st;
        (*lost)++;
        arb_total++;
    }
    return st;
}

/* 讀暫存器: START, addr+W, reg, repeated START, addr+R, n byte, STOP */
static int iic_read_reg(u8 addr, u8 reg, u8 *buf, int n, u32 *lost)
{
    int st = ST_TIMEOUT;
    *lost = 0;
    for (int k = 0; k < MAX_TRIES; k++) {
        wait_idle();
        st = master_write(addr, &reg, 1, 1);
        if (st == ST_OK) st = master_read(addr, buf, n);
        if (st == ST_OK) return ST_OK;
        master_recover();
        if (st != ST_ARB) return st;
        (*lost)++;
        arb_total++;
    }
    return st;
}

static void print_result(int st)
{
    if (st == ST_OK) puts_("OK");
    else if (st == ST_ARB) puts_("ARB LOST every try");
    else if (st == ST_NACK) puts_("NO ACK (jumpers 26-19, 28-21?)");
    else puts_("TIMEOUT (bus stuck?)");
}

static void print_lost(u32 n)
{
    if (n > 0) {
        puts_("  (lost arbitration ");
        dec(n);
        puts_(", retried)");
    }
}

/* #xx 打到一半時 (hex_state != 0) 不印輪詢結果: 印出來的行會插在 # 和 hex 中間, 看起來像輸入被打斷
 * 不印的那次不更新「上次印的內容」, 打完後下一次輪詢就會補印 */
static int hex_state;   /* 0 = 平常, 1 = 等第 1 位, 2 = 等第 2 位 */
static int hex_for_apb; /* 1 = 這次打的 hex 是 L (APB REG0), 0 = # (0x50 的回覆) */

/* 每秒都讀 (PS 一直在驗證匯流排), 但只有結果和上次印的不一樣才印, 否則終端機洗版、沒辦法打字;
 * 仲裁次數每次都不同, 不算在「有沒有變」裡; 每 HEARTBEAT 次照樣印一次, 證明 PS 還在讀 */
#define HEARTBEAT       30u

static void poll_fpga(void)
{
    static u32 last_sig = 0xFFFFFFFFu, last_d = 0xFFFFFFFFu, quiet;
    u8 id42 = 0, id43 = 0, d[4] = {0, 0, 0, 0};
    u32 l1, l2, l3, sig, dv;
    int s1 = iic_read_reg(GAME_ADDR, REG_ID, &id42, 1, &l1);
    int s2 = iic_read_reg(GAME_ADDR, REG_SCORE, d, 4, &l2);
    int s3 = iic_read_reg(SCORE_ADDR, REG_ID, &id43, 1, &l3);

    sig = (u32)s1 | ((u32)s2 << 4) | ((u32)s3 << 8) | ((u32)id42 << 16) | ((u32)id43 << 24);
    dv  = (s2 == ST_OK) ? ((u32)d[0] << 24 | (u32)d[1] << 16 | (u32)d[2] << 8 | d[3]) : 0xFFFFFFFFu;
    if (hex_state != 0) return;
    if (sig == last_sig && dv == last_d && ++quiet < HEARTBEAT) return;
    last_sig = sig;
    last_d = dv;
    quiet = 0;

    puts_("[PS I2C0 master] 0x42 ID=");
    hex2(id42);
    putch(' ');
    if (s1 == ST_OK) puts_(id42 == 0xA5 ? "OK" : "WRONG");
    else print_result(s1);
    if (s2 == ST_OK) {
        puts_("  SCORE=");
        hex2(d[0]);
        hex2(d[1]);
        puts_(" STAT=");
        hex2(d[2]);
        puts_(" LV=");
        hex2(d[3]);
    }
    puts_("  0x43 ID=");
    hex2(id43);
    putch(' ');
    if (s3 == ST_OK) puts_(id43 == 0x5C ? "OK" : "WRONG");
    else print_result(s3);
    print_lost(l1 + l2 + l3);
    puts_("\n");
}

static void remote(u8 cmd, const char *name)
{
    u8 buf[2];
    u32 lost;
    int st;

    buf[0] = REG_REMOTE;
    buf[1] = cmd;
    st = iic_write(GAME_ADDR, buf, 2, &lost);
    puts_("[PS I2C0 master] remote ");
    puts_(name);
    puts_(" -> W 0x42 [01][");
    hex2(cmd);
    puts_("] ");
    print_result(st);
    print_lost(lost);
    puts_("\n");
}

/* ------------------------------------------------------------------ APB -> M4 -> 0x44 */

/* 寫 REG0 / REG1 (CPU 一個 store = AXI 寫 -> bridge 轉成一筆 APB 傳輸), 等 M4 送完, 再用 I2C0 讀回 0x44 */
static void apb_send(u8 led, u8 mode)
{
    u32 stat, ok0, t0;
    u8 back[2] = {0, 0};
    u32 lost;
    int st;

    ok0 = REG(APB + A_STAT) >> 16;
    REG(APB + A_REG0) = led;
    REG(APB + A_REG1) = mode;
    t0 = now();
    do {
        slave_service();
        stat = REG(APB + A_STAT);
    } while ((stat & 1u) && !elapsed(t0, TICKS_PER_SEC / 20));

    puts_("[PS APB -> M4  ] W 0x43C00000 = ");
    hex2(REG(APB + A_REG0));
    puts_(", 0x43C00004 = ");
    hex2(REG(APB + A_REG1));
    puts_(" -> M4 W 0x44 [00][");
    hex2(led);
    puts_("][");
    hex2(mode);
    puts_("] ");
    if (stat & 1u) puts_("STILL BUSY");
    else if (stat & 2u) puts_("NO ACK from 0x44");
    else {
        puts_("OK (M4 sent ");
        dec(((stat >> 16) - ok0) & 0xFFFFu);
        puts_("x)");
    }
    puts_("\n");

    st = iic_read_reg(LED_ADDR, 0x00, back, 2, &lost);
    puts_("[PS I2C0 master] read back 0x44 [00..01] = ");
    hex2(back[0]);
    putch(' ');
    hex2(back[1]);
    putch(' ');
    if (st == ST_OK) puts_(back[0] == led && back[1] == mode ? "MATCH - flip SW5 + SW4 to see the LEDs" : "MISMATCH");
    else print_result(st);
    print_lost(lost);
    puts_("\n");
}

/* ------------------------------------------------------------------ 鍵盤 */

static int hex_val(int c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static int esc_state;   /* 方向鍵是 ESC [ C / ESC [ D */
static int hex_hi;

static void handle_key(int c)
{
    if (esc_state == 1) {
        esc_state = (c == '[') ? 2 : 0;
        return;
    }
    if (esc_state == 2) {
        esc_state = 0;
        if (c == 'D') remote(B_L, "LEFT");
        if (c == 'C') remote(B_R, "RIGHT");
        return;
    }
    if (hex_state != 0) {
        int v = hex_val(c);
        if (v < 0) {
            puts_("\n  (need 2 hex digits, e.g. #7E)\n");
            hex_state = 0;
        } else if (hex_state == 1) {
            hex_hi = v;
            hex_state = 2;
            putch((char)c);
        } else if (hex_for_apb) {
            hex_state = 0;
            putch((char)c);
            puts_("\n");
            apb_send((u8)(hex_hi * 16 + v), (u8)REG(APB + A_REG1));
        } else {
            reply = (u8)(hex_hi * 16 + v);
            hex_state = 0;
            putch((char)c);
            puts_("\n[PS I2C1 slave ] reply for 0x50 is now ");
            hex2(reply);
            puts_(" - flip SW5: the LEDs show what FPGA M3 read\n");
            puts_("                 gravity = last digit ");
            if (reply & 0x0F) hex2(reply & 0x0F);
            else puts_("0 -> normal 06");
            puts_(" (01 floats, 0F falls fast)\n");
        }
        return;
    }
    switch (c) {
    case 0x1B: esc_state = 1; break;
    case 'a': case 'A': remote(B_L, "LEFT"); break;
    case 'd': case 'D': remote(B_R, "RIGHT"); break;
    case ' ':           remote(B_C, "DROP"); break;
    case 'r': case 'R': remote(B_U, "RESTART"); break;
    case '#':
        hex_state = 1;
        hex_for_apb = 0;
        puts_("new reply for 0x50: #");
        break;
    case 'l': case 'L':
        hex_state = 1;
        hex_for_apb = 1;
        puts_("LED value via APB: L");
        break;
    case 'b': case 'B':
        apb_send((u8)REG(APB + A_REG0), (u8)(REG(APB + A_REG1) ^ 1u));
        break;
    default: break;
    }
}

/* ------------------------------------------------------------------ main */

int main(void)
{
    u32 t_poll, t_sum;
    u32 last_wr = 0, sum_wr = 0, sum_rd = 0;
    u32 sum_sig = 0xFFFFFFFFu, sum_err = 0, sum_quiet = 0;
    u8 shown[4] = {0xFF, 0xFF, 0xFF, 0xFF};

    REG(GTIMER + 0x8) |= 1u;                    /* global timer 開始數 */
    uart_init();
    REG(I2C0 + I_IDR) = IXR_ALL;
    REG(I2C0 + I_CR) = CR_DIV | CR_ACKEN | CR_NEA | CR_MS | CR_CLR_FIFO;
    slave_init();

    puts_("\n==== LAB 8 Fruit_Merge_I2C : Zynq PS hardware I2C as the referee ====\n");
    puts_("PS I2C0 = master, PS I2C1 = slave 0x50, both on JA2-26 (SCL) / 28 (SDA)\n");
    puts_("Jumpers: 19-23, 21-24 (FPGA bus) and 26-19, 28-21 (PS joins the bus)\n");
    puts_("Keys: <- -> or A D move, SPACE drop, R restart, #7E = new reply for 0x50\n");
    puts_("      the last hex digit of the reply is the game's gravity: #01 floats, #0F falls fast, #00 normal\n");
    puts_("      L5A = LED value via APB -> FPGA M4 -> I2C slave 0x44 (SW5 + SW4 up), B = blink on / off\n");
    {
        u32 id = REG(APB + A_ID);
        puts_("APB bridge at 0x43C00000: ID = ");
        hex2(id >> 24);
        hex2(id >> 16);
        hex2(id >> 8);
        hex2(id);
        puts_(id == APB_ID ? " OK\n\n" : " WRONG (old bitstream?)\n\n");
    }

    t_poll = now() - TICKS_PER_SEC;
    t_sum  = now();

    for (;;) {
        int c;

        slave_service();
        c = getch();
        if (c >= 0) handle_key(c);

        /* FPGA M3 寫來的內容有變才印 (每秒 60 筆, 全印會洗版) */
        if (s_wr_cnt != last_wr && hex_state == 0) {
            last_wr = s_wr_cnt;
            if (s_last[0] != shown[0] || s_last[1] != shown[1] ||
                s_last[2] != shown[2] || s_last[3] != shown[3]) {
                puts_("[PS I2C1 slave ] FPGA M3 wrote: ");
                for (int k = 0; k < 4; k++) {
                    hex2(s_last[k]);
                    putch(' ');
                    shown[k] = s_last[k];
                }
                puts_("  (score ");
                hex2(s_last[0]);
                hex2(s_last[1]);
                puts_(", status ");
                hex2(s_last[2]);
                puts_(", levels ");
                hex2(s_last[3]);
                puts_(")\n");
            }
        }

        if (elapsed(t_poll, TICKS_PER_SEC)) {
            t_poll = now();
            poll_fpga();
        }
        /* 每 5 秒的統計: 次數每次都差一點點, 只看「M3 有沒有在寫 / 讀、回的值、byte 數、錯誤數」有沒有變;
         * 沒變就每 30 秒 (HEARTBEAT / 5 次) 才印一次 */
        /* 打 #xx 打到一半時照樣每 5 秒重新計數 (「last 5 s」才是真的 5 秒), 只是不印; sum_sig 沒更新, 有變的話下一輪補印 */
        if (elapsed(t_sum, 5 * TICKS_PER_SEC)) {
            u32 sig = (s_wr_cnt != sum_wr) | (s_rd_cnt != sum_rd) << 1 | (u32)reply << 8 | s_last_len << 16;
            t_sum = now();
            if (hex_state != 0 ||
                (sig == sum_sig && s_err_cnt == sum_err && ++sum_quiet < HEARTBEAT / 5)) {
                sum_wr = s_wr_cnt;
                sum_rd = s_rd_cnt;
                continue;
            }
            sum_sig = sig;
            sum_err = s_err_cnt;
            sum_quiet = 0;
            puts_("[PS I2C1 slave ] last 5 s: M3 wrote ");
            dec(s_wr_cnt - sum_wr);
            puts_(" times (");
            dec(s_last_len);
            puts_(" bytes each), read ");
            dec(s_rd_cnt - sum_rd);
            puts_(" times (got ");
            hex2(reply);
            puts_(")");
            if (s_err_cnt) {
                puts_("  fifo errors ");
                dec(s_err_cnt);
            }
            puts_("  | PS master lost arbitration ");
            dec(arb_total);
            puts_(" times so far\n");
            sum_wr = s_wr_cnt;
            sum_rd = s_rd_cnt;
        }
    }
    return 0;
}
