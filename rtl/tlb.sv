// ============================================================
// tlb.sv — Fully-Associative TLB with FIFO replacement
//          + reusable single-level page_table_walker module
// ============================================================
module tlb #(
    parameter int ENTRIES   = 8,
    parameter int PAGE_BITS = 12  // 4 KB pages
) (
    input  logic                  clk,
    input  logic                  rst_n,

    // Address translation lookup
    input  logic                  lookup_valid,
    input  logic [31:0]           vaddr,
    output logic                  tlb_hit,
    output logic [31:0]           paddr,
    output logic [2:0]            paddr_perm, // {R, W, X}

    // Refill interface (driven by page_table_walker)
    input  logic                  refill_en,
    input  logic [31-PAGE_BITS:0] refill_vpn,
    input  logic [31-PAGE_BITS:0] refill_ppn,
    input  logic [2:0]            refill_perm,

    // Performance counters
    output logic [31:0]           hit_count,
    output logic [31:0]           miss_count
);

  localparam int VPN_BITS = 32 - PAGE_BITS;
  localparam int PTR_BITS = (ENTRIES > 1) ? $clog2(ENTRIES) : 1;

  // TLB table entries
  logic                tlb_valid [ENTRIES];
  logic [VPN_BITS-1:0] tlb_vpn   [ENTRIES];
  logic [VPN_BITS-1:0] tlb_ppn   [ENTRIES];
  logic [2:0]          tlb_perm  [ENTRIES];

  logic [PTR_BITS-1:0] replace_ptr_q;   // FIFO eviction pointer
  logic                skip_next_hit_q; // Avoid counting the post-refill lookup as a hit

  logic [VPN_BITS-1:0]  lookup_vpn;
  logic [PAGE_BITS-1:0] page_offset;
  logic [VPN_BITS-1:0]  matched_ppn;
  logic [2:0]           matched_perm;

  assign lookup_vpn  = vaddr[31:PAGE_BITS];
  assign page_offset = vaddr[PAGE_BITS-1:0];

  // Fully-associative VPN search
  always_comb begin
    tlb_hit      = 1'b0;
    matched_ppn  = '0;
    matched_perm = 3'b000;
    if (lookup_valid) begin
      for (int i = 0; i < ENTRIES; i++) begin
        if (tlb_valid[i] && (tlb_vpn[i] == lookup_vpn)) begin
          tlb_hit      = 1'b1;
          matched_ppn  = tlb_ppn[i];
          matched_perm = tlb_perm[i];
        end
      end
    end
  end

  assign paddr      = tlb_hit ? {matched_ppn, page_offset} : vaddr;
  assign paddr_perm = tlb_hit ? matched_perm : 3'b000;

  // Check whether the VPN being refilled already occupies an entry
  logic                entry_exists;
  logic [PTR_BITS-1:0] existing_idx;

  always_comb begin
    entry_exists = 1'b0;
    existing_idx = '0;
    for (int i = 0; i < ENTRIES; i++) begin
      if (tlb_valid[i] && (tlb_vpn[i] == refill_vpn)) begin
        entry_exists = 1'b1;
        existing_idx = PTR_BITS'(i);
      end
    end
  end

  // Refill updates & hit/miss counters
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      replace_ptr_q   <= '0;
      skip_next_hit_q <= 1'b0;
      hit_count       <= 32'd0;
      miss_count      <= 32'd0;
      for (int i = 0; i < ENTRIES; i++) begin
        tlb_valid[i] <= 1'b0;
        tlb_vpn[i]   <= '0;
        tlb_ppn[i]   <= '0;
        tlb_perm[i]  <= 3'b000;
      end
    end else if (refill_en) begin
      if (entry_exists) begin
        tlb_vpn[existing_idx]  <= refill_vpn;
        tlb_ppn[existing_idx]  <= refill_ppn;
        tlb_perm[existing_idx] <= refill_perm;
      end else begin
        tlb_valid[replace_ptr_q] <= 1'b1;
        tlb_vpn[replace_ptr_q]   <= refill_vpn;
        tlb_ppn[replace_ptr_q]   <= refill_ppn;
        tlb_perm[replace_ptr_q]  <= refill_perm;
        replace_ptr_q            <= (replace_ptr_q == PTR_BITS'(ENTRIES - 1))
                                    ? '0
                                    : (replace_ptr_q + PTR_BITS'(1));
      end
      miss_count      <= miss_count + 32'd1;
      skip_next_hit_q <= 1'b1;
    end else if (lookup_valid && tlb_hit) begin
      if (skip_next_hit_q) skip_next_hit_q <= 1'b0;
      else                 hit_count <= hit_count + 32'd1;
    end
  end

endmodule : tlb

// ============================================================
// page_table_walker — Single-level page table walker (PTW)
// ------------------------------------------------------------
// Used by both if_stage and mem_stage. Waits WALK_LATENCY
// cycles on a TLB miss, then pulses refill_en with the PPN.
// ============================================================
module page_table_walker #(
    parameter int PAGE_BITS    = 12,
    parameter int NUM_PAGES    = 16,
    parameter int WALK_LATENCY = 3
) (
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic                  miss_valid, // High when TLB misses
    input  logic [31-PAGE_BITS:0] miss_vpn,   // Virtual page number to resolve
    output logic                  refill_en,  // 1-cycle pulse to refill TLB
    output logic [31-PAGE_BITS:0] refill_vpn,
    output logic [31-PAGE_BITS:0] refill_ppn
);

  localparam int VPN_BITS      = 32 - PAGE_BITS;
  localparam int CNT_BITS      = (WALK_LATENCY > 1) ? $clog2(WALK_LATENCY) : 1;
  localparam int PAGE_IDX_BITS = $clog2(NUM_PAGES);

  logic                walk_busy_q;
  logic [CNT_BITS-1:0] walk_cnt_q;
  logic [VPN_BITS-1:0] saved_vpn_q;

  // Identity-mapped single-level page table (VPN == PPN for first 16 pages)
  logic [VPN_BITS-1:0] page_table [NUM_PAGES];

  initial begin
    for (int i = 0; i < NUM_PAGES; i++) begin
      page_table[i] = VPN_BITS'(i);
    end
  end

  assign refill_en  = walk_busy_q && (walk_cnt_q == CNT_BITS'(WALK_LATENCY - 1));
  assign refill_vpn = saved_vpn_q;
  assign refill_ppn = (saved_vpn_q < VPN_BITS'(NUM_PAGES))
                      ? page_table[saved_vpn_q[PAGE_IDX_BITS-1:0]]
                      : saved_vpn_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      walk_busy_q <= 1'b0;
      walk_cnt_q  <= '0;
      saved_vpn_q <= '0;
    end else if (walk_busy_q) begin
      if (refill_en) begin
        walk_busy_q <= 1'b0;
        walk_cnt_q  <= '0;
      end else begin
        walk_cnt_q <= walk_cnt_q + CNT_BITS'(1);
      end
    end else if (miss_valid) begin
      walk_busy_q <= 1'b1;
      walk_cnt_q  <= '0;
      saved_vpn_q <= miss_vpn;
    end
  end

endmodule : page_table_walker
