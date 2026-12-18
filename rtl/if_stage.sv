// ============================================================
// if_stage.sv — Program counter + instruction fetch.
// Phase 2: Supports branch predictor target (pred_taken/target).
// ============================================================
module if_stage (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        stall,          // Hold PC (from hazard_unit)
    input  logic        pc_sel_jump,    // 1 = redirect PC (from EX: jump or mispredict)
    input  logic [31:0] pc_jump_target, // Redirect target PC from EX
    input  logic        pred_taken,     // Phase 2: 1 = BP predicts branch taken
    input  logic [31:0] pred_target,    // Phase 2: Predicted target PC from BTB
    output logic [31:0] pc_out,
    output logic [31:0] instr_out
);

  logic [31:0] pc_q, pc_d;
  logic [31:0] instr;

  imem #(.DEPTH(4096)) imem_inst (
      .addr (pc_q),
      .rdata(instr)
  );

  // Next-PC priority: EX redirect > BP prediction > sequential PC+4
  always_comb begin
    if (pc_sel_jump)     pc_d = pc_jump_target; // Highest priority: fix mispredict or jump
    else if (pred_taken) pc_d = pred_target;    // Phase 2: jump immediately to BTB target
    else                 pc_d = pc_q + 32'd4;   // Default: fetch next instruction
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)           pc_q <= 32'd0;
    else if (pc_sel_jump) pc_q <= pc_jump_target; // Redirect overrides stall
    else if (!stall)      pc_q <= pc_d;           // Advance PC only when not stalled
  end

  assign pc_out    = pc_q;
  assign instr_out = instr;

endmodule : if_stage
