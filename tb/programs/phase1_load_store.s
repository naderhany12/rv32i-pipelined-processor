# Test 5: Memory Address Forwarding & Load-to-Store Hazard
    addi x1, x0, 0          # x1 = 0
    addi x2, x0, 77         # x2 = 77
    addi x3, x1, 4          # x3 = 4 (EX/MEM forward to base address below)
    sw   x2, 0(x3)          # mem[4] = 77 (uses forwarded x3=4)

    # Load-to-Store back-to-back (lw x4 -> sw x4)
    lw   x4, 0(x3)          # loads 77 into x4
    sw   x4, 8(x3)          # mem[12] = 77 (1-cycle stall + forward to store_data)

    # Verify stored value by reading it back
    lw   x5, 8(x3)          # x5 = 77
    addi x6, x5, 3          # x6 = 80
    ebreak