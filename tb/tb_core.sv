`timescale 1ns/1ps

module tb_core;

  logic clk   = 1'b0;
  logic rst_n = 1'b0;

  core_top dut (
      .clk  (clk),
      .rst_n(rst_n)
  );

  always #5 clk <= ~clk;

  integer trace_fd;
  string  program_hex;
  int     max_cycles;
  int     cycle_count   = 0;
  int     retired_count = 0;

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
    $finish;
  end

  logic [31:0] retire_pc;
  assign retire_pc = dut.memwb_pc4_q - 32'd4;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      // Held in reset: no trace logging
    end else if (dut.memwb_valid_q) begin
      retired_count <= retired_count + 1;
      if (dut.memwb_ctrl_q.is_ebreak) begin
        int ic_tot, dc_tot, it_tot, dt_tot;
        int total_ret;
        total_ret = retired_count + 1;
        ic_tot = int'(dut.icache_hits) + int'(dut.icache_misses);
        dc_tot = int'(dut.dcache_hits) + int'(dut.dcache_misses);
        it_tot = int'(dut.itlb_hits)   + int'(dut.itlb_misses);
        dt_tot = int'(dut.dtlb_hits)   + int'(dut.dtlb_misses);

        $fclose(trace_fd);
        $display("tb_core: EBREAK retired at PC=0x%08h after %0d cycles (%s)",
                 retire_pc, cycle_count, program_hex);
        $display("== Phase 3 Stats: retired=%0d, CPI=%.2f ==",
                 total_ret, (total_ret > 0) ? (real'(cycle_count) / real'(total_ret)) : 0.0);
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
        $finish;
      end else if (dut.memwb_ctrl_q.reg_write && (dut.memwb_rd_addr_q != 5'd0)) begin
        $fdisplay(trace_fd, "%08h R %0d %08h",
                  retire_pc, dut.memwb_rd_addr_q, dut.memwb_wb_data_q);
      end else if (dut.memwb_ctrl_q.mem_write) begin
        $fdisplay(trace_fd, "%08h M %08h %08h %0d",
                  retire_pc, dut.memwb_store_addr_q, dut.memwb_store_data_q,
                  dut.memwb_ctrl_q.mem_size);
      end
    end
  end

endmodule : tb_core
