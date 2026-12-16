/* ps_app: 全部放在 OCM 的前 192 KB (0x0000_0000 起), 不依賴 DDR */
ENTRY(_start)

MEMORY
{
    ocm (rwx) : ORIGIN = 0x00000000, LENGTH = 0x30000
}

SECTIONS
{
    .text : {
        KEEP(*(.text.boot))
        *(.text*)
        *(.rodata*)
    } > ocm

    .data : ALIGN(4) {
        *(.data*)
    } > ocm

    .bss (NOLOAD) : ALIGN(4) {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > ocm

    __stack_top = ORIGIN(ocm) + LENGTH(ocm);

    /DISCARD/ : { *(.ARM.exidx*) *(.ARM.extab*) *(.comment) }
}
