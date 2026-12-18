    addi x2, x0, 1          # x2 = 1
    sub  x1, x0, x2         # x1 = -1 (0xFFFFFFFF)
    addi x10, x0, 0         # bitmask accumulator

    beq  x2, x2, beq_ok     # BEQ taken
    addi x10, x10, 99
beq_ok:
    addi x10, x10, 1
    beq  x1, x2, fail_trap  # BEQ not taken
    addi x10, x10, 2

    bne  x1, x2, bne_ok     # BNE taken
    addi x10, x10, 99
bne_ok:
    addi x10, x10, 4
    bne  x2, x2, fail_trap  # BNE not taken
    addi x10, x10, 8

    blt  x1, x2, blt_ok     # BLT signed taken (-1 < 1)
    addi x10, x10, 99
blt_ok:
    addi x10, x10, 16
    blt  x2, x1, fail_trap  # BLT signed not taken (1 < -1 false)
    addi x10, x10, 32

    bge  x2, x1, bge_ok     # BGE signed taken (1 >= -1)
    addi x10, x10, 99
bge_ok:
    addi x10, x10, 64
    bge  x1, x2, fail_trap  # BGE signed not taken (-1 >= 1 false)
    addi x10, x10, 128

    bltu x2, x1, bltu_ok    # BLTU unsigned taken (1 < 0xFFFFFFFF)
    addi x10, x10, 99
bltu_ok:
    addi x10, x10, 256
    bltu x1, x2, fail_trap  # BLTU unsigned not taken
    addi x10, x10, 512

    bgeu x1, x2, bgeu_ok    # BGEU unsigned taken (0xFFFFFFFF >= 1)
    addi x10, x10, 99
bgeu_ok:
    addi x10, x10, 1024
    bgeu x2, x1, fail_trap  # BGEU unsigned not taken
    sw   x10, 0(x0)         # mem[0] = 2047 (0x7FF)
    ebreak

fail_trap:
    addi x10, x0, 0
    ebreak
