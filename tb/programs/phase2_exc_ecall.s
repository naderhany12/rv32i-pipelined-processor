    addi x1, x0, 10         # older: must retire
    addi x2, x0, 20         # older: must retire
    ecall                   # trap at PC=0x08 (mcause=11)
    addi x3, x0, 99         # younger: must be flushed
    sw   x3, 0(x0)          # younger: must be flushed
