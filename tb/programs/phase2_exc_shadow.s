# Phase 2: Exception inside branch shadow (must be squashed, no false trap)
    addi x1, x0, 5          # x1 = 5
    beq  x1, x1, target     # taken branch (predicted NT -> next 2 slots fetched speculatively)
    ecall                   # shadow slot 1: must be flushed (no trap)
    .word 0xffffffff        # shadow slot 2: must be flushed (no trap)
target:
    addi x2, x0, 42         # x2 = 42
    sw   x2, 0(x0)          # mem[0] = 42
    ebreak
