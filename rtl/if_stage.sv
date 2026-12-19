// ============================================================
// if_stage.sv — PC + Branch Predictor redirect + I-TLB + PTW + I-Cache + imem
// ============================================================
module if_stage (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        stall,          // Hold PC (load-use stall or trap halt)
    input  logic        global_stall,   // Memory hierarchy stall (I or D side)
    input  logic        pc_sel_jump,    // 1 = redirect PC (jump, mispredict, or trap vector)
    input  logic [31:0] pc_jump_target, // Redirect target PC from EX
    input  logic        pred_taken,     // Phase 2: 1 = BP predicts branch taken
    input  logic [31:0] pred_target,    // Phase 2: Predicted target PC from BTB
    output logic [31:0] pc_out,
    output logic [31:0] instr_out,
    output logic        if_stall,
    output logic [31:0] icache_hits,
    output logic [31:0] icache_misses,
    output logic [31:0] itlb_hits,
    output logic [31:0] itlb_misses
);

  logic [31:0] pc_q, pc_d;
  logic        fetch_done_q, tlb_translated_q;
  logic [31:0] saved_instr_q, saved_paddr_q;

  logic fetch_active;
  assign fetch_active = rst_n && !fetch_done_q;

  // ---------------- I-TLB & Page Table Walker ----------------
  logic        tlb_lookup_valid, tlb_hit;
  logic [31:0] tlb_paddr, active_paddr;
  logic [2:0]  itlb_perm;

  logic        ptw_refill_en;
  logic [19:0] ptw_refill_vpn, ptw_refill_ppn;

  assign tlb_lookup_valid = fetch_active && !tlb_translated_q;
  assign active_paddr     = tlb_translated_q ? saved_paddr_q : tlb_paddr;

  tlb #(.ENTRIES(8), .PAGE_BITS(12)) itlb_inst (
      .clk         (clk),
      .rst_n       (rst_n),
      .lookup_valid(tlb_lookup_valid),
      .vaddr       (pc_q),
      .tlb_hit     (tlb_hit),
      .paddr       (tlb_paddr),
      .paddr_perm  (itlb_perm),
      .refill_en   (ptw_refill_en),
      .refill_vpn  (ptw_refill_vpn),
      .refill_ppn  (ptw_refill_ppn),
      .refill_perm (3'b101), // R=1, W=0, X=1
      .hit_count   (itlb_hits),
      .miss_count  (itlb_misses)
  );

  page_table_walker #(.PAGE_BITS(12), .NUM_PAGES(16), .WALK_LATENCY(3)) itlb_ptw_inst (
      .clk       (clk),
      .rst_n     (rst_n),
      .miss_valid(tlb_lookup_valid && !tlb_hit),
      .miss_vpn  (pc_q[31:12]),
      .refill_en (ptw_refill_en),
      .refill_vpn(ptw_refill_vpn),
      .refill_ppn(ptw_refill_ppn)
  );

  // ---------------- I-Cache & Backing imem ----------------
  logic        address_ready, cache_req_valid, cache_ready;
  logic [31:0] cache_rdata, imem_addr, imem_rdata;
  logic        imem_unused_valid, imem_unused_we;
  logic [31:0] imem_unused_wdata;
  logic [1:0]  imem_unused_size;

  assign address_ready   = tlb_translated_q || tlb_hit;
  assign cache_req_valid = fetch_active && address_ready;
  assign if_stall        = fetch_active && (!address_ready || !cache_ready);

  cache #(
      .NUM_SETS  (16),
      .BLOCK_SIZE(16),
      .ASSOC     (1) // Switch to 2 to compare 2-way set-associative
  ) icache_inst (
      .clk           (clk),
      .rst_n         (rst_n),
      .req_valid     (cache_req_valid),
      .req_we        (1'b0),
      .req_addr      (active_paddr),
      .req_wdata     (32'd0),
      .req_size      (2'b10),
      .resp_rdata    (cache_rdata),
      .resp_ready    (cache_ready),
      .mem_req_valid (imem_unused_valid),
      .mem_req_we    (imem_unused_we),
      .mem_req_addr  (imem_addr),
      .mem_req_wdata (imem_unused_wdata),
      .mem_req_size  (imem_unused_size),
      .mem_resp_rdata(imem_rdata),
      .mem_resp_ready(1'b1),
      .hit_count     (icache_hits),
      .miss_count    (icache_misses)
  );

  // Keep instance name `imem_inst` for tb_core.sv $readmemh
  imem #(.DEPTH(4096)) imem_inst (
      .addr (imem_addr),
      .rdata(imem_rdata)
  );

  // ---------------- Next-PC priority: EX redirect > BP prediction > PC+4 ----------------
  always_comb begin
    if (pc_sel_jump)     pc_d = pc_jump_target;
    else if (pred_taken) pc_d = pred_target;
    else                 pc_d = pc_q + 32'd4;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)            pc_q <= 32'd0;
    else if (global_stall) pc_q <= pc_q;           // Freeze PC during cache/TLB stall
    else if (pc_sel_jump)  pc_q <= pc_jump_target; // Redirect overrides load-use stall
    else if (!stall)       pc_q <= pc_d;
  end

  // Hold finished instruction/translation if the other stage is still stalling
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fetch_done_q     <= 1'b0;
      saved_instr_q    <= 32'h0000_0013;
      tlb_translated_q <= 1'b0;
      saved_paddr_q    <= 32'd0;
    end else if (global_stall) begin
      if (fetch_active && address_ready && cache_ready) begin
        fetch_done_q     <= 1'b1;
        saved_instr_q    <= cache_rdata;
        tlb_translated_q <= 1'b0;
      end else if (fetch_active && !tlb_translated_q && tlb_hit) begin
        tlb_translated_q <= 1'b1;
        saved_paddr_q    <= tlb_paddr;
      end
    end else if (stall && !pc_sel_jump) begin
      if (!fetch_done_q) begin
        fetch_done_q     <= 1'b1;
        saved_instr_q    <= cache_rdata;
        tlb_translated_q <= 1'b0;
      end
    end else begin
      fetch_done_q     <= 1'b0;
      tlb_translated_q <= 1'b0;
    end
  end

  assign pc_out    = pc_q;
  assign instr_out = fetch_done_q ? saved_instr_q : cache_rdata;

endmodule : if_stage
