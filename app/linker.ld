/* Script de lien : tout le programme est place dans la RAM du coeur
   (0x0000_0000 .. 0x0000_FFFF, soit 64 Ko) */
ENTRY(_start)

MEMORY
{
    ram (rwx) : ORIGIN = 0x00000000, LENGTH = 64K
}

SECTIONS
{
    . = ORIGIN(ram);

    .text : {
        *(.text.start)
        *(.text*)
        *(.rodata*)
    } > ram

    . = ALIGN(4);
    .data : {
        *(.data*)
    } > ram

    .bss (NOLOAD) : {
        *(.bss*)
        *(COMMON)
    } > ram

    . = ALIGN(4);
    _stack_top = ORIGIN(ram) + LENGTH(ram);
}
