// ============================================================
// mem_stage.sv — Data memory stage with D-TLB, PTW, D-Cache, and dmem
// ============================================================
module mem_stage import rv32i_pkg::*; (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        global_stall,
    input  logic        valid,
    input  ctrl_t       ctrl,
    input  logic [31:0] alu_result,   // Virtual byte address
    input  logic [31:0] store_data,
    output logic [31:0] mem_rdata,
    output logic        mem_stall,
    output logic [31:0] dcache_hits,
    output logic [31:0] dcache_misses,
    output logic [31:0] dtlb_hits,
    output logic [31:0] dtlb_misses
);

  logic        mem_op_valid, mem_req_active, mem_done_q, tlb_translated_q;
  logic [31:0] saved_rdata_q, saved_paddr_q;

  assign mem_op_valid   = valid && (ctrl.mem_read || ctrl.mem_write);
  assign mem_req_active = rst_n && mem_op_valid && !mem_done_q;

  // ---------------- D-TLB & Page Table Walker ----------------
  logic        tlb_lookup_valid, tlb_hit;
  logic [31:0] tlb_paddr, active_paddr;
  logic [2:0]  dtlb_perm;

  logic        ptw_refill_en;
  logic [19:0] ptw_refill_vpn, ptw_refill_ppn;

  assign tlb_lookup_valid = mem_req_active && !tlb_translated_q;
  assign active_paddr     = tlb_translated_q ? saved_paddr_q : tlb_paddr;

  tlb #(.ENTRIES(8), .PAGE_BITS(12)) dtlb_inst (
      .clk         (clk),
      .rst_n       (rst_n),
      .lookup_valid(tlb_lookup_valid),
      .vaddr       (alu_result),
      .tlb_hit     (tlb_hit),
      .paddr       (tlb_paddr),
      .paddr_perm  (dtlb_perm),
      .refill_en   (ptw_refill_en),
      .refill_vpn  (ptw_refill_vpn),
      .refill_ppn  (ptw_refill_ppn),
      .refill_perm (3'b110), // R=1, W=1, X=0
      .hit_count   (dtlb_hits),
      .miss_count  (dtlb_misses)
  );

  page_table_walker #(.PAGE_BITS(12), .NUM_PAGES(16), .WALK_LATENCY(3)) dtlb_ptw_inst (
      .clk       (clk),
      .rst_n     (rst_n),
      .miss_valid(tlb_lookup_valid && !tlb_hit),
      .miss_vpn  (alu_result[31:12]),
      .refill_en (ptw_refill_en),
      .refill_vpn(ptw_refill_vpn),
      .refill_ppn(ptw_refill_ppn)
  );

  // ---------------- D-Cache & Backing dmem ----------------
  logic        address_ready, cache_req_valid, cache_ready;
  logic [31:0] cache_rdata, rdata_extended;
  logic        dmem_req_valid, dmem_req_we;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
  logic [1:0]  dmem_size;

  assign address_ready   = tlb_translated_q || tlb_hit;
  assign cache_req_valid = mem_req_active && address_ready;
  assign mem_stall       = mem_req_active && (!address_ready || !cache_ready);

  cache #(
      .NUM_SETS  (16),
      .BLOCK_SIZE(16),
      .ASSOC     (1) // Switch to 2 to compare 2-way set-associative
  ) dcache_inst (
      .clk           (clk),
      .rst_n         (rst_n),
      .req_valid     (cache_req_valid),
      .req_we        (ctrl.mem_write),
      .req_addr      (active_paddr),
      .req_wdata     (store_data),
      .req_size      (ctrl.mem_size),
      .resp_rdata    (cache_rdata),
      .resp_ready    (cache_ready),
      .mem_req_valid (dmem_req_valid),
      .mem_req_we    (dmem_req_we),
      .mem_req_addr  (dmem_addr),
      .mem_req_wdata (dmem_wdata),
      .mem_req_size  (dmem_size),
      .mem_resp_rdata(dmem_rdata),
      .mem_resp_ready(1'b1),
      .hit_count     (dcache_hits),
      .miss_count    (dcache_misses)
  );

  dmem #(.BYTES(16384)) dmem_inst (
      .clk        (clk),
      .addr       (dmem_addr),
      .wdata      (dmem_wdata),
      .we         (dmem_req_valid && dmem_req_we),
      .size       (dmem_size),
      .is_unsigned(1'b1),
      .rdata      (dmem_rdata)
  );

  // Sign- or zero-extend byte/halfword loads
  always_comb begin
    unique case (ctrl.mem_size)
      2'b00:   rdata_extended = ctrl.mem_unsigned ? {24'd0, cache_rdata[7:0]}
                                                  : {{24{cache_rdata[7]}}, cache_rdata[7:0]};
      2'b01:   rdata_extended = ctrl.mem_unsigned ? {16'd0, cache_rdata[15:0]}
                                                  : {{16{cache_rdata[15]}}, cache_rdata[15:0]};
      default: rdata_extended = cache_rdata;
    endcase
  end

  // Hold finished load/translation if I-side is still stalling
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mem_done_q       <= 1'b0;
      saved_rdata_q    <= 32'd0;
      tlb_translated_q <= 1'b0;
      saved_paddr_q    <= 32'd0;
    end else if (global_stall) begin
      if (mem_req_active && address_ready && cache_ready) begin
        mem_done_q       <= 1'b1;
        saved_rdata_q    <= rdata_extended;
        tlb_translated_q <= 1'b0;
      end else if (mem_req_active && !tlb_translated_q && tlb_hit) begin
        tlb_translated_q <= 1'b1;
        saved_paddr_q    <= tlb_paddr;
      end
    end else begin
      mem_done_q       <= 1'b0;
      tlb_translated_q <= 1'b0;
    end
  end

  assign mem_rdata = mem_done_q ? saved_rdata_q : rdata_extended;

endmodule : mem_stage
