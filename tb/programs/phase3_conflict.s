addi x1, x0, 0x100     # addr A (maps to set 0)
    addi x2, x0, 0x200     # addr B (stride = 256B -> also maps to set 0)
    addi x3, x0, 12        # 12 iterations
    addi x4, x0, 0         # i = 0
    addi x6, x0, 0         # accumulator
conf_loop:
    lw   x5, 0(x1)         # access A
    add  x6, x6, x5
    lw   x5, 0(x2)         # access B (evicts A in ASSOC=1, coexists in ASSOC=2)
    add  x6, x6, x5
    addi x4, x4, 1
    bne  x4, x3, conf_loop
    ebreak
    