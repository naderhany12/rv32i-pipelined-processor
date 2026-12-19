    addi x1, x0, 0
    addi x2, x0, 55
    sw   x2, 0(x1)          # aligned store: must retire
    lw   x3, 0(x1)          # aligned load: must retire
    addi x4, x0, 2          # unaligned word address (forwarded)
    lw   x5, 0(x4)          # trap at PC=0x14 (mcause=4)
    addi x6, x0, 99         # younger: must be flushed
    sw   x6, 4(x0)          # younger: must be flushed
