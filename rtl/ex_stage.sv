// ============================================================
// ex_stage.sv — ALU, forwarding muxes, branch/jump target
// resolution, and Phase 2 exception detection.
//
// fwd_a_sel / fwd_b_sel encodings (from hazard_unit.sv):
//   2'b00 = no forwarding (use ID/EX register value)
//   2'b01 = forward from EX/MEM stage
//   2'b10 = forward from MEM/WB stage
// ============================================================
module ex_stage import rv32i_pkg::*; (
    input  ctrl_t       ctrl,
    input  logic [31:0] pc,
    input  logic [31:0] rs1_data,
    input  logic [31:0] rs2_data,
    input  logic [31:0] imm,
    input  logic [1:0]  fwd_a_sel,
    input  logic [1:0]  fwd_b_sel,
    input  logic [31:0] fwd_exmem_data,
    input  logic [31:0] fwd_memwb_data,
    output logic [31:0] alu_result,
    output logic [31:0] store_data,
    output logic [31:0] jump_target,
    output logic        jump_taken,
    output logic        exc_valid,      // Phase 2: 1 if this instruction raises a trap
    output logic [3:0]  exc_cause       // Phase 2: RV32I mcause code
);

  logic [31:0] rs1_fwd, rs2_fwd;
  logic [31:0] op_a, op_b;

  always_comb begin
    unique case (fwd_a_sel)
      2'b01:   rs1_fwd = fwd_exmem_data;
      2'b10:   rs1_fwd = fwd_memwb_data;
      default: rs1_fwd = rs1_data;
    endcase
    unique case (fwd_b_sel)
      2'b01:   rs2_fwd = fwd_exmem_data;
      2'b10:   rs2_fwd = fwd_memwb_data;
      default: rs2_fwd = rs2_data;
    endcase
  end

  assign store_data = rs2_fwd;

  always_comb begin
    op_a = (ctrl.opa_sel == OP_A_PC)  ? pc  : rs1_fwd;
    op_b = (ctrl.opb_sel == OP_B_IMM) ? imm : rs2_fwd;
  end

  alu alu_inst (
      .op    (ctrl.alu_op),
      .a     (op_a),
      .b     (op_b),
      .result(alu_result)
  );

  // Phase 2: Branch comparator using forwarded operands (rs1_fwd, rs2_fwd)
  logic branch_taken;                                                   // 1 when branch condition is true
  always_comb begin
    branch_taken = 1'b0;                                                // Default: do not take branch
    if (ctrl.is_branch) begin                                           // Only evaluate for B-type instructions
      unique case (ctrl.branch_funct3)
        3'b000:  branch_taken = (rs1_fwd == rs2_fwd);                   // BEQ:  rs1 == rs2
        3'b001:  branch_taken = (rs1_fwd != rs2_fwd);                   // BNE:  rs1 != rs2
        3'b100:  branch_taken = ($signed(rs1_fwd) <  $signed(rs2_fwd)); // BLT:  signed rs1 < rs2
        3'b101:  branch_taken = ($signed(rs1_fwd) >= $signed(rs2_fwd)); // BGE:  signed rs1 >= rs2
        3'b110:  branch_taken = (rs1_fwd <  rs2_fwd);                   // BLTU: unsigned rs1 < rs2
        3'b111:  branch_taken = (rs1_fwd >= rs2_fwd);                   // BGEU: unsigned rs1 >= rs2
        default: branch_taken = 1'b0;                                   // Safety fallback
      endcase
    end
  end

  // Phase 2: Misaligned memory access check using ALU address (after forwarding)
  logic mem_misaligned;                                                 // 1 if load/store violates alignment
  always_comb begin
    mem_misaligned = 1'b0;                                              // Default: aligned
    if (ctrl.mem_read || ctrl.mem_write) begin                          // Check only on memory instructions
      unique case (ctrl.mem_size)
        2'b01:   mem_misaligned = (alu_result[0]   != 1'b0);            // LH/LHU/SH: must be 2-byte aligned
        2'b10:   mem_misaligned = (alu_result[1:0] != 2'b00);           // LW/SW: must be 4-byte aligned
        default: mem_misaligned = 1'b0;                                 // LB/LBU/SB: always aligned
      endcase
    end
  end

  // Phase 2: Combine all exceptions in priority order (RV32I mcause codes)
  always_comb begin
    exc_valid = 1'b0;                                                   // Default: no exception
    exc_cause = 4'd0;                                                   // Default cause
    if (pc[1:0] != 2'b00) begin                                         // Fetch PC not 4-byte aligned
      exc_valid = 1'b1;
      exc_cause = 4'd0;                                                 // mcause = 0: instr addr misaligned
    end else if (ctrl.illegal) begin                                    // Invalid opcode/funct3/funct7 from ID
      exc_valid = 1'b1;
      exc_cause = 4'd2;                                                 // mcause = 2: illegal instruction
    end else if (ctrl.is_ecall) begin                                   // ECALL instruction (0x00000073) from ID
      exc_valid = 1'b1;
      exc_cause = 4'd11;                                                // mcause = 11: M-mode environment call
    end else if (ctrl.mem_read && mem_misaligned) begin                 // Unaligned load address
      exc_valid = 1'b1;
      exc_cause = 4'd4;                                                 // mcause = 4: load addr misaligned
    end else if (ctrl.mem_write && mem_misaligned) begin                // Unaligned store address
      exc_valid = 1'b1;
      exc_cause = 4'd6;                                                 // mcause = 6: store addr misaligned
    end
  end

  // JAL/Branch target = PC + imm
  // JALR target       = (rs1_fwd + imm) & ~1
  always_comb begin
    jump_taken = !exc_valid && (ctrl.is_jump || branch_taken);          // Do not jump if instruction traps
    if (ctrl.is_jump && (ctrl.opa_sel == OP_A_RS1))                     // JALR uses rs1_fwd + imm_i
      jump_target = (rs1_fwd + imm) & ~32'd1;                           // Clear bit 0 per RV32I spec
    else                                                                // JAL and all branches use PC + imm
      jump_target = pc + imm;
  end

endmodule : ex_stage
