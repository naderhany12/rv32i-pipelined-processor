// ============================================================
// branch_predictor.sv — Phase 2: Parameterizable predictor.
//   USE_DYNAMIC_BP = 0 -> Static "always not-taken"
//   USE_DYNAMIC_BP = 1 -> 2-bit saturating-counter BHT + BTB
// ============================================================
module branch_predictor #(
    parameter int ENTRIES        = 64, // Number of BHT/BTB rows (power of 2)
    parameter int USE_DYNAMIC_BP = 1   // 1 = Dynamic (BHT+BTB), 0 = Static Not-Taken
) (
    input  logic        clk,
    input  logic        rst_n,

    // Fetch-stage prediction query (combinational)
    input  logic [31:0] fetch_pc,      // Current PC being fetched in IF
    output logic        pred_taken,    // 1 = predict branch taken
    output logic [31:0] pred_target,   // Predicted next PC

    // Execute-stage resolution update (sequential, on posedge clk)
    input  logic        update_en,     // 1 when a valid branch resolves in EX
    input  logic [31:0] update_pc,     // PC of the branch resolved in EX
    input  logic        update_taken,  // Actual branch outcome (1=taken, 0=not taken)
    input  logic [31:0] update_target  // Actual branch target address (PC + imm_b)
);

  localparam int IDX_BITS = $clog2(ENTRIES);        // 6 index bits for 64 entries
  localparam int TAG_BITS = 32 - IDX_BITS - 2;      // Remaining upper PC bits (24 bits)

  // Branch History Table (2-bit saturating counters) & Branch Target Buffer
  logic [1:0]          bht        [ENTRIES];        // 00=SN, 01=WN, 10=WT, 11=ST
  logic                btb_valid  [ENTRIES];        // 1 if BTB row holds a valid target
  logic [TAG_BITS-1:0] btb_tag    [ENTRIES];        // Upper PC tag to prevent aliasing
  logic [31:0]         btb_target [ENTRIES];        // Stored branch target PC

  // Split PCs into [tag | index | 2'b00] (skip PC[1:0] because instructions are 4-byte aligned)
  logic [IDX_BITS-1:0] fetch_idx, upd_idx;
  logic [TAG_BITS-1:0] fetch_tag, upd_tag;
  logic                btb_hit;                     // 1 when fetch_pc matches a valid BTB entry

  assign fetch_idx = fetch_pc[IDX_BITS+1:2];        // PC[7:2] selects BHT/BTB row for IF
  assign fetch_tag = fetch_pc[31:IDX_BITS+2];       // PC[31:8] tag for IF lookup
  assign upd_idx   = update_pc[IDX_BITS+1:2];       // PC[7:2] selects BHT/BTB row for EX update
  assign upd_tag   = update_pc[31:IDX_BITS+2];      // PC[31:8] tag for EX update

  assign btb_hit = btb_valid[fetch_idx] && (btb_tag[fetch_idx] == fetch_tag); // Tag match check

  // Combinational prediction for IF stage
  always_comb begin
    if ((USE_DYNAMIC_BP != 0) && btb_hit && bht[fetch_idx][1]) begin // Dynamic + BTB hit + counter >= 2 (10/11)
      pred_taken  = 1'b1;                           // Predict taken
      pred_target = btb_target[fetch_idx];          // Jump immediately to cached target
    end else begin
      pred_taken  = 1'b0;                           // Predict not-taken (or static mode)
      pred_target = fetch_pc + 32'd4;               // Continue sequentially to PC + 4
    end
  end

  // Sequential BHT & BTB update when a branch resolves in EX
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 0; i < ENTRIES; i++) begin
        bht[i]        <= 2'b01;                     // Reset counters to Weakly Not-Taken (01)
        btb_valid[i]  <= 1'b0;                      // Clear BTB valid bits
        btb_tag[i]    <= '0;                        // Clear BTB tags
        btb_target[i] <= 32'd0;                     // Clear BTB targets
      end
    end else if (update_en) begin
      if (update_taken) begin                       // Branch was actually TAKEN
        if (bht[upd_idx] != 2'b11)                  // Increment counter up to max (11)
          bht[upd_idx] <= bht[upd_idx] + 2'd1;
        btb_valid[upd_idx]  <= 1'b1;                // Mark BTB entry valid
        btb_tag[upd_idx]    <= upd_tag;             // Save branch PC tag
        btb_target[upd_idx] <= update_target;       // Save branch target address
      end else begin                                // Branch was actually NOT TAKEN
        if (bht[upd_idx] != 2'b00)                  // Decrement counter down to min (00)
          bht[upd_idx] <= bht[upd_idx] - 2'd1;
      end
    end
  end

endmodule : branch_predictor
