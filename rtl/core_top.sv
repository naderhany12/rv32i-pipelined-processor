// ============================================================
// core_top.sv — 5-stage in-order RV32I pipeline top level.
// Phase 2: Branch prediction (2-bit BHT + BTB) & precise exceptions.
// Phase 3: I/D Cache + TLB stall handling (`global_stall`).
// ============================================================
module core_top import rv32i_pkg::*; #(
    parameter int          USE_DYNAMIC_BP  = 1,             // Phase 2: 1 = 2-bit BHT+BTB, 0 = Static Not-Taken
    parameter int          TRAP_ENABLE_VEC = 0,             // Phase 2: 0 = halt on trap, 1 = jump to TRAP_VECTOR
    parameter logic [31:0] TRAP_VECTOR     = 32'h0000_0100  // Phase 2: Optional trap handler PC
) (
    input logic clk,
    input logic rst_n
);

  // Memory hierarchy stall & performance counters
  logic        if_stall, mem_stall, global_stall;
  logic [31:0] icache_hits, icache_misses, itlb_hits, itlb_misses;
  logic [31:0] dcache_hits, dcache_misses, dtlb_hits, dtlb_misses;

  assign global_stall = if_stall || mem_stall;

  // ================= IF + Branch Predictor =================
  logic [31:0] if_pc, if_instr;
  logic        stall_if, stall_id, bubble_ex;
  logic        jump_taken_ex;
  logic [31:0] jump_target_ex;

  // Phase 2: Branch predictor & EX redirect signals
  logic        if_pred_taken;
  logic [31:0] if_pred_target;
  logic        redirect_ex;
  logic [31:0] redirect_target_ex;
  logic        bp_update_en;
  logic        bp_mispredict_ex;

  // Phase 2: Precise exception signals & minimal trap CSRs
  logic        ex_exc_valid;
  logic [3:0]  ex_exc_cause;
  logic        trap_ex;
  logic        trap_vec_redirect;
  logic        trap_halt_q;
  logic        stall_if_eff;
  logic        flush_ifid;
  logic        flush_idex;
  logic [31:0] mepc_q, mcause_q;

  branch_predictor #(
      .ENTRIES       (64),
      .USE_DYNAMIC_BP(USE_DYNAMIC_BP)
  ) bp_inst (
      .clk          (clk),
      .rst_n        (rst_n),
      .fetch_pc     (if_pc),
      .pred_taken   (if_pred_taken),
      .pred_target  (if_pred_target),
      .update_en    (bp_update_en),
      .update_pc    (idex_pc_q),
      .update_taken (jump_taken_ex),
      .update_target(jump_target_ex)
  );

  if_stage if_stage_inst (
      .clk           (clk),
      .rst_n         (rst_n),
      .stall         (stall_if_eff),
      .global_stall  (global_stall),
      .pc_sel_jump   (redirect_ex),
      .pc_jump_target(redirect_target_ex),
      .pred_taken    (if_pred_taken),
      .pred_target   (if_pred_target),
      .pc_out        (if_pc),
      .instr_out     (if_instr),
      .if_stall      (if_stall),
      .icache_hits   (icache_hits),
      .icache_misses (icache_misses),
      .itlb_hits     (itlb_hits),
      .itlb_misses   (itlb_misses)
  );

  // ============== IF/ID register ==============
  logic        ifid_valid_q;
  logic [31:0] ifid_pc_q, ifid_instr_q;
  logic        ifid_pred_taken_q;
  logic [31:0] ifid_pred_target_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ifid_valid_q       <= 1'b0;
      ifid_pc_q          <= 32'd0;
      ifid_instr_q       <= 32'h0000_0013; // NOP
      ifid_pred_taken_q  <= 1'b0;
      ifid_pred_target_q <= 32'd0;
    end else if (global_stall) begin
      // Hold IF/ID during memory hierarchy stall
    end else if (flush_ifid) begin
      ifid_valid_q       <= 1'b0;
      ifid_pc_q          <= 32'd0;
      ifid_instr_q       <= 32'h0000_0013;
      ifid_pred_taken_q  <= 1'b0;
      ifid_pred_target_q <= 32'd0;
    end else if (!stall_id) begin
      ifid_valid_q       <= 1'b1;
      ifid_pc_q          <= if_pc;
      ifid_instr_q       <= if_instr;
      ifid_pred_taken_q  <= if_pred_taken;
      ifid_pred_target_q <= if_pred_target;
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
  logic        idex_pred_taken_q;
  logic [31:0] idex_pred_target_q;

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
    end else if (global_stall) begin
      // Hold ID/EX, but capture retiring MEM/WB value before it drains to bubble
      if (memwb_valid_q && memwb_ctrl_q.reg_write && (memwb_rd_addr_q != 5'd0)) begin
        if (idex_rs1_addr_q == memwb_rd_addr_q) idex_rs1_q <= memwb_wb_data_q;
        if (idex_rs2_addr_q == memwb_rd_addr_q) idex_rs2_q <= memwb_wb_data_q;
      end
    end else if (flush_idex) begin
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
      idex_pred_taken_q  <= ifid_valid_q ? ifid_pred_taken_q  : 1'b0;
      idex_pred_target_q <= ifid_valid_q ? ifid_pred_target_q : 32'd0;
    end
  end

  // ================= EX =================
  logic [31:0] ex_alu_result, ex_store_data;
  logic [1:0]  fwd_a_sel, fwd_b_sel;
  logic [31:0] exmem_alu_result_q, exmem_pc4_q, exmem_fwd_data, memwb_wb_data_q;
  ctrl_t       exmem_ctrl_q;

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
      .exc_valid     (ex_exc_valid),
      .exc_cause     (ex_exc_cause)
  );

  // Phase 2: Resolve branch misprediction and precise traps (trap takes priority)
  logic actual_taken_ex, branch_redirect_ex;
  assign actual_taken_ex    = idex_valid_q && jump_taken_ex;
  assign branch_redirect_ex = idex_valid_q && !ex_exc_valid && (
      (actual_taken_ex != idex_pred_taken_q) ||
      (actual_taken_ex && (idex_pred_target_q != jump_target_ex))
  );
  assign trap_ex            = idex_valid_q && ex_exc_valid;
  assign trap_vec_redirect  = trap_ex && (TRAP_ENABLE_VEC != 0);
  assign redirect_ex        = trap_vec_redirect || branch_redirect_ex;
  assign redirect_target_ex = trap_vec_redirect ? TRAP_VECTOR
                            : (actual_taken_ex ? jump_target_ex : (idex_pc_q + 32'd4));
  assign flush_ifid         = redirect_ex || trap_ex || trap_halt_q;
  assign flush_idex         = redirect_ex || bubble_ex || trap_ex || trap_halt_q;
  assign stall_if_eff       = stall_if || (trap_ex && (TRAP_ENABLE_VEC == 0)) || trap_halt_q;
  // Gate BP update with !global_stall so stalled branches only train/count once
  assign bp_update_en       = idex_valid_q && idex_ctrl_q.is_branch && !ex_exc_valid && !global_stall;
  assign bp_mispredict_ex   = bp_update_en && branch_redirect_ex;

  // Latch trap state only when pipeline is advancing (!global_stall)
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mepc_q      <= 32'd0;
      mcause_q    <= 32'd0;
      trap_halt_q <= 1'b0;
    end else if (!global_stall && trap_ex && !trap_halt_q) begin
      mepc_q      <= idex_pc_q;
      mcause_q    <= {28'd0, ex_exc_cause};
      if (TRAP_ENABLE_VEC == 0)
        trap_halt_q <= 1'b1;
    end
  end

  // ============== EX/MEM register ==============
  logic        exmem_valid_q;
  logic [31:0] exmem_store_data_q;
  logic [4:0]  exmem_rd_addr_q;
  logic        exmem_exc_valid_q;
  logic [3:0]  exmem_exc_cause_q;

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
    end else if (!global_stall) begin
      exmem_valid_q      <= idex_valid_q;
      exmem_ctrl_q       <= trap_ex ? '0 : idex_ctrl_q;      // Cancel reg/mem side effects on trap
      exmem_alu_result_q <= ex_alu_result;
      exmem_store_data_q <= ex_store_data;
      exmem_pc4_q        <= idex_pc_q + 32'd4;
      exmem_rd_addr_q    <= trap_ex ? 5'd0 : idex_rd_addr_q; // Prevent accidental reg write/forward
      exmem_exc_valid_q  <= trap_ex;
      exmem_exc_cause_q  <= trap_ex ? ex_exc_cause : 4'd0;
    end
  end

  // ================= MEM =================
  logic [31:0] mem_rdata;

  mem_stage mem_stage_inst (
      .clk          (clk),
      .rst_n        (rst_n),
      .global_stall (global_stall),
      .valid        (exmem_valid_q),
      .ctrl         (exmem_ctrl_q),
      .alu_result   (exmem_alu_result_q),
      .store_data   (exmem_store_data_q),
      .mem_rdata    (mem_rdata),
      .mem_stall    (mem_stall),
      .dcache_hits  (dcache_hits),
      .dcache_misses(dcache_misses),
      .dtlb_hits    (dtlb_hits),
      .dtlb_misses  (dtlb_misses)
  );

  // ============== MEM/WB register ==============
  logic        memwb_valid_q;
  ctrl_t       memwb_ctrl_q;
  logic [31:0] memwb_alu_result_q, memwb_mem_rdata_q, memwb_pc4_q;
  logic [31:0] memwb_store_addr_q, memwb_store_data_q;
  logic [4:0]  memwb_rd_addr_q;
  logic        memwb_exc_valid_q;
  logic [3:0]  memwb_exc_cause_q;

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
    end else if (global_stall) begin
      // Drain MEM/WB to bubble so retiring instruction/trap logs only once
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
