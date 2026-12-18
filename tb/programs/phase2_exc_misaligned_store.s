    addi x1, x0, 3          # odd halfword address (forwarded)
    addi x2, x0, 77
    sh   x2, 0(x1)          # trap at PC=0x08 (mcause=6)
    addi x3, x0, 99         # younger: must be flushed
    sw   x3, 4(x0)          # younger: must be flushed
