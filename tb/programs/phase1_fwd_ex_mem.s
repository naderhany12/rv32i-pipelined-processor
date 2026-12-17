# Test 1: EX/MEM -> EX Forwarding (rs1, rs2, and chained RAW hazards)
    addi x1, x0, 10         # x1 = 10
    addi x2, x1, 5          # x2 = 10 + 5 = 15   (EX/MEM forward to rs1)
    sub  x3, x2, x1         # x3 = 15 - 10 = 5   (EX/MEM forward to rs1)
    add  x4, x1, x3         # x4 = 10 + 5 = 15   (EX/MEM forward to rs2)
    xor  x5, x4, x2         # x5 = 15 ^ 15 = 0   (EX/MEM forward to rs1)
    ori  x6, x5, 7          # x6 = 0 | 7 = 7     (EX/MEM forward to rs1)
    ebreak