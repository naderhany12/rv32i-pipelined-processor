# ============================================================
# Makefile — RV32I Pipelined Core (Verilator 5+)
# ============================================================
VERILATOR  = verilator
PYTHON     ?= python3
TOP_MODULE ?= tb_core
BUILD_DIR  = obj_dir
SIM_BIN    = $(BUILD_DIR)/V$(TOP_MODULE)

COV_DIR     = obj_dir_cov
COV_VEC_DIR = obj_dir_cov_vec
COV_OUT_DIR = coverage
COV_SIM     = $(COV_DIR)/V$(TOP_MODULE)
COV_VEC_SIM = $(COV_VEC_DIR)/V$(TOP_MODULE)

PROGRAM    ?= tb/programs/sample_hazards.s
MAX_CYCLES ?= 1000
COV_CYCLES ?= 2000

# List rv32i_pkg.sv first so all modules see shared types
RTL_SRCS = rtl/rv32i_pkg.sv \
           rtl/regfile.sv \
           rtl/alu.sv \
           rtl/imem.sv \
           rtl/dmem.sv \
           rtl/if_stage.sv \
           rtl/id_stage.sv \
           rtl/ex_stage.sv \
           rtl/mem_stage.sv \
           rtl/wb_stage.sv \
           rtl/hazard_unit.sv \
           rtl/branch_predictor.sv \
           rtl/cache.sv \
           rtl/tlb.sv \
           rtl/core_top.sv

TB_SRCS  = tb/tb_core.sv

# Verilator 5 flags
VFLAGS = --binary --timing --trace --assert -Wall \
         --timescale 1ns/1ps \
         -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
         --top-module $(TOP_MODULE) \
         --Mdir $(BUILD_DIR)

VFLAGS_COV = --binary --timing --assert --coverage-user -Wall \
             --timescale 1ns/1ps \
             -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM \
             --top-module $(TOP_MODULE)

.PHONY: all build test assemble coverage clean

all: test

build: $(SIM_BIN)

$(SIM_BIN): $(RTL_SRCS) $(TB_SRCS)
	$(VERILATOR) $(VFLAGS) $(RTL_SRCS) $(TB_SRCS)

$(COV_SIM): $(RTL_SRCS) $(TB_SRCS)
	$(VERILATOR) $(VFLAGS_COV) --Mdir $(COV_DIR) $(RTL_SRCS) $(TB_SRCS)

$(COV_VEC_SIM): $(RTL_SRCS) $(TB_SRCS)
	$(VERILATOR) $(VFLAGS_COV) --Mdir $(COV_VEC_DIR) -GTRAP_ENABLE_VEC=1 -GTRAP_VECTOR=32 $(RTL_SRCS) $(TB_SRCS)

test: build
	$(PYTHON) sw/run_test.py $(PROGRAM) --sim $(SIM_BIN) --max-cycles $(MAX_CYCLES)

assemble:
	$(PYTHON) sw/asm.py $(PROGRAM)

coverage: $(COV_SIM) $(COV_VEC_SIM)
	@rm -rf $(COV_OUT_DIR) coverage.dat
	@mkdir -p $(COV_OUT_DIR)/raw $(COV_OUT_DIR)/annotated
	@set -e; \
	for prog in tb/programs/*.s; do \
	  [ "$$prog" = "tb/programs/phase2_trap_vec.s" ] && continue; \
	  base=$$(basename "$$prog" .s); \
	  echo "=== [COV] $$prog ==="; \
	  out=$$($(PYTHON) sw/run_test.py "$$prog" --sim $(COV_SIM) --max-cycles $(COV_CYCLES) 2>&1) || { echo "$$out"; exit 1; }; \
	  echo "$$out" | grep -E "PASS|TRAP"; \
	  mv coverage.dat "$(COV_OUT_DIR)/raw/$$base.dat"; \
	done
	@echo "=== [COV] tb/programs/phase2_trap_vec.s (TRAP_ENABLE_VEC=1, TRAP_VECTOR=0x20) ==="
	@out=$$($(PYTHON) sw/run_test.py tb/programs/phase2_trap_vec.s --sim $(COV_VEC_SIM) --trap-vector 0x20 --max-cycles $(COV_CYCLES) 2>&1) || { echo "$$out"; exit 1; }; \
	echo "$$out" | grep -E "PASS|TRAP"
	@mv coverage.dat "$(COV_OUT_DIR)/raw/phase2_trap_vec.dat"
	@echo "=== Merging functional coverage across all tests ==="
	verilator_coverage --write $(COV_OUT_DIR)/merged.dat $(COV_OUT_DIR)/raw/*.dat
	verilator_coverage --annotate $(COV_OUT_DIR)/annotated --annotate-all --annotate-min 1 $(COV_OUT_DIR)/merged.dat
	@echo "=== Functional Coverage Breakdown (26 Points) ==="
	@grep -n "cov_" $(COV_OUT_DIR)/annotated/tb_core.sv

clean:
	rm -rf $(BUILD_DIR) $(COV_DIR) $(COV_VEC_DIR) $(COV_OUT_DIR) *.vcd retire_log.txt golden_log.txt coverage.dat
