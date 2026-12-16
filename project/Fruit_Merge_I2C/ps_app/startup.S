/*
 * ps_app 的開機程式 (bare metal, 不用 Xilinx BSP)
 * xsdb 先跑 ps7_init (時脈、MIO、UART / I2C 的時脈), 再把 ps_app.elf 載進 OCM, 從 _start 開始執行
 * MMU、cache 都不開: 程式小, 而且所有周邊暫存器的存取都要照順序、不經 cache
 * 不用中斷: main.c 的主迴圈和每個等待迴圈都會輪詢 I2C1 slave, 不會讓 PS 拉住 SCL 太久
 */
    .section .text.boot, "ax"
    .arm
    .global _start
_start:
    cpsid   if                      /* 關 IRQ / FIQ */
    mrs     r0, cpsr                /* 切到 SVC mode */
    bic     r0, r0, #0x1f
    orr     r0, r0, #0x13
    msr     cpsr_c, r0
    ldr     sp, =__stack_top

    ldr     r0, =__bss_start        /* .bss 清 0 (.data 由 xsdb 直接載入, 不用搬) */
    ldr     r1, =__bss_end
    mov     r2, #0
1:  cmp     r0, r1
    strlo   r2, [r0], #4
    blo     1b

    bl      main
2:  wfe
    b       2b
