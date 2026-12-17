# Test 4: 1-Cycle Load-Use Stalling (rs1, rs2) & lw into x0
    addi x1, x0, 0          # x1 = 0 (base memory address)
    addi x2, x0, 42         # x2 = 42
    sw   x2, 0(x1)          # mem[0] = 42

    # Case A: Load-Use on rs1 (must stall 1 cycle, then forward MEM/WB -> EX)
    lw   x3, 0(x1)          # loads 42 into x3
    addi x4, x3, 8          # x4 = 42 + 8 = 50

    # Case B: Load-Use on rs2 (must stall 1 cycle, then forward MEM/WB -> EX)
    lw   x5, 0(x1)          # loads 42 into x5
    sub  x6, x4, x5         # x6 = 50 - 42 = 8

    # Case C: Load into x0 (must NOT corrupt x0)
    lw   x0, 0(x1)          # tries to load 42 into x0
    addi x7, x0, 12         # x7 = 0 + 12 = 12
    ebreak