addi x1, x0, 0x100     # base address = 0x100
    addi x2, x0, 16        # 16 sequential words (64 bytes = 4 cache lines)
    addi x3, x0, 0         # i = 0
init_loop:
    sw   x3, 0(x1)         # store word (write-through to D-Cache & dmem)
    addi x1, x1, 4         # stride = 4 bytes (spatial locality)
    addi x3, x3, 1
    bne  x3, x2, init_loop

    addi x1, x0, 0x100     # reset base address
    addi x3, x0, 0         # i = 0
    addi x4, x0, 0         # sum = 0
sum_loop:
    lw   x5, 0(x1)         # load word -> 3 hits per 4-word line
    add  x4, x4, x5
    addi x1, x1, 4
    addi x3, x3, 1
    bne  x3, x2, sum_loop
    ebreak
    