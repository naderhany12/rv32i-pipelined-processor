# Test 3: Forwarding Priority (EX/MEM over MEM/WB) & x0 Protection
    # Part A: Double Hazard (both write to x1; newest value 99 must win)
    addi x1, x0, 10         # x1 = 10 (will be in MEM/WB)
    addi x1, x0, 99         # x1 = 99 (will be in EX/MEM - higher priority)
    addi x2, x1, 1          # x2 = 99 + 1 = 100 (must NOT be 11)

    # Part B: x0 Protection (writes to x0 must never be forwarded)
    addi x0, x2, 50         # attempts to write 150 into x0
    add  x3, x0, x2         # x3 = 0 + 100 = 100 (rs1=x0 must stay 0)
    sub  x4, x2, x0         # x4 = 100 - 0 = 100 (rs2=x0 must stay 0)
    ebreak