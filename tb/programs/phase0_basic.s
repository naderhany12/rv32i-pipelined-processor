# ============================================================
# phase0_basic.s — PHASE 0 STUB (Student-Written Smoke Test)
# ------------------------------------------------------------
# Phase 0 TODO:
#   Write a simple, hazard-free RV32I assembly program to
#   verify that the unmodified starter datapath (IF -> ID ->
#   EX -> MEM -> WB) works before implementing Phase 1.
#
# Guidelines:
#   - Space every producer and consumer by at least 3
#     independent instructions (or `nop`s) so no forwarding
#     or load-use stalling is needed.
#   - Exercise basic ALU ops (e.g., addi, add, sub, xor),
#     upper immediates (lui), and memory access (sw, lw).
#   - End the program with `ebreak` for a clean simulation halt.
#
# Run with:
#   make test PROGRAM=tb/programs/phase0_basic.s
# ============================================================

# 1. Initialize registers
    addi x1, x0, 0          # x1 = 0 (base address)
    addi x2, x0, 15         # x2 = 15
    addi x3, x0, 25         # x3 = 25
    lui  x8, 0x12345        # x8 = 0x12345000 (1st spacing slot after x3)
    nop                     # 2nd spacing slot after x3
    nop                     # 3rd spacing slot after x3

    # 2. Basic ALU operations (now safely 3 instructions after x3 write)
    add  x4, x2, x3         # x4 = 15 + 25 = 40
    sub  x5, x3, x2         # x5 = 25 - 15 = 10
    nop
    nop

    # 3. Store result to memory (3 instructions after x4 write)
    sw   x4, 0(x1)          # Mem[0] = 40
    nop
    nop
    nop

    # 4. Load result back from memory
    lw   x6, 0(x1)          # x6 = 40
    nop
    nop
    nop

    # 5. Final ALU check (3 instructions after x6 load)
    xor  x7, x6, x5         # x7 = 40 ^ 10 = 34
    nop
    nop
    nop

    ebreak