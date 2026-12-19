// ============================================================
// tb_core.sv — Verilator 5+ self-checking testbench harness.
//
// Loads a .hex program into instruction memory, dumps waveforms
// to dump.vcd, writes retirement traces to retire_log.txt, and
// halts cleanly when EBREAK retires, on a precise trap (when
// TRAP_ENABLE_VEC == 0), or after MAX_CYCLES.
//
// Log format (matches sw/golden_model.py):
//   <pc_hex> R <rd_dec> <wdata_hex>          (reg writes, rd != 0)
//   <pc_hex> M <addr_hex> <data_hex> <size>  (stores)
// ============================================================
`timescale 1ns/1ps

module tb_core #(
    parameter int          USE_DYNAMIC_BP  = 1,             // 1 = 2-bit BHT+BTB, 0 = Static NT
    parameter int          TRAP_ENABLE_VEC = 0,             // 0 = halt on trap, 1 = jump to TRAP_VECTOR
    parameter logic [31:0] TRAP_VECTOR     = 32'h0000_0100  // Optional trap handler PC
);

  logic clk   = 1'b0;
  logic rst_n = 1'b0;

  core_top #(
      .USE_DYNAMIC_BP (USE_DYNAMIC_BP),
      .TRAP_ENABLE_VEC(TRAP_ENABLE_VEC),
      .TRAP_VECTOR    (TRAP_VECTOR)
  ) dut (
      .clk  (clk),
      .rst_n(rst_n)
  );

  always #5 clk <= ~clk;

  integer trace_fd;
  string  program_hex;
  int     max_cycles;
  int     cycle_count = 0;

  // Phase 2: Performance & trap counters
  int     retired_count;
  int     bp_total_count;
  int     bp_miss_count;
  int     trap_count;

  function automatic string cause_name(input logic [3:0] cause);
    case (cause)
      4'd0:    return "instruction address misaligned";
      4'd2:    return "illegal instruction";
      4'd4:    return "load address misaligned";
      4'd6:    return "store address misaligned";
      4'd11:   return "ECALL";
      default: return "unknown";
    endcase
  endfunction

  function automatic void report_stats(input int final_retired, input int final_traps);
    real cpi_val;
    real miss_pct;
    int  ic_tot, dc_tot, it_tot, dt_tot;

    cpi_val  = (final_retired > 0) ? (real'(cycle_count) / real'(final_retired)) : 0.0;
    miss_pct = (bp_total_count > 0) ? (100.0 * real'(bp_miss_count) / real'(bp_total_count)) : 0.0;
    ic_tot   = int'(dut.icache_hits) + int'(dut.icache_misses);
    dc_tot   = int'(dut.dcache_hits) + int'(dut.dcache_misses);
    it_tot   = int'(dut.itlb_hits)   + int'(dut.itlb_misses);
    dt_tot   = int'(dut.dtlb_hits)   + int'(dut.dtlb_misses);

    $display("tb_core: stats bp_mode=%0s cycles=%0d retired=%0d CPI=%.2f branches=%0d mispredicts=%0d miss_rate=%.1f%% traps=%0d",
             (USE_DYNAMIC_BP != 0) ? "dynamic" : "static",
             cycle_count, final_retired, cpi_val,
             bp_total_count, bp_miss_count, miss_pct, final_traps);
    $display("== Phase 3 Memory Hierarchy Stats ==");
    $display("  I-Cache: hits=%0d misses=%0d (hit rate=%.1f%%)",
             dut.icache_hits, dut.icache_misses,
             (ic_tot > 0) ? (100.0 * real'(dut.icache_hits) / real'(ic_tot)) : 0.0);
    $display("  D-Cache: hits=%0d misses=%0d (hit rate=%.1f%%)",
             dut.dcache_hits, dut.dcache_misses,
             (dc_tot > 0) ? (100.0 * real'(dut.dcache_hits) / real'(dc_tot)) : 0.0);
    $display("  I-TLB  : hits=%0d misses=%0d (hit rate=%.1f%%)",
             dut.itlb_hits, dut.itlb_misses,
             (it_tot > 0) ? (100.0 * real'(dut.itlb_hits) / real'(it_tot)) : 0.0);
    $display("  D-TLB  : hits=%0d misses=%0d (hit rate=%.1f%%)",
             dut.dtlb_hits, dut.dtlb_misses,
             (dt_tot > 0) ? (100.0 * real'(dut.dtlb_hits) / real'(dt_tot)) : 0.0);
  endfunction

  initial begin
    if (!$value$plusargs("PROGRAM=%s", program_hex))
      program_hex = "tb/programs/sample_hazards.hex";
    if (!$value$plusargs("MAX_CYCLES=%d", max_cycles))
      max_cycles = 1000;

    $dumpfile("dump.vcd");
    $dumpvars(0, tb_core);

    $readmemh(program_hex, dut.if_stage_inst.imem_inst.mem);

    trace_fd = $fopen("retire_log.txt", "w");
    if (trace_fd == 0) begin
      $fatal(1, "ERROR: could not open retire_log.txt for writing");
    end

    rst_n = 1'b0;
    repeat (2) @(posedge clk);
    rst_n = 1'b1;

    while (cycle_count < max_cycles) begin
      @(posedge clk);
      cycle_count++;
    end

    $fclose(trace_fd);
    $display("tb_core: reached MAX_CYCLES (%0d) on %s", max_cycles, program_hex);
    report_stats(retired_count, trap_count);
    $finish;
  end

  logic [31:0] retire_pc;
  assign retire_pc = dut.memwb_pc4_q - 32'd4;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      retired_count  <= 0;
      bp_total_count <= 0;
      bp_miss_count  <= 0;
      trap_count     <= 0;
    end else begin
      // bp_update_en is gated by !global_stall in core_top so stalled branches count once
      if (dut.bp_update_en)     bp_total_count <= bp_total_count + 1;
      if (dut.bp_mispredict_ex) bp_miss_count  <= bp_miss_count + 1;

      if (dut.memwb_valid_q) begin
        if (dut.memwb_exc_valid_q) begin
          trap_count <= trap_count + 1;
          $display("tb_core: TRAP mcause=%0d (%s) at PC=0x%08h (mepc=0x%08h) after %0d cycles (%s)",
                   dut.memwb_exc_cause_q, cause_name(dut.memwb_exc_cause_q),
                   retire_pc, dut.mepc_q, cycle_count, program_hex);
          if (TRAP_ENABLE_VEC == 0) begin
            $fclose(trace_fd);
            report_stats(retired_count, trap_count + 1);
            $finish;
          end
        end else if (dut.memwb_ctrl_q.is_ebreak) begin
          $fclose(trace_fd);
          $display("tb_core: EBREAK retired at PC=0x%08h after %0d cycles (%s)",
                   retire_pc, cycle_count, program_hex);
          report_stats(retired_count + 1, trap_count);
          $finish;
        end else begin
          retired_count <= retired_count + 1;
          if (dut.memwb_ctrl_q.reg_write && (dut.memwb_rd_addr_q != 5'd0)) begin
            $fdisplay(trace_fd, "%08h R %0d %08h",
                      retire_pc, dut.memwb_rd_addr_q, dut.memwb_wb_data_q);
          end else if (dut.memwb_ctrl_q.mem_write) begin
            $fdisplay(trace_fd, "%08h M %08h %08h %0d",
                      retire_pc, dut.memwb_store_addr_q, dut.memwb_store_data_q,
                      dut.memwb_ctrl_q.mem_size);
          end
        end
      end
    end
  end

endmodule : tb_core
