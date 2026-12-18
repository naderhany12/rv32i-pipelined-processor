    addi x1, x0, 10         # 0x00: older
    addi x2, x0, 20         # 0x04: older
    ecall                   # 0x08: jump to 0x20
    addi x3, x0, 99         # 0x0c: flushed
    sw   x3, 0(x0)          # 0x10: flushed
    addi x0, x0, 0          # 0x14: pad
    addi x0, x0, 0          # 0x18: pad
    addi x0, x0, 0          # 0x1c: pad
    addi x5, x0, 77         # 0x20: trap handler start
    sw   x5, 8(x0)          # 0x24: store handler marker
    ebreak                  # 0x28: halt
