addi x1, x0, 0x200     # single hot address
    addi x2, x0, 16        # 16 iterations
    addi x3, x0, 0         # i = 0
    addi x4, x0, 5         # value
    sw   x4, 0(x1)         # cold miss (1st access)
temp_loop:
    lw   x5, 0(x1)         # repeated hit (temporal locality)
    addi x5, x5, 1
    sw   x5, 0(x1)         # repeated hit (write-through)
    addi x3, x3, 1
    bne  x3, x2, temp_loop
    ebreak