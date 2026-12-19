    addi x1, x0, 10         # 0x00: older instruction (commits)
    addi x2, x0, 2          # 0x04: misaligned target address 0x00000002
    jalr x0, x2, 0          # 0x08: jump to 0x2 -> next fetch raises mcause=0
    addi x3, x0, 99         # 0x0c: flushed
    ebreak                  # 0x10: unreachable
