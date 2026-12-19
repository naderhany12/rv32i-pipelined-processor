// ============================================================
// id_stage.sv — Decode + immediate generation + regfile read.
//
// Phase 1 subset: R-type, I-type ALU ops, loads, stores, LUI,
// AUIPC, JAL, JALR, and EBREAK (clean testbench halt).
// Phase 2 adds: Branches (opcode 7'b1100011), ECALL, and
// precise exception handling for illegal/misaligned accesses.
// ============================================================
module id_stage import rv32i_pkg::*; (
    input  logic        clk,
    input  logic [31:0] instr,
    input  logic [4:0]  wb_rd_addr,
    input  logic [31:0] wb_rd_data,
    input  logic        wb_rd_we,
    output logic [4:0]  rs1_addr,
    output logic [4:0]  rs2_addr,
    output logic [4:0]  rd_addr,
    output logic [31:0] rs1_data,
    output logic [31:0] rs2_data,
    output logic [31:0] imm,
    output ctrl_t       ctrl
);

  logic [6:0] opcode;
  logic [2:0] funct3;
  logic [6:0] funct7;

  assign opcode   = instr[6:0];
  assign funct3   = instr[14:12];
  assign funct7   = instr[31:25];
  assign rs1_addr = instr[19:15];
  assign rs2_addr = instr[24:20];
  assign rd_addr  = instr[11:7];

  regfile regfile_inst (
      .clk     (clk),
      .rs1_addr(rs1_addr),
      .rs2_addr(rs2_addr),
      .rs1_data(rs1_data),
      .rs2_data(rs2_data),
      .rd_addr (wb_rd_addr),
      .rd_data (wb_rd_data),
      .rd_we   (wb_rd_we)
  );

  logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;
  assign imm_i = {{20{instr[31]}}, instr[31:20]};
  assign imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
  assign imm_b = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0}; // Phase 2: 13-bit signed branch offset
  assign imm_u = {instr[31:12], 12'd0};
  assign imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

  always_comb begin
    ctrl = '0;
    imm  = 32'd0;

    unique case (opcode)

      7'b0110011: begin // R-type
        ctrl.reg_write = 1'b1;
        ctrl.opa_sel   = OP_A_RS1;
        ctrl.opb_sel   = OP_B_RS2;
        ctrl.wb_sel    = WB_ALU;
        unique case ({funct7, funct3})
          {7'b0000000, 3'b000}: ctrl.alu_op = ALU_ADD;
          {7'b0100000, 3'b000}: ctrl.alu_op = ALU_SUB;
          {7'b0000000, 3'b111}: ctrl.alu_op = ALU_AND;
          {7'b0000000, 3'b110}: ctrl.alu_op = ALU_OR;
          {7'b0000000, 3'b100}: ctrl.alu_op = ALU_XOR;
          {7'b0000000, 3'b001}: ctrl.alu_op = ALU_SLL;
          {7'b0000000, 3'b101}: ctrl.alu_op = ALU_SRL;
          {7'b0100000, 3'b101}: ctrl.alu_op = ALU_SRA;
          {7'b0000000, 3'b010}: ctrl.alu_op = ALU_SLT;
          {7'b0000000, 3'b011}: ctrl.alu_op = ALU_SLTU;
          default: begin
            ctrl.illegal   = 1'b1;
            ctrl.reg_write = 1'b0;
          end
        endcase
      end

      7'b0010011: begin // I-type ALU
        ctrl.reg_write = 1'b1;
        ctrl.opa_sel   = OP_A_RS1;
        ctrl.opb_sel   = OP_B_IMM;
        ctrl.wb_sel    = WB_ALU;
        imm = imm_i;
        unique case (funct3)
          3'b000:  ctrl.alu_op = ALU_ADD;
          3'b111:  ctrl.alu_op = ALU_AND;
          3'b110:  ctrl.alu_op = ALU_OR;
          3'b100:  ctrl.alu_op = ALU_XOR;
          3'b010:  ctrl.alu_op = ALU_SLT;
          3'b011:  ctrl.alu_op = ALU_SLTU;
          3'b001:  ctrl.alu_op = ALU_SLL;
          3'b101:  ctrl.alu_op = funct7[5] ? ALU_SRA : ALU_SRL;
          default: begin
            ctrl.illegal   = 1'b1;
            ctrl.reg_write = 1'b0;
          end
        endcase
      end

      7'b0000011: begin // Loads
        if (funct3 == 3'b000 || funct3 == 3'b001 || funct3 == 3'b010 ||
            funct3 == 3'b100 || funct3 == 3'b101) begin
          ctrl.reg_write    = 1'b1;
          ctrl.mem_read     = 1'b1;
          ctrl.opa_sel      = OP_A_RS1;
          ctrl.opb_sel      = OP_B_IMM;
          ctrl.alu_op       = ALU_ADD;
          ctrl.wb_sel       = WB_MEM;
          ctrl.mem_size     = funct3[1:0];
          ctrl.mem_unsigned = funct3[2];
          imm = imm_i;
        end else begin
          ctrl.illegal = 1'b1;
        end
      end

      7'b0100011: begin // Stores
        if (funct3 == 3'b000 || funct3 == 3'b001 || funct3 == 3'b010) begin
          ctrl.mem_write = 1'b1;
          ctrl.opa_sel   = OP_A_RS1;
          ctrl.opb_sel   = OP_B_IMM;
          ctrl.alu_op    = ALU_ADD;
          ctrl.mem_size  = funct3[1:0];
          imm = imm_s;
        end else begin
          ctrl.illegal = 1'b1;
        end
      end

      7'b1100011: begin // Phase 2: B-type conditional branches
        if (funct3 == 3'b000 || funct3 == 3'b001 || // BEQ (000) or BNE (001)
            funct3 == 3'b100 || funct3 == 3'b101 || // BLT (100) or BGE (101)
            funct3 == 3'b110 || funct3 == 3'b111) begin // BLTU (110) or BGEU (111)
          ctrl.is_branch     = 1'b1;                // Tell EX stage this is a branch
          ctrl.branch_funct3 = funct3;              // Pass comparison type to EX stage
          ctrl.opa_sel       = OP_A_PC;             // Branch target uses PC + imm_b
          imm                = imm_b;               // Send branch offset to ID/EX
        end else begin
          ctrl.illegal = 1'b1;                      // Invalid funct3 (010/011) -> trap
        end
      end

      7'b0110111: begin // LUI
        ctrl.reg_write = 1'b1;
        ctrl.opb_sel   = OP_B_IMM;
        ctrl.alu_op    = ALU_LUI;
        ctrl.wb_sel    = WB_ALU;
        imm = imm_u;
      end

      7'b0010111: begin // AUIPC
        ctrl.reg_write = 1'b1;
        ctrl.opa_sel   = OP_A_PC;
        ctrl.opb_sel   = OP_B_IMM;
        ctrl.alu_op    = ALU_ADD;
        ctrl.wb_sel    = WB_ALU;
        imm = imm_u;
      end

      7'b1101111: begin // JAL
        ctrl.reg_write = 1'b1;
        ctrl.is_jump   = 1'b1;
        ctrl.opa_sel   = OP_A_PC;
        ctrl.wb_sel    = WB_PC4;
        imm = imm_j;
      end

      7'b1100111: begin // JALR
        ctrl.reg_write = 1'b1;
        ctrl.is_jump   = 1'b1;
        ctrl.opa_sel   = OP_A_RS1;
        ctrl.opb_sel   = OP_B_IMM;
        ctrl.alu_op    = ALU_ADD;
        ctrl.wb_sel    = WB_PC4;
        imm = imm_i;
      end

      7'b1110011: begin // SYSTEM (EBREAK = halt; ECALL = Phase 2 trap)
        if (instr == 32'h0010_0073) begin
          ctrl.is_ebreak = 1'b1;
        end else if (instr == 32'h0000_0073) begin
          ctrl.is_ecall  = 1'b1;
        end else begin
          ctrl.illegal   = 1'b1;
        end
      end

      default: begin
        ctrl.illegal = 1'b1; // Unknown opcode -> illegal instruction exception
      end
    endcase
  end

endmodule : id_stage
