# Test 2: MEM/WB -> EX Forwarding & Simultaneous EX/MEM + MEM/WB Forwarding
    addi x1, x0, 20         # x1 = 20
    addi x2, x0, 30         # x2 = 30 (independent gap instruction)
    add  x3, x1, x2         # x3 = 20 + 30 = 50 (x1 from MEM/WB, x2 from EX/MEM)
    addi x4, x0, 5          # x4 = 5  (independent gap instruction)
    sub  x5, x4, x3         # x5 = 5 - 50 = -45 (x4 from EX/MEM, x3 from MEM/WB)
    ebreak