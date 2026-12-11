UNAME_S = $(shell uname -s)

OBJ = top.o verilated.o verilated_vcd_c.o loadelf.o interpret.o mac_board.o mac_cuda.o mac_dbdma.o mac_scsi.o mac_control.o mac_swim3.o mac_escc.o fp_iss.o disassemble.o helper.o sparse_mem.o

SV_SRC = core_l1d_l1i.sv core.sv free_fifo.sv mmu_ppc.sv tlb.sv exec.sv decode_ppc.sv mul.sv fpu.sv fpu_fma.sv fpu_f2i.sv fpu_i2f.sv fpu_f2f.sv fp_regfile.sv find_first_set.sv uni_divider.sv l1d.sv l1i.sv machine.vh rob.vh uop.vh fp_ppc.vh fp_nan.vh ram1r1w.sv ram2r1w.sv popcount.sv count_leading_zeros.sv fair_sched.sv ppa32.sv rf4r2w.sv reg_ram1rw.sv l2.sv predecode.sv

ifeq ($(UNAME_S),Linux)
	CXX = clang++-16 -flto
	MAKE = make
	VERILATOR_SRC = /home/dsheffie/local/share/verilator/include/verilated.cpp
	VERILATOR_VCD = /home/dsheffie/local/share/verilator/include/verilated_vcd_c.cpp
	VERILATOR_INC = /home/dsheffie/local/share/verilator/include
	VERILATOR_DPI_INC = /home/dsheffie/local/share/verilator/include/vltstd/
	VERILATOR = /home/dsheffie/local/bin/verilator
	EXTRA_LD = -lcapstone -lboost_program_options  -lboost_serialization
endif

ifeq ($(UNAME_S),FreeBSD)
	CXX = CC -march=native
	VERILATOR_SRC = /opt/local/share/verilator/include/verilated.cpp
	VERILATOR_INC = /opt/local/share/verilator/include
	VERILATOR_VCD = /opt/local/share/verilator/include/verilated_vcd_c.cpp
        EXTRA_LD = -L/usr/local/lib -lcapstone -lboost_program_options  -lboost_serialization
	MAKE = gmake
endif

ifeq ($(UNAME_S),Darwin)
	CXX = clang++ -I/opt/local/include -flto
	VERILATOR_SRC = /Users/dsheffie/local/share/verilator/include/verilated.cpp
	VERILATOR_INC = /Users/dsheffie/local/share/verilator/include
	VERILATOR_VCD = /Users/dsheffie/local/share/verilator/include/verilated_vcd_c.cpp
	VERILATOR_DPI_INC = /Users/dsheffie/local/share/verilator/include/vltstd/
	VERILATOR = /Users/dsheffie/local/bin/verilator
	EXTRA_LD = -L/opt/local/lib -lboost_program_options-mt -lboost_serialization-mt -lcapstone
endif


OPT = -O3 -g -std=c++14 #-fomit-frame-pointer
CXXFLAGS = -std=c++11 -g  $(OPT) -I$(VERILATOR_INC) -I$(VERILATOR_DPI_INC) #-DLINUX_SYSCALL_EMULATION=1
LIBS =  $(EXTRA_LD) -lpthread

# Berkeley SoftFloat-3 (git submodule ./softfloat, the interp_mips/ss10sim pin):
# bit-exact IEEE-754 for the ISS's FP.  Built by its own Makefile; its 8086 NaN
# rules don't matter, interpret.cc applies PowerPC's NaN propagation itself.
SF_BUILD = softfloat/build/Linux-x86_64-GCC
SF_LIB   = $(SF_BUILD)/softfloat.a
CXXFLAGS += -Isoftfloat/source/include

# keep the C++ ISS/checker in step with machine.vh's CPU-model and MIPS IV knobs
# (ENABLE_R10000 implies ENABLE_MIPS4; interpret.hh derives N_TLB_ENTRIES from it)
ifneq ($(shell grep -c '^`define ENABLE_R10000' machine.vh),0)
CXXFLAGS += -DENABLE_R10000 -DENABLE_MIPS4
else ifneq ($(shell grep -c '^`define ENABLE_MIPS4' machine.vh),0)
CXXFLAGS += -DENABLE_MIPS4
endif
ifneq ($(shell grep -c '^`define FP_FLUSH_TO_ZERO' machine.vh),0)
CXXFLAGS += -DFP_FLUSH_TO_ZERO
endif
# NO_FPU (no FPU): the checker ISS hard-wires PSR.EF to 0 as the RTL does
ifneq ($(shell grep -c '^`define NO_FPU' machine.vh)$(findstring +define+NO_FPU,$(VFLAGS_EXTRA)),0)
CXXFLAGS += -DNO_FPU
endif
# those flags come from a grep, not an #include, and they change state_t's layout: every
# C++ object that uses state_t must rebuild when machine.vh does
$(filter-out verilated.o verilated_vcd_c.o,$(OBJ)): machine.vh

# STORE_CHECK=1: the co-sim store check (l1d.sv wr_log vs the ISS's store stream, top.cc)
ifeq ($(STORE_CHECK),1)
CXXFLAGS += -DSTORE_CHECK
VFLAGS_EXTRA += +define+ENABLE_STORE_CHECK
endif

DEP = $(OBJ:.o=.d) iss_main.d top_kansas.d   # iss_main.o: ppc_iss only; top_kansas.o: kansas_core only

EXE = ooo_core

.PHONY : all clean

all: $(EXE)

$(SF_LIB):
	$(MAKE) -C $(SF_BUILD)

$(EXE) : $(OBJ) obj_dir/Vcore_l1d_l1i__ALL.a $(SF_LIB)
	$(CXX) $(CXXFLAGS) $(OBJ) obj_dir/Vcore_l1d_l1i__ALL.a $(SF_LIB) $(LIBS) -o $(EXE)

top.o: top.cc obj_dir/Vcore_l1d_l1i__ALL.a
	$(CXX) -MMD $(CXXFLAGS) -Iobj_dir -c $< 

verilated.o: $(VERILATOR_SRC)
	$(CXX) -MMD $(CXXFLAGS) -c $< 

verilated_vcd_c.o: $(VERILATOR_VCD)
	$(CXX) -MMD $(CXXFLAGS) -c $< 

%.o: %.cc
	$(CXX) -MMD $(CXXFLAGS) -c $< 

obj_dir/Vcore_l1d_l1i__ALL.a : $(SV_SRC)
	$(VERILATOR) -cc core_l1d_l1i.sv +define+PIPETRACE +define+ENABLE_TLB_MIRROR $(VFLAGS_EXTRA)
	$(MAKE) OPT_FAST="-O3 -flto" -C obj_dir -f Vcore_l1d_l1i.mk

# kansas_core: Kansas, the Mac SoC (kansas_soc.sv: core_l1d_l1i, the physical
# decode, arm_window.sv) under top.cc -DKANSAS_SOC.  Verilated with --prefix
# Vcore_l1d_l1i into obj_kansas, so top.cc drives it as it drives the bare core.
KANSAS_OBJ = $(patsubst top.o,top_kansas.o,$(OBJ))

kansas_core : $(KANSAS_OBJ) obj_kansas/Vcore_l1d_l1i__ALL.a $(SF_LIB)
	$(CXX) $(CXXFLAGS) $(KANSAS_OBJ) obj_kansas/Vcore_l1d_l1i__ALL.a $(SF_LIB) $(LIBS) -o kansas_core

top_kansas.o: top.cc win_service.h obj_kansas/Vcore_l1d_l1i__ALL.a
	$(CXX) -MMD $(CXXFLAGS) -DKANSAS_SOC -Iobj_kansas -c $< -o $@

kansas_soc.sv : core_l1d_l1i.sv kansas_soc.tmpl gen_kansas_soc.py
	python3 gen_kansas_soc.py core_l1d_l1i.sv kansas_soc.tmpl > $@

obj_kansas/Vcore_l1d_l1i__ALL.a : $(SV_SRC) kansas_soc.sv arm_window.sv
	$(VERILATOR) -cc kansas_soc.sv --top-module kansas_soc --prefix Vcore_l1d_l1i --Mdir obj_kansas +define+KANSAS_SOC +define+PIPETRACE +define+ENABLE_TLB_MIRROR $(VFLAGS_EXTRA)
	$(MAKE) OPT_FAST="-O3 -flto" -C obj_kansas -f Vcore_l1d_l1i.mk

gen_html : gen_html.cc pipeline_record.hh
	$(CXX) -MMD $(CXXFLAGS) gen_html.cc $(LIBS) -o gen_html

-include $(DEP)



clean:
	rm -rf $(EXE) $(OBJ) $(DEP) obj_dir kansas_core top_kansas.o obj_kansas

# standalone somerset (32-bit PowerPC) ISS: no verilator, no devices
PPC_ISS_OBJ = iss_main.o interpret.o mac_board.o mac_cuda.o mac_dbdma.o mac_scsi.o mac_control.o mac_swim3.o mac_escc.o fp_iss.o disassemble.o loadelf.o helper.o sparse_mem.o
ppc_iss : $(PPC_ISS_OBJ) $(SF_LIB)
	$(CXX) -o $@ $(PPC_ISS_OBJ) $(SF_LIB) $(LIBS)
