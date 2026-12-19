// ============================================================
// cache.sv — Configurable Direct-Mapped / 2-Way Cache
// ------------------------------------------------------------
// Write policy : Write-Through, Write-No-Allocate
// Replacement  : LRU (only active when ASSOC == 2)
// ============================================================
module cache #(
    parameter int NUM_SETS           = 16,
    parameter int BLOCK_SIZE         = 16, // bytes per cache line (16B = 4 words)
    parameter int ASSOC              = 1,  // 1 = direct-mapped, 2 = 2-way
    parameter int WRITE_MISS_LATENCY = 2   // stall cycles on write miss
) (
    input  logic        clk,
    input  logic        rst_n,

    // CPU-side interface
    input  logic        req_valid,
    input  logic        req_we,
    input  logic [31:0] req_addr,
    input  logic [31:0] req_wdata,
    input  logic [1:0]  req_size,
    output logic [31:0] resp_rdata,
    output logic        resp_ready,

    // Backing-memory interface (imem / dmem)
    output logic        mem_req_valid,
    output logic        mem_req_we,
    output logic [31:0] mem_req_addr,
    output logic [31:0] mem_req_wdata,
    output logic [1:0]  mem_req_size,
    input  logic [31:0] mem_resp_rdata,
    input  logic        mem_resp_ready,

    // Performance counters
    output logic [31:0] hit_count,
    output logic [31:0] miss_count
);

  // ============================================================
  // 1. Address geometry (auto-calculated from parameters)
  //    Default (16 sets, 16B block): [31:8] tag | [7:4] set | [3:2] word | [1:0] byte
  // ============================================================
  localparam int WORDS_PER_LINE   = BLOCK_SIZE / 4;
  localparam int BYTE_OFFSET_BITS = $clog2(BLOCK_SIZE);
  localparam int WORD_OFFSET_BITS = $clog2(WORDS_PER_LINE);
  localparam int SET_INDEX_BITS   = $clog2(NUM_SETS);
  localparam int TAG_BITS         = 32 - SET_INDEX_BITS - BYTE_OFFSET_BITS;
  localparam int WAY_BITS         = (ASSOC > 1) ? $clog2(ASSOC) : 1;
  localparam int WAIT_CNT_BITS    = (WRITE_MISS_LATENCY > 1) ? $clog2(WRITE_MISS_LATENCY) : 1;

  // ============================================================
  // 2. Cache storage
  // ============================================================
  logic                valid_bits [NUM_SETS][ASSOC];
  logic [TAG_BITS-1:0] tags       [NUM_SETS][ASSOC];
  logic [31:0]         data_lines [NUM_SETS][ASSOC][WORDS_PER_LINE];
  logic                lru_way_q  [NUM_SETS]; // Next way to evict (for ASSOC == 2)

  // ============================================================
  // 3. FSM states & registers saved while handling a miss
  // ============================================================
  typedef enum logic [1:0] {
    IDLE,       // Accepting requests from CPU
    REFILL,     // Read miss: loading all words of the line from memory
    WRITE_MISS, // Write miss: waiting memory latency before writing through
    RESPOND     // Returning completed result to CPU
  } state_e;

  state_e                      state_q;
  logic [31:0]                 saved_addr_q;
  logic [31:0]                 saved_wdata_q;
  logic [1:0]                  saved_size_q;
  logic [WAY_BITS-1:0]         saved_way_q;
  logic [WORD_OFFSET_BITS-1:0] refill_word_q;
  logic [WAIT_CNT_BITS-1:0]    write_wait_q;

  // Address fields for the incoming CPU request
  logic [TAG_BITS-1:0]         req_tag;
  logic [SET_INDEX_BITS-1:0]   req_set;
  logic [WORD_OFFSET_BITS-1:0] req_word_offset;
  logic [1:0]                  req_byte_offset;

  assign req_tag         = req_addr[31 : SET_INDEX_BITS + BYTE_OFFSET_BITS];
  assign req_set         = req_addr[SET_INDEX_BITS + BYTE_OFFSET_BITS - 1 : BYTE_OFFSET_BITS];
  assign req_word_offset = req_addr[BYTE_OFFSET_BITS - 1 : 2];
  assign req_byte_offset = req_addr[1:0];

  // Address fields derived from the saved miss address
  logic [TAG_BITS-1:0]         saved_tag;
  logic [SET_INDEX_BITS-1:0]   saved_set;
  logic [WORD_OFFSET_BITS-1:0] saved_word_offset;
  logic [1:0]                  saved_byte_offset;

  assign saved_tag         = saved_addr_q[31 : SET_INDEX_BITS + BYTE_OFFSET_BITS];
  assign saved_set         = saved_addr_q[SET_INDEX_BITS + BYTE_OFFSET_BITS - 1 : BYTE_OFFSET_BITS];
  assign saved_word_offset = saved_addr_q[BYTE_OFFSET_BITS - 1 : 2];
  assign saved_byte_offset = saved_addr_q[1:0];

  // ============================================================
  // 4. Sub-word helpers (for lb/lbu/lh/lhu and sb/sh)
  // ============================================================
  function automatic logic [31:0] extract_subword(
      input logic [31:0] word,
      input logic [1:0]  byte_offset
  );
    unique case (byte_offset)
      2'b00:   extract_subword = word;
      2'b01:   extract_subword = {8'd0,  word[31:8]};
      2'b10:   extract_subword = {16'd0, word[31:16]};
      default: extract_subword = {24'd0, word[31:24]};
    endcase
  endfunction

  function automatic logic [31:0] update_subword(
      input logic [31:0] old_word,
      input logic [31:0] new_data,
      input logic [1:0]  byte_offset,
      input logic [1:0]  size
  );
    update_subword = old_word;
    unique case (size)
      2'b00: begin // sb (byte)
        unique case (byte_offset)
          2'b00:   update_subword[7:0]   = new_data[7:0];
          2'b01:   update_subword[15:8]  = new_data[7:0];
          2'b10:   update_subword[23:16] = new_data[7:0];
          default: update_subword[31:24] = new_data[7:0];
        endcase
      end
      2'b01: begin // sh (halfword)
        if (byte_offset[1]) update_subword[31:16] = new_data[15:0];
        else                update_subword[15:0]  = new_data[15:0];
      end
      default: begin // sw (word)
        update_subword = new_data;
      end
    endcase
  endfunction

  // ============================================================
  // 5. Tag comparison & victim selection
  // ============================================================
  logic                is_hit;
  logic [WAY_BITS-1:0] hit_way;
  logic [WAY_BITS-1:0] victim_way;

  always_comb begin
    is_hit  = 1'b0;
    hit_way = '0;
    for (int w = 0; w < ASSOC; w++) begin
      if (valid_bits[req_set][w] && (tags[req_set][w] == req_tag)) begin
        is_hit  = 1'b1;
        hit_way = WAY_BITS'(w);
      end
    end
  end

  // Generate avoids out-of-range index [1] warnings when ASSOC == 1
  generate
    if (ASSOC == 2) begin : gen_victim_2way
      always_comb begin
        if (!valid_bits[req_set][0])      victim_way = WAY_BITS'(0);
        else if (!valid_bits[req_set][1]) victim_way = WAY_BITS'(1);
        else                              victim_way = WAY_BITS'(lru_way_q[req_set]);
      end
    end else begin : gen_victim_direct_mapped
      assign victim_way = '0;
    end
  endgenerate

  // ============================================================
  // 6. Combinational outputs (what goes on the wires this cycle)
  // ============================================================
  always_comb begin
    resp_rdata    = 32'd0;
    resp_ready    = 1'b0;
    mem_req_valid = 1'b0;
    mem_req_we    = 1'b0;
    mem_req_addr  = 32'd0;
    mem_req_wdata = 32'd0;
    mem_req_size  = 2'b10;

    unique case (state_q)
      IDLE: begin
        if (!req_valid) begin
          resp_ready = 1'b1;
        end else if (!req_we && is_hit) begin
          // Read hit: return cached word immediately
          resp_ready = 1'b1;
          resp_rdata = extract_subword(data_lines[req_set][hit_way][req_word_offset],
                                       req_byte_offset);
        end else if (req_we && is_hit) begin
          // Write hit: write through to backing memory immediately
          mem_req_valid = 1'b1;
          mem_req_we    = 1'b1;
          mem_req_addr  = req_addr;
          mem_req_wdata = req_wdata;
          mem_req_size  = req_size;
          resp_ready    = mem_resp_ready;
        end else begin
          // Any miss: stall CPU while FSM services it
          resp_ready = 1'b0;
        end
      end

      REFILL: begin
        // Fetch full 32-bit aligned words sequentially into the cache line
        mem_req_valid = 1'b1;
        mem_req_we    = 1'b0;
        mem_req_addr  = {saved_tag, saved_set, refill_word_q, 2'b00};
        mem_req_size  = 2'b10;
        resp_ready    = 1'b0;
      end

      WRITE_MISS: begin
        resp_ready = 1'b0;
        if (write_wait_q == WAIT_CNT_BITS'(WRITE_MISS_LATENCY - 1)) begin
          mem_req_valid = 1'b1;
          mem_req_we    = 1'b1;
          mem_req_addr  = saved_addr_q;
          mem_req_wdata = saved_wdata_q;
          mem_req_size  = saved_size_q;
        end
      end

      RESPOND: begin
        resp_ready = 1'b1;
        resp_rdata = extract_subword(data_lines[saved_set][saved_way_q][saved_word_offset],
                                     saved_byte_offset);
      end

      default: resp_ready = 1'b0;
    endcase
  end

  // ============================================================
  // 7. Sequential state updates (on every rising clock edge)
  // ============================================================
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q       <= IDLE;
      saved_addr_q  <= 32'd0;
      saved_wdata_q <= 32'd0;
      saved_size_q  <= 2'd0;
      saved_way_q   <= '0;
      refill_word_q <= '0;
      write_wait_q  <= '0;
      hit_count     <= 32'd0;
      miss_count    <= 32'd0;
      for (int s = 0; s < NUM_SETS; s++) begin
        lru_way_q[s] <= 1'b0;
        for (int w = 0; w < ASSOC; w++) begin
          valid_bits[s][w] <= 1'b0;
          tags[s][w]       <= '0;
          for (int k = 0; k < WORDS_PER_LINE; k++) begin
            data_lines[s][w][k] <= 32'd0;
          end
        end
      end
    end else begin
      unique case (state_q)
        IDLE: begin
          if (req_valid) begin
            if (!req_we && is_hit) begin
              hit_count <= hit_count + 32'd1;
              if (ASSOC == 2) lru_way_q[req_set] <= ~hit_way[0];
            end else if (req_we && is_hit) begin
              if (mem_resp_ready) begin
                data_lines[req_set][hit_way][req_word_offset] <=
                    update_subword(data_lines[req_set][hit_way][req_word_offset],
                                   req_wdata, req_byte_offset, req_size);
                hit_count <= hit_count + 32'd1;
                if (ASSOC == 2) lru_way_q[req_set] <= ~hit_way[0];
              end
            end else if (!req_we && !is_hit) begin
              saved_addr_q  <= req_addr;
              saved_way_q   <= victim_way;
              refill_word_q <= '0;
              miss_count    <= miss_count + 32'd1;
              state_q       <= REFILL;
            end else begin
              saved_addr_q  <= req_addr;
              saved_wdata_q <= req_wdata;
              saved_size_q  <= req_size;
              write_wait_q  <= '0;
              miss_count    <= miss_count + 32'd1;
              state_q       <= WRITE_MISS;
            end
          end
        end

        REFILL: begin
          if (mem_resp_ready) begin
            data_lines[saved_set][saved_way_q][refill_word_q] <= mem_resp_rdata;
            if (refill_word_q == WORD_OFFSET_BITS'(WORDS_PER_LINE - 1)) begin
              valid_bits[saved_set][saved_way_q] <= 1'b1;
              tags[saved_set][saved_way_q]       <= saved_tag;
              if (ASSOC == 2) lru_way_q[saved_set] <= ~saved_way_q[0];
              state_q <= RESPOND;
            end else begin
              refill_word_q <= refill_word_q + WORD_OFFSET_BITS'(1);
            end
          end
        end

        WRITE_MISS: begin
          if (write_wait_q == WAIT_CNT_BITS'(WRITE_MISS_LATENCY - 1)) begin
            if (mem_resp_ready) state_q <= RESPOND;
          end else begin
            write_wait_q <= write_wait_q + WAIT_CNT_BITS'(1);
          end
        end

        RESPOND: begin
          state_q <= IDLE;
        end

        default: state_q <= IDLE;
      endcase
    end
  end

endmodule : cache
