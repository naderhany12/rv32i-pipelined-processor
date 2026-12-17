// ============================================================
// hazard_unit.sv — PHASE 1 STUB
// ------------------------------------------------------------
// As shipped, this module outputs no forwarding and no stalls,
// so back-to-back RAW hazards and load-use hazards compute
// wrong results.
//
// Phase 1 TODO:
//   1. FORWARDING (fwd_a_sel, fwd_b_sel):
//      Compare idex_rs1_addr / idex_rs2_addr against:
//        - exmem_rd_addr (when exmem_reg_write && exmem_rd_addr != 0) -> 2'b01
//        - memwb_rd_addr (when memwb_reg_write && memwb_rd_addr != 0) -> 2'b10
//      EX/MEM (2'b01) MUST take priority over MEM/WB (2'b10).
//
//   2. LOAD-USE STALL (stall_if, stall_id, bubble_ex):
//      When idex_mem_read && (idex_rd_addr != 0) &&
//           (idex_rd_addr == id_rs1_addr || idex_rd_addr == id_rs2_addr):
//      Assert stall_if = 1, stall_id = 1, bubble_ex = 1 for 1 cycle.
// ============================================================
module hazard_unit import rv32i_pkg::*; (
    input  logic [4:0] id_rs1_addr,
    input  logic [4:0] id_rs2_addr,

    input  logic [4:0] idex_rs1_addr,
    input  logic [4:0] idex_rs2_addr,
    input  logic [4:0] idex_rd_addr,
    input  logic       idex_mem_read,

    input  logic [4:0] exmem_rd_addr,
    input  logic       exmem_reg_write,

    input  logic [4:0] memwb_rd_addr,
    input  logic       memwb_reg_write,

    output logic [1:0] fwd_a_sel,
    output logic [1:0] fwd_b_sel,
    output logic       stall_if,
    output logic       stall_id,
    output logic       bubble_ex
);

  /* verilator lint_off UNUSEDSIGNAL */
  // ---------------- STUB: replace below in Phase 1 ----------------
  always_comb begin
    // 1. Default values (no forwarding, no stall)
    fwd_a_sel = 2'b00;
    fwd_b_sel = 2'b00;
    stall_if  = 1'b0;
    stall_id  = 1'b0;
    bubble_ex = 1'b0;

    // 2. Forwarding for Operand A (rs1) — EX/MEM has priority over MEM/WB
    if (exmem_reg_write && (exmem_rd_addr != 5'd0) && (exmem_rd_addr == idex_rs1_addr)) begin
      fwd_a_sel = 2'b01;
    end else if (memwb_reg_write && (memwb_rd_addr != 5'd0) && (memwb_rd_addr == idex_rs1_addr)) begin
      fwd_a_sel = 2'b10;
    end

    // 3. Forwarding for Operand B (rs2) — EX/MEM has priority over MEM/WB
    if (exmem_reg_write && (exmem_rd_addr != 5'd0) && (exmem_rd_addr == idex_rs2_addr)) begin
      fwd_b_sel = 2'b01;
    end else if (memwb_reg_write && (memwb_rd_addr != 5'd0) && (memwb_rd_addr == idex_rs2_addr)) begin
      fwd_b_sel = 2'b10;
    end

    // 4. 1-Cycle Load-Use Stall
    if (idex_mem_read && (idex_rd_addr != 5'd0) &&
       ((idex_rd_addr == id_rs1_addr) || (idex_rd_addr == id_rs2_addr))) begin
      stall_if  = 1'b1;
      stall_id  = 1'b1;
      bubble_ex = 1'b1;
    end
  end
  // ---------------- end stub ----------------
  /* verilator lint_on UNUSEDSIGNAL */

endmodule : hazard_unit
