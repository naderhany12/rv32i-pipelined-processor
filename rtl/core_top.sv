// ============================================================
// core_top.sv — 5-stage in-order RV32I pipeline top level.
//
// Retirement is observed by tb/tb_core.sv via hierarchical
// references into the MEM/WB registers (memwb_*_q). Do not
// rename those signals without updating tb/tb_core.sv.
// ============================================================
module core_top import rv32i_pkg::*; #(
    parameter int          USE_DYNAMIC_BP  = 1,             // Phase 2: 1 = 2-bit BHT+BTB, 0 = Static Not-Taken
    parameter int          TRAP_ENABLE_VEC = 0,             // Phase 2: 0 = halt on trap, 1 = jump to TRAP_VECTOR
    parameter logic [31:0] TRAP_VECTOR     = 32'h0000_0100  // Phase 2: Optional trap handler PC
) (
    input logic clk,
    input logic rst_n
);

  // ================= IF + Branch Predictor =================
  logic [31:0] if_pc, if_instr;
  logic        stall_if, stall_id, bubble_ex;
  logic        jump_taken_ex;
  logic [31:0] jump_target_ex;

  // Phase 2: Branch predictor & EX redirect signals
  logic        if_pred_taken;       // BP predicts taken in IF
  logic [31:0] if_pred_target;      // BP predicted target PC from BTB
  logic        redirect_ex;         // 1 = redirect PC (jump, mispredict, or trap vector)
  logic [31:0] redirect_target_ex;  // Corrected PC on jump, mispredict, or trap vector
  logic        bp_update_en;        // 1 = valid non-trapping branch resolved in EX
  logic        bp_mispredict_ex;    // 1 = conditional branch in EX was mispredicted

  // Phase 2: Precise exception signals & minimal trap CSRs
  logic        ex_exc_valid;        // Exception detected in EX stage
  logic [3:0]  ex_exc_cause;        // RV32I mcause code from EX stage
  logic        trap_ex;             // Valid instruction trapped in EX
  logic        trap_vec_redirect;   // 1 = redirect PC to TRAP_VECTOR
  logic        trap_halt_q;         // Freeze front-end in halt-on-trap mode while draining
  logic        stall_if_eff;        // Effective IF stall (hazard stall or trap halt)
  logic        flush_ifid;          // Flush IF/ID on redirect or trap
  logic        flush_idex;          // Flush ID/EX on redirect, trap, or load-use bubble
  logic [31:0] mepc_q, mcause_q;    // Saved faulting PC and exception cause

  branch_predictor #(
      .ENTRIES       (64),
      .USE_DYNAMIC_BP(USE_DYNAMIC_BP)
  ) bp_inst (
      .clk          (clk),
      .rst_n        (rst_n),
      .fetch_pc     (if_pc),          // Query predictor with current IF PC
      .pred_taken   (if_pred_taken),  // Predicted direction -> if_stage & IF/ID
      .pred_target  (if_pred_target), // Predicted target PC -> if_stage & IF/ID
      .update_en    (bp_update_en),   // Update only on valid non-trapping branches
      .update_pc    (idex_pc_q),      // Branch PC from ID/EX
      .update_taken (jump_taken_ex),  // Actual branch outcome from EX
      .update_target(jump_target_ex)  // Actual branch target from EX
  );

  if_stage if_stage_inst (
      .clk           (clk),
      .rst_n         (rst_n),
      .stall         (stall_if_eff),       // Hold PC on load-use stall or trap halt
      .pc_sel_jump   (redirect_ex),        // Redirect on jump, mispredict, or trap vector
      .pc_jump_target(redirect_target_ex), // Correct target PC
      .pred_taken    (if_pred_taken),      // Phase 2: BP taken prediction
      .pred_target   (if_pred_target),     // Phase 2: BP target address
      .pc_out        (if_pc),
      .instr_out     (if_instr)
  );

  // ============== IF/ID register ==============
  logic        ifid_valid_q;
  logic [31:0] ifid_pc_q, ifid_instr_q;
  logic        ifid_pred_taken_q;   // Phase 2: Carry IF prediction into ID
  logic [31:0] ifid_pred_target_q;  // Phase 2: Carry IF predicted target into ID

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ifid_valid_q       <= 1'b0;
      ifid_pc_q          <= 32'd0;
      ifid_instr_q       <= 32'h0000_0013; // NOP
      ifid_pred_taken_q  <= 1'b0;
      ifid_pred_target_q <= 32'd0;
    end else if (flush_ifid) begin         // Flush younger instruction on redirect or trap
      ifid_valid_q       <= 1'b0;
      ifid_pc_q          <= 32'd0;
      ifid_instr_q       <= 32'h0000_0013;
      ifid_pred_taken_q  <= 1'b0;
      ifid_pred_target_q <= 32'd0;
    end else if (!stall_id) begin
      ifid_valid_q       <= 1'b1;
      ifid_pc_q          <= if_pc;
      ifid_instr_q       <= if_instr;
      ifid_pred_taken_q  <= if_pred_taken;  // Latch BP direction with instruction
      ifid_pred_target_q <= if_pred_target; // Latch BP target with instruction
    end
  end

  // ================= ID =================
  logic [4:0]  id_rs1_addr, id_rs2_addr, id_rd_addr;
  logic [31:0] id_rs1_data, id_rs2_data, id_imm;
  ctrl_t       id_ctrl;

  logic [4:0]  wb_rd_addr;
  logic [31:0] wb_rd_data;
  logic        wb_rd_we;

  id_stage id_stage_inst (
      .clk       (clk),
      .instr     (ifid_instr_q),
      .wb_rd_addr(wb_rd_addr),
      .wb_rd_data(wb_rd_data),
      .wb_rd_we  (wb_rd_we),
      .rs1_addr  (id_rs1_addr),
      .rs2_addr  (id_rs2_addr),
      .rd_addr   (id_rd_addr),
      .rs1_data  (id_rs1_data),
      .rs2_data  (id_rs2_data),
      .imm       (id_imm),
      .ctrl      (id_ctrl)
  );

  // ============== ID/EX register ==============
  logic        idex_valid_q;
  logic [31:0] idex_pc_q, idex_rs1_q, idex_rs2_q, idex_imm_q;
  logic [4:0]  idex_rs1_addr_q, idex_rs2_addr_q, idex_rd_addr_q;
  ctrl_t       idex_ctrl_q;
  logic        idex_pred_taken_q;   // Phase 2: Carry prediction into EX for check
  logic [31:0] idex_pred_target_q;  // Phase 2: Carry predicted target into EX

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      idex_valid_q       <= 1'b0;
      idex_ctrl_q        <= '0;
      idex_pc_q          <= 32'd0;
      idex_rs1_q         <= 32'd0;
      idex_rs2_q         <= 32'd0;
      idex_imm_q         <= 32'd0;
      idex_rs1_addr_q    <= 5'd0;
      idex_rs2_addr_q    <= 5'd0;
      idex_rd_addr_q     <= 5'd0;
      idex_pred_taken_q  <= 1'b0;
      idex_pred_target_q <= 32'd0;
    end else if (flush_idex) begin // Flush on redirect, trap, or load-use bubble
      idex_valid_q       <= 1'b0;
      idex_ctrl_q        <= '0;
      idex_pc_q          <= 32'd0;
      idex_rs1_q         <= 32'd0;
      idex_rs2_q         <= 32'd0;
      idex_imm_q         <= 32'd0;
      idex_rs1_addr_q    <= 5'd0;
      idex_rs2_addr_q    <= 5'd0;
      idex_rd_addr_q     <= 5'd0;
      idex_pred_taken_q  <= 1'b0;
      idex_pred_target_q <= 32'd0;
    end else begin
      idex_valid_q       <= ifid_valid_q;
      idex_ctrl_q        <= ifid_valid_q ? id_ctrl : '0;
      idex_pc_q          <= ifid_pc_q;
      idex_rs1_q         <= id_rs1_data;
      idex_rs2_q         <= id_rs2_data;
      idex_imm_q         <= id_imm;
      idex_rs1_addr_q    <= id_rs1_addr;
      idex_rs2_addr_q    <= id_rs2_addr;
      idex_rd_addr_q     <= id_rd_addr;
      idex_pred_taken_q  <= ifid_valid_q ? ifid_pred_taken_q  : 1'b0;  // Forward prediction to EX
      idex_pred_target_q <= ifid_valid_q ? ifid_pred_target_q : 32'd0; // Forward target to EX
    end
  end

  // ================= EX =================
  logic [31:0] ex_alu_result, ex_store_data;
  logic [1:0]  fwd_a_sel, fwd_b_sel;
  logic [31:0] exmem_alu_result_q, exmem_pc4_q, exmem_fwd_data, memwb_wb_data_q;
  ctrl_t       exmem_ctrl_q;

  // Forward PC+4 for JAL/JALR, otherwise ALU result
  assign exmem_fwd_data = (exmem_ctrl_q.wb_sel == WB_PC4) ? exmem_pc4_q : exmem_alu_result_q;

  ex_stage ex_stage_inst (
      .ctrl          (idex_ctrl_q),
      .pc            (idex_pc_q),
      .rs1_data      (idex_rs1_q),
      .rs2_data      (idex_rs2_q),
      .imm           (idex_imm_q),
      .fwd_a_sel     (fwd_a_sel),
      .fwd_b_sel     (fwd_b_sel),
      .fwd_exmem_data(exmem_fwd_data),
      .fwd_memwb_data(memwb_wb_data_q),
      .alu_result    (ex_alu_result),
      .store_data    (ex_store_data),
      .jump_target   (jump_target_ex),
      .jump_taken    (jump_taken_ex),
      .exc_valid     (ex_exc_valid),    // Phase 2: Exception flag from EX
      .exc_cause     (ex_exc_cause)     // Phase 2: RV32I mcause from EX
  );

  // Phase 2: Resolve branch misprediction and precise traps (trap takes priority)
  logic actual_taken_ex, branch_redirect_ex;
  assign actual_taken_ex    = idex_valid_q && jump_taken_ex;                 // Taken JAL/JALR/branch
  assign branch_redirect_ex = idex_valid_q && !ex_exc_valid && (             // Ignore BP check if trapping
      (actual_taken_ex != idex_pred_taken_q) ||                              // Direction mismatch (T vs NT)
      (actual_taken_ex && (idex_pred_target_q != jump_target_ex))            // Target address mismatch
  );
  assign trap_ex            = idex_valid_q && ex_exc_valid;                  // Valid instruction raised trap
  assign trap_vec_redirect  = trap_ex && (TRAP_ENABLE_VEC != 0);             // Jump to handler if vector enabled
  assign redirect_ex        = trap_vec_redirect || branch_redirect_ex;       // Redirect PC on vector trap or mispredict
  assign redirect_target_ex = trap_vec_redirect ? TRAP_VECTOR
                            : (actual_taken_ex ? jump_target_ex : (idex_pc_q + 32'd4));
  assign flush_ifid         = redirect_ex || trap_ex || trap_halt_q;         // Kill younger instr in IF/ID
  assign flush_idex         = redirect_ex || bubble_ex || trap_ex || trap_halt_q; // Kill younger instr in ID/EX
  assign stall_if_eff       = stall_if || (trap_ex && (TRAP_ENABLE_VEC == 0)) || trap_halt_q; // Freeze IF on halt-trap
  assign bp_update_en       = idex_valid_q && idex_ctrl_q.is_branch && !ex_exc_valid; // Update BP on valid branches
  assign bp_mispredict_ex   = bp_update_en && branch_redirect_ex;            // Count branch mispredictions only

  // Latch trap state (mepc/mcause) and front-end freeze flag when halt-on-trap is active
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mepc_q      <= 32'd0;
      mcause_q    <= 32'd0;
      trap_halt_q <= 1'b0;
    end else if (trap_ex && !trap_halt_q) begin
      mepc_q      <= idex_pc_q;                   // Save PC of faulting instruction
      mcause_q    <= {28'd0, ex_exc_cause};       // Save zero-extended mcause code
      if (TRAP_ENABLE_VEC == 0)
        trap_halt_q <= 1'b1;                      // Stop fetching while trap drains to MEM/WB
    end
  end

  // ============== EX/MEM register ==============
  logic        exmem_valid_q;
  logic [31:0] exmem_store_data_q;
  logic [4:0]  exmem_rd_addr_q;
  logic        exmem_exc_valid_q;   // Phase 2: Carry exception flag to MEM/WB
  logic [3:0]  exmem_exc_cause_q;   // Phase 2: Carry mcause code to MEM/WB

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      exmem_valid_q      <= 1'b0;
      exmem_ctrl_q       <= '0;
      exmem_alu_result_q <= 32'd0;
      exmem_store_data_q <= 32'd0;
      exmem_pc4_q        <= 32'd0;
      exmem_rd_addr_q    <= 5'd0;
      exmem_exc_valid_q  <= 1'b0;
      exmem_exc_cause_q  <= 4'd0;
    end else begin
      exmem_valid_q      <= idex_valid_q;
      exmem_ctrl_q       <= trap_ex ? '0 : idex_ctrl_q;         // Cancel reg/mem side effects on trap
      exmem_alu_result_q <= ex_alu_result;
      exmem_store_data_q <= ex_store_data;
      exmem_pc4_q        <= idex_pc_q + 32'd4;
      exmem_rd_addr_q    <= trap_ex ? 5'd0 : idex_rd_addr_q;    // Prevent accidental reg write/forward
      exmem_exc_valid_q  <= trap_ex;                            // Forward trap marker to MEM/WB
      exmem_exc_cause_q  <= trap_ex ? ex_exc_cause : 4'd0;      // Forward trap cause to MEM/WB
    end
  end

  // ================= MEM =================
  logic [31:0] mem_rdata;

  mem_stage mem_stage_inst (
      .clk       (clk),
      .valid     (exmem_valid_q),
      .ctrl      (exmem_ctrl_q),
      .alu_result(exmem_alu_result_q),
      .store_data(exmem_store_data_q),
      .mem_rdata (mem_rdata)
  );

  // ============== MEM/WB register ==============
  logic        memwb_valid_q;
  ctrl_t       memwb_ctrl_q;
  logic [31:0] memwb_alu_result_q, memwb_mem_rdata_q, memwb_pc4_q;
  logic [31:0] memwb_store_addr_q, memwb_store_data_q;
  logic [4:0]  memwb_rd_addr_q;
  logic        memwb_exc_valid_q;   // Phase 2: Retired trap indicator for tb_core
  logic [3:0]  memwb_exc_cause_q;   // Phase 2: Retired trap mcause for tb_core

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      memwb_valid_q       <= 1'b0;
      memwb_ctrl_q        <= '0;
      memwb_alu_result_q  <= 32'd0;
      memwb_mem_rdata_q   <= 32'd0;
      memwb_pc4_q         <= 32'd0;
      memwb_rd_addr_q     <= 5'd0;
      memwb_store_addr_q  <= 32'd0;
      memwb_store_data_q  <= 32'd0;
      memwb_exc_valid_q   <= 1'b0;
      memwb_exc_cause_q   <= 4'd0;
    end else begin
      memwb_valid_q       <= exmem_valid_q;
      memwb_ctrl_q        <= exmem_ctrl_q;
      memwb_alu_result_q  <= exmem_alu_result_q;
      memwb_mem_rdata_q   <= mem_rdata;
      memwb_pc4_q         <= exmem_pc4_q;
      memwb_rd_addr_q     <= exmem_rd_addr_q;
      memwb_store_addr_q  <= exmem_alu_result_q;
      memwb_store_data_q  <= exmem_store_data_q;
      memwb_exc_valid_q   <= exmem_exc_valid_q;
      memwb_exc_cause_q   <= exmem_exc_cause_q;
    end
  end

  // ================= WB =================
  wb_stage wb_stage_inst (
      .ctrl      (memwb_ctrl_q),
      .alu_result(memwb_alu_result_q),
      .mem_rdata (memwb_mem_rdata_q),
      .pc_plus4  (memwb_pc4_q),
      .wb_data   (memwb_wb_data_q)
  );

  assign wb_rd_addr = memwb_rd_addr_q;
  assign wb_rd_data = memwb_wb_data_q;
  assign wb_rd_we   = memwb_valid_q && memwb_ctrl_q.reg_write;

  // ================= Hazard Unit =================
  hazard_unit hazard_unit_inst (
      .id_rs1_addr    (id_rs1_addr),
      .id_rs2_addr    (id_rs2_addr),
      .idex_rs1_addr  (idex_rs1_addr_q),
      .idex_rs2_addr  (idex_rs2_addr_q),
      .idex_rd_addr   (idex_rd_addr_q),
      .idex_mem_read  (idex_valid_q && idex_ctrl_q.mem_read),
      .exmem_rd_addr  (exmem_rd_addr_q),
      .exmem_reg_write(exmem_valid_q && exmem_ctrl_q.reg_write),
      .memwb_rd_addr  (memwb_rd_addr_q),
      .memwb_reg_write(memwb_valid_q && memwb_ctrl_q.reg_write),
      .fwd_a_sel      (fwd_a_sel),
      .fwd_b_sel      (fwd_b_sel),
      .stall_if       (stall_if),
      .stall_id       (stall_id),
      .bubble_ex      (bubble_ex)
  );

endmodule : core_top
