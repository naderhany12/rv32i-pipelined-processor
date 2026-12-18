    addi x1, x0, 11         # older: must retire
    addi x2, x0, 22         # older: must retire
    .word 0xffffffff        # illegal instr at PC=0x08 (mcause=2)
    addi x3, x0, 99         # younger: must be flushed
    sw   x3, 0(x0)          # younger: must be flushed
