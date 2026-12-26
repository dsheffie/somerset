`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

`ifdef VERILATOR
import "DPI-C" function void record_faults(input int n_faults);
import "DPI-C" function void record_branches(input int n_branches);


import "DPI-C" function void record_alloc(input int rob_full,
					  input int alloc_one, 
					  input int alloc_two,
					  input int dq_empty,
					  input int uq_full,
					  input int uq_next_full,
					  input int one_insn_avail,
					  input int two_insn_avail,
					  input int active);

import "DPI-C" function void record_retirement(input longint pc,
					       input longint fetch_cycle,
					       input longint alloc_cycle,
					       input longint complete_cycle,
					       input longint retire_cycle,
					       input int     fault,
					       input int     is_mem,
					       input int     is_fp,
					       input int     missed_l1d);

import "DPI-C" function void record_restart(input int restart_cycles);
`ifdef PIPETRACE
/* pipetrace stage events: clear the rob slot's event list at allocation; name the
 * slot record_retirement is about to retire (see top.cc pt::) */
import "DPI-C" function void pt_alloc(input int rob_ptr);
import "DPI-C" function void pt_retire(input int rob_ptr);
`endif
import "DPI-C" function void record_ds_restart(input int delay_cycles);
import "DPI-C" function void resv_lost(input int in_l1d);
import "DPI-C" function void resv_snp_at_retire();
import "DPI-C" function int check_insn_bytes(input longint pc, input int data);
/* the co-sim checker's copy of the FP retire RAT (top.cc: the FP register compare) */
import "DPI-C" function void fp_rrat_wr(input int arch, input int preg);
import "DPI-C" function void flag_rrat_wr(input int arch, input int preg);
import "DPI-C" function void xer_rrat_wr(input int file, input int preg);


`endif

module core(clk,
`ifdef FORMAL_ROBWR_PORTS
	    fml_robwr_badv,
	    fml_robwr_act,
`endif
	    single_step,
	    pmu_sel,
	    pmu_value,
	    step,
	    bp_enable,
	    fault_clear,
	    bp_pc,
	    bp_wp_addr,
	    bp_wp_val,
	    bp_fault_only,
	    rt_oneshot,
	    reset,
	    head_of_rob_ptr_valid,
	    head_of_rob_ptr,
	    nonspec_rob_ptr_valid,
	    nonspec_rob_ptr,
	    resume,
	    memq_empty,
	    drain_ds_complete,
	    dead_rob_mask,
	    resume_pc,
	    halt_no_flush,
	    oea,
	    ext_irq,
	    oea_msr,
	    oea_sr,
	    oea_bat,
	    oea_sdr1,
	    oea_tlb_flush,
	    ready_for_resume,
	    flush_req_l1d,
	    flush_req_l1i,
	    flush_line_req_l1i,
	    flush_line_idx_l1i,
	    flush_cl_req,
	    flush_cl_addr,
	    flush_cl_inval,
	    flush_pg_req,
	    l1d_flush_complete,
	    l1i_flush_complete,
	    l1i_flush_line_complete,
	    l2_flush_complete,
	    ext_flush_req,
	    ext_flush_done,
	    ext_flush_ppn,
	    ext_flush_whole,
	    ext_flush_drop,
	    insn, 
	    insn_valid,
	    insn_ack,
	    insn_two, 
	    insn_valid_two,
	    insn_ack_two,	    
	    branch_pc,
	    branch_target,
	    branch_is_indirect,
	    branch_pc_valid,
	    branch_fault,
	    took_branch,
	    branch_bpu_idx,
	    restart_pc,
	    restart_src_pc,
	    restart_src_is_indirect,
	    restart_valid,
	    restart_ack,
	    core_mem_req_ack,
	    core_mem_req,
	    core_mem_req_valid,

	    
	    core_mem_rsp,
	    core_mem_rsp_valid_in,
	    core_mem_blk_valid,
	    core_mem_wake_valid,
	    core_mem_st_done_valid,
	    core_mem_st_done_idx,
	    snp_done,
	    snp_line,
	    resv_held,
	    lsu_sb,
	    restart_color,
	    mem_color_busy,
	    mem_quiet,
	    
	    retire_reg_ptr,
	    retire_reg_data,
	    retire_reg_valid,
	    
	    retire_reg_two_ptr,
	    retire_reg_two_data,
	    retire_reg_two_valid,
	    retire_fp_reg_ptr,
	    retire_fp_reg_data,
	    retire_fp_reg_valid,
	    retire_fp_reg_two_ptr,
	    retire_fp_reg_two_data,
	    retire_fp_reg_two_valid,
	    retire_valid,
	    retire_two_valid,
	    retire_pc,
	    retire_two_pc,
`ifdef VERILATOR
	    retire_insn,
	    retire_two_insn,
`endif
	    retire_op,
	    retire_two_op,
	    retired_call,
	    retired_ret,
	    retired_rob_ptr_valid,
	    retired_rob_ptr_two_valid,
	    retired_rob_ptr,
	    retired_rob_ptr_two,
	    
	    got_break,
	    got_ud,
	    got_bad_addr,
	    core_state,
	    inflight,
	    dbg_rob_inflight,
	    epc,
	    dbg_frozen,
	    dbg_wp_data,
	    
	    l1i_flush_done,
	    l1d_flush_done,
	    l2_flush_done,
	    dbg_head_pc,
	    dbg_head_status,
	    dbg_head_fetch_cycle,
	    dbg_head_alloc_cycle,
	    dbg_serialize_cycle,
	    dbg_cycle,
	    dbg_oldest_first_pending,
	    dbg_trace_index,
	    dbg_trace_data,
	    dbg_trace_wptr,
	    mmu_fault_valid,
	    mmu_fault,
	    mmu_fault_va,
	    tlb_busy,
	    psr_s);

   input logic clk;
   input logic reset;
    
   
   output logic head_of_rob_ptr_valid;
   output logic [`LG_ROB_ENTRIES-1:0] head_of_rob_ptr;
   /* the oldest op that can still fault or redirect (the fault queue's head):
    * a memory op there is non-speculative (the l1d's test, not the ROB head) */
   output logic nonspec_rob_ptr_valid;
   output logic [`LG_ROB_ENTRIES-1:0] nonspec_rob_ptr;
   input logic resume;
   /* an arch fault halts without writing back the caches (the testbench's
    * --user syscalls that write no guest memory; tied 0 otherwise) */
   input logic halt_no_flush;
   /* --system: the OEA (exceptions vector instead of halting; the supervisor
    * ops, sc and FP unavailable decode; the decrementer interrupts) */
   input logic oea;
   /* the external interrupt line: level, sampled into r_ext_irq, taken (0x500)
    * while MSR[EE]; the board drops it when the handler acknowledges */
   input logic ext_irq;
   /* the committed translation state, for the walker and the L1s (mmu_ppc.sv),
    * and the TLB flush after an SR, BAT or SDR1 write or a tlbie */
   output logic [31:0] oea_msr;
   output logic [15:0][31:0] oea_sr;
   output logic [15:0][31:0] oea_bat;
   output logic [31:0] oea_sdr1;
   output logic oea_tlb_flush;
   input logic single_step;
   /* HW_TOPDOWN counter select / value (registered; see the counter bank) */
   input logic [3:0] pmu_sel;
   output logic [47:0] pmu_value;
   input logic step;
   input logic bp_enable;   /* debug: freeze core after retiring bp_pc (also arms the fault-trap) */
   input logic fault_clear; /* debug: clear the fault-trap latch + re-arm + un-freeze (resettable) */
   input logic [31:0] bp_pc; /* debug: driver-programmable breakpoint PC (slv_reg9) */
   input logic [31:0] bp_wp_addr; /* debug: driver-programmable store-address watchpoint VA (slv_reg10) */
   input logic [31:0] bp_wp_val;  /* debug: expected corrupt store value to freeze on (slv_reg11) */
   /* debug (ctrl bit22): rising edge rewinds + arms the retire ring for ONE
    * full pass, after which it self-freezes -- a coherent dump with the core
    * still RUNNING, so profiling never interrupts the soak. */
   input logic rt_oneshot;
   input logic bp_fault_only;     /* debug (ctrl bit19): freeze ONLY on a FAULT at bp_pc, suppressing
                                   * every retire-match + routine-fatal-fault net.  For a HOT bp_pc
                                   * (e.g. 0e788bc0, a load that usually succeeds) whose crash is a
                                   * rare FAULT: retire-matches would freeze on every normal pass. */
   input logic memq_empty;
   output logic drain_ds_complete;
   output logic [(1<<`LG_ROB_ENTRIES)-1:0] dead_rob_mask;
   
   input logic [(`M_WIDTH-1):0] resume_pc;
   output logic 		ready_for_resume;
   output logic 		flush_req_l1d;
   output logic 		flush_req_l1i;
   /* I-side CACHE op: invalidate one L1I set (both ways) instead of the whole L1I */
   output logic 		flush_line_req_l1i;
   output logic [`LG_L1I_NUM_SETS-1:0] flush_line_idx_l1i;
   
   output logic flush_cl_req;
   output logic [(`M_WIDTH-1):0] flush_cl_addr;
   output logic flush_cl_inval; /* per-line flush is an invalidate-no-writeback (DMA-in) */
   /* injected page op: L1D walks the page at flush_cl_addr (flush_cl_inval = drop) */
   output logic flush_pg_req;

   input logic			 l1d_flush_complete;
   input logic			 l1i_flush_complete;
   input logic			 l1i_flush_line_complete;
   input logic			 l2_flush_complete;
   /* ARM-requested whole-cache flush (via core_l1d_l1i).  Handled like an IRQ:
    * while pending, decode replaces a non-delay-slot instruction with a
    * serializing XFLUSH/XPG_* uop; it flushes L1D then L2 with the
    * core drained, restarts at its own pc, and pulses ext_flush_done. */
   input logic			 ext_flush_req;
   output logic			 ext_flush_done;
   /* sampled when the request is accepted and held until ext_flush_done: the page to
    * flush, or the whole cache. */
   input logic [`PA_WIDTH-1:`LG_PG_SZ] ext_flush_ppn;
   input logic			 ext_flush_whole;
   input logic			 ext_flush_drop;     /* page mode: 1 = drop, 0 = write back + invalidate */
   
	
   input 	insn_fetch_t insn;
   input logic 	insn_valid;
   output logic insn_ack;

   input 	insn_fetch_t insn_two;
   input logic 	insn_valid_two;
   output logic insn_ack_two;
   
   
   output logic [(`M_WIDTH-1):0] restart_pc;
   output logic [(`M_WIDTH-1):0] restart_src_pc;
   output logic 		 restart_src_is_indirect;
   output logic 		 restart_valid;
   input logic 			 restart_ack;
   
   output logic [(`M_WIDTH-1):0] branch_pc;
   /* retiring indirect jump (not a return) and its resolved target: trains the BTB */
   output logic [(`M_WIDTH-1):0] branch_target;
   output logic 		 branch_is_indirect;
   output logic 		 branch_pc_valid;
   output logic 		 branch_fault;
   output logic 		 took_branch;
   output logic [`LG_BPU_TBL_SZ-1:0] branch_bpu_idx;
   
   /* mem port */
   input logic 	 core_mem_req_ack;
   
   output logic  core_mem_req_valid;
   output 	 mem_req_t core_mem_req;

  
   input 	 mem_rsp_t core_mem_rsp;
   input logic 	 core_mem_rsp_valid_in;
   /* somerset: a split load's first half (partial) is the LSU's business only:
    * it neither writes the ROB nor completes it */
   wire core_mem_rsp_valid = core_mem_rsp_valid_in & !core_mem_rsp.partial;
   input logic 	 core_mem_blk_valid;   /* LSU block code (core_mem_rsp.blk/lsu_idx) */
   input logic 	 core_mem_wake_valid;  /* LSU wakeup (core_mem_rsp.lsu_idx) */
   input logic 	 core_mem_st_done_valid;   /* LSU plain store written */
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] core_mem_st_done_idx;
   input logic	 snp_done;                 /* a DMA snoop has completed (l2.sv snoop_done) */
   input logic [7:0] snp_line;             /* its line's PA[11:4] */
   output logic	 resv_held;                /* the lwarx reservation (r_resv), for the l1d's stwcx. */
   output 	 lsu_sb_t lsu_sb;          /* LSU -> l1d store-buffer view */
   output logic	 restart_color;            /* current restart color (to the l1d) */
   input logic [1:0] mem_color_busy;       /* l1d: a memory op of color c is still in flight */
   input logic       mem_quiet;            /* l1d: nothing accepted is still in flight */

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_ptr;   /* flat arch index */
   output logic [`M_WIDTH-1:0]		  retire_reg_data;
   output logic 			  retire_reg_valid;

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_two_ptr;
   output logic [`M_WIDTH-1:0]		  retire_reg_two_data;
   output logic 			  retire_reg_two_valid;
   /* FP architectural writes, for the co-sim.  retire_reg_valid tests
    * only valid_dst, so an FP register write was invisible to the checker --
    * every FP value bug stayed silent until it leaked through an mfc1/swc1.
    * rob_entry_t.data already carries the FP result (complete_bundle_2 writes
    * it). */
   output logic [4:0] 		  retire_fp_reg_ptr;
   output logic [`FP_WIDTH-1:0] 	  retire_fp_reg_data;
   output logic 		  retire_fp_reg_valid;
   output logic [4:0] 		  retire_fp_reg_two_ptr;
   output logic [`FP_WIDTH-1:0] 	  retire_fp_reg_two_data;
   output logic 		  retire_fp_reg_two_valid;
   
   output logic 			  retire_valid;
   output logic 			  retire_two_valid;
   
   
   output logic [(`M_WIDTH-1):0] 	  retire_pc;
   output logic [(`M_WIDTH-1):0] 	  retire_two_pc;
`ifdef VERILATOR
   /* the instruction word each retiring op was fetched as: the L1I is not coherent with
    * stores, so it can differ from memory (IRIX utlbmiss_reset patches the refill vector
    * with no I-cache flush); the co-sim checker runs this word, not memory's */
   output logic [31:0] 			  retire_insn;
   output logic [31:0] 			  retire_two_insn;
   logic [31:0] 			  r_rob_raw_insn[(1<<`LG_ROB_ENTRIES)-1:0];
`endif

   output logic [8:0]			  retire_op;
   output logic [8:0]			  retire_two_op;
      
   output logic 			  retired_call;
   output logic 			  retired_ret;

   output logic 			  retired_rob_ptr_valid;

   output logic retired_rob_ptr_two_valid;
   output logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr;
   output logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr_two;
   
   
   output logic 			  got_break;
   output logic 			  got_ud;
   output logic 			  got_bad_addr;
   output logic [`LG_ROB_ENTRIES:0] 	  inflight;
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);
   logic	n_step_last, r_step_last, t_step_edge;
   logic [63:0] r_cycle;
   logic [31:0] r_serialize_cycle;
   wire w_lsu_st_pending;
   wire w_rob_empty;
   wire w_rob_head_complete;
   wire w_rob_next_head_complete;
   output logic [N_ROB_ENTRIES-1:0] dbg_rob_inflight;
   output logic [4:0]			  core_state;
   
   output logic [`M_WIDTH-1:0]		  epc;
   
   
   output logic [2:0]			  dbg_frozen; /* {r_bp_hit, r_wp_hit, r_fault_hit} -- real freeze vs stall */
   output logic [31:0]			  dbg_wp_data; /* the DATA of the last store to bp_wp_addr (exact store value) */
   
   
   output logic				  l1i_flush_done;
   output logic				  l1d_flush_done;
   output logic				  l2_flush_done;

   output logic [31:0]			  dbg_head_pc;
   output logic [31:0]			  dbg_head_status;
   output logic [31:0]			  dbg_head_fetch_cycle;
   output logic [31:0]			  dbg_head_alloc_cycle;
   output logic [31:0]			  dbg_serialize_cycle;
   output logic [31:0]			  dbg_cycle;
   output logic				  dbg_oldest_first_pending;
   input logic [19:0] dbg_trace_index;
   output logic [31:0] 			  dbg_trace_data;
   output logic [15:0] 			  dbg_trace_wptr;
   /* a trap on an SRMMU fault: the walker records it in its fault status and
    * address registers */
   output logic 			  mmu_fault_valid;
   output mmu_fault_t 			  mmu_fault;
   output logic [31:0] 			  mmu_fault_va;
   /* a dtlb walk is pending: BLK_TLB loads/stores wait it out in the LSU */
   input logic 				  tlb_busy;
   /* the L1I's supervisor bit for the itlb's permission check (ASI 0x8/0x9):
    * 0 = user, as decode_ppc's data accesses (ASI 0xa).  Becomes !MSR[PR]. */
   output logic 			  psr_s;

   /* the trapping instruction's pc (error-mode halt reports it as epc) */
   logic [`M_WIDTH-1:0]			  r_epc, n_epc;

   localparam N_PRF_ENTRIES = (1<<`LG_PRF_ENTRIES);
   localparam N_FP_PRF_ENTRIES = (1<<`LG_FP_PRF_ENTRIES);   /* machine.vh: a bank holds 16 arch pairs + the ROB */
   localparam N_INT_ARCH = `N_INT_ARCH_REGS;

   /* the flat arch register index (0..N_INT_ARCH-1) rides in PRF-width uop fields;
    * narrow it to index the integer RATs */
   localparam LG_N_INT_ARCH = $clog2(`N_INT_ARCH_REGS);
   function automatic logic [LG_N_INT_ARCH-1:0] arch_idx(input logic [`LG_PRF_ENTRIES-1:0] a);
      begin
	 arch_idx = a[LG_N_INT_ARCH-1:0];
      end
   endfunction // arch_idx

   /* N_ROB_ENTRIES = pointer index space (masks/ports indexed by rob_ptr stay 2^LG);
    * ROB_ENTRIES = real capacity (storage arrays, pointer wrap) */
   localparam ROB_ENTRIES = `ROB_ENTRIES;
   localparam ROB_POW2 = (ROB_ENTRIES == N_ROB_ENTRIES);
   localparam N_UQ_ENTRIES = (1<<`LG_UQ_ENTRIES);

   localparam N_DQ_ENTRIES = (1<<`LG_DQ_ENTRIES);
   localparam HI_EBITS = `M_WIDTH-32;

   logic 				  t_push_dq_one, t_push_dq_two;
   
   uop_t r_dq[N_DQ_ENTRIES-1:0];

   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_head_ptr, n_dq_head_ptr;
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_next_head_ptr, n_dq_next_head_ptr;
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_next_tail_ptr, n_dq_next_tail_ptr;
   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_cnt, n_dq_cnt;
   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_tail_ptr, n_dq_tail_ptr;
   logic 				  t_dq_empty, t_dq_full, t_dq_next_empty, t_dq_next_full;
   
   logic 				  r_got_restart_ack, n_got_restart_ack;
   
   /* ROB banked even/odd by rob_ptr[0] (rv64core scheme): alloc writes 2 consecutive
    * entries (tail, tail+1) which always differ in bit0 -> one to each bank, so each
    * bank sees a single alloc write (instead of 2 write ports on one wide array).
    * Retire reads head + head+1 -> one from each bank.  Bank index = rob_ptr[hi:1]. */
   /* completion-written fields (multi-ported flops) */
   crob_entry_t r_rob_even[(ROB_ENTRIES/2)-1:0];
   crob_entry_t r_rob_odd[(ROB_ENTRIES/2)-1:0];
   /* alloc-only fields: one write port per bank, no reset (LUTRAM-able) */
   mrob_entry_t r_mrob_even[(ROB_ENTRIES/2)-1:0];
   mrob_entry_t r_mrob_odd[(ROB_ENTRIES/2)-1:0];
   logic 	t_mrob_even_we, t_mrob_odd_we;
   logic [`LG_ROB_ENTRIES-2:0] t_mrob_even_addr, t_mrob_odd_addr;
   mrob_entry_t t_mrob_even_data, t_mrob_odd_data;

   /* ROB pointers are {wrap, index}: empty = equal, full = index equal + wrap differs.
    * Only advancing a pointer depends on the capacity. */
   function automatic logic [`LG_ROB_ENTRIES:0] rob_ptr_inc_pow2(input logic [`LG_ROB_ENTRIES:0] p, input logic [1:0] k);
      return p + {{(`LG_ROB_ENTRIES-1){1'b0}}, k};
   endfunction // rob_ptr_inc_pow2

   /* index wraps at ROB_ENTRIES and flips the wrap bit; k <= 2 and ROB_ENTRIES
    * even, so one conditional subtract suffices */
   function automatic logic [`LG_ROB_ENTRIES:0] rob_ptr_inc_npow2(input logic [`LG_ROB_ENTRIES:0] p, input logic [1:0] k);
      logic [`LG_ROB_ENTRIES:0] t_idx;
      logic 			t_wrap;
      t_idx = {1'b0, p[`LG_ROB_ENTRIES-1:0]} + {{(`LG_ROB_ENTRIES-1){1'b0}}, k};
      t_wrap = (t_idx >= ROB_ENTRIES);
      if(t_wrap)
	begin
	   t_idx = t_idx - ROB_ENTRIES;
	end
      return {p[`LG_ROB_ENTRIES] ^ t_wrap, t_idx[`LG_ROB_ENTRIES-1:0]};
   endfunction // rob_ptr_inc_npow2

`ifdef VERILATOR
   initial
     begin
	if((ROB_ENTRIES % 2) != 0 || ROB_ENTRIES > N_ROB_ENTRIES || ROB_ENTRIES <= (N_ROB_ENTRIES/2))
	  begin
	     $fatal(1, "ROB_ENTRIES %d must be even and in (2^(LG-1), 2^LG]", ROB_ENTRIES);
	  end
     end
`endif

   function automatic logic [`LG_ROB_ENTRIES:0] rob_ptr_inc(input logic [`LG_ROB_ENTRIES:0] p, input logic [1:0] k);
      return ROB_POW2 ? rob_ptr_inc_pow2(p, k) : rob_ptr_inc_npow2(p, k);
   endfunction // rob_ptr_inc

   function automatic mrob_entry_t rob_to_mrob(input rob_entry_t e);
      mrob_entry_t r;
      r.is_ret = e.is_ret;
      r.is_call = e.is_call;
      r.is_store = e.is_store;
      r.resv = e.resv;
      r.valid_dst = e.valid_dst;
      r.valid_fp_dst = e.valid_fp_dst;
      r.valid_flags_dst = e.valid_flags_dst;
      r.icc_pdst = e.icc_pdst;
      r.old_icc_pdst = e.old_icc_pdst;
      r.fdst = e.fdst;
      r.xdst_valid = e.xdst_valid;
      r.xpdst = e.xpdst;
      r.old_xpdst = e.old_xpdst;
      r.crack0 = e.crack0;
      r.ldst = e.ldst;
      r.srcA_ptr = e.srcA_ptr;
      r.srcA_arch = e.srcA_arch;
      r.pdst = e.pdst;
      r.old_pdst = e.old_pdst;
      r.pc = e.pc;
      r.is_br = e.is_br;
      r.is_indirect = e.is_indirect;
      r.is_cache = e.is_cache;
      r.cache_act = e.cache_act;
      r.opcode = e.opcode;
      r.align_dsisr = e.align_dsisr;
      r.bpu_idx = e.bpu_idx;
      r.br_pred = e.br_pred;
      r.oldest_first = e.oldest_first;
      r.post_restart = e.post_restart;
`ifdef ENABLE_CYCLE_ACCOUNTING
      r.fetch_cycle = e.fetch_cycle;
      r.alloc_cycle = e.alloc_cycle;
`endif
      return r;
   endfunction // rob_to_mrob

   function automatic crob_entry_t rob_to_crob(input rob_entry_t e);
      crob_entry_t r;
      r.faulted = e.faulted;
      r.is_ii = e.is_ii;
      r.is_fpe = e.is_fpe;
      r.fp_set_flags = e.fp_set_flags;
      r.overflow = e.overflow;
      r.trap = e.trap;
      r.is_bad_addr = e.is_bad_addr;
      r.mmu = e.mmu;
      r.is_bus_err = e.is_bus_err;
      r.target_pc = e.target_pc;
      r.take_br = e.take_br;
      r.data = e.data[`ROB_DATA_WIDTH-1:0];
      r.exec_cycle = e.exec_cycle;
      r.fwd_sel = e.fwd_sel;
      r.fwd_selB = e.fwd_selB;
      r.srcB_val = e.srcB_val;
      r.hi_nzA = e.hi_nzA;
      r.hi_nzB = e.hi_nzB;
      r.wr_echo = e.wr_echo;
`ifdef ENABLE_CYCLE_ACCOUNTING
      r.complete_cycle = e.complete_cycle;
`endif
      return r;
   endfunction // rob_to_crob

   function automatic rob_entry_t rob_merge(input mrob_entry_t m, input crob_entry_t c);
      rob_entry_t r;
      r.faulted = c.faulted;
      r.is_ii = c.is_ii;
      r.is_fpe = c.is_fpe;
      r.fp_set_flags = c.fp_set_flags;
      r.overflow = c.overflow;
      r.trap = c.trap;
      r.is_bad_addr = c.is_bad_addr;
      r.mmu = c.mmu;
      r.is_bus_err = c.is_bus_err;
      r.is_ret = m.is_ret;
      r.is_call = m.is_call;
      r.is_store = m.is_store;
      r.resv = m.resv;
      r.valid_dst = m.valid_dst;
      r.valid_fp_dst = m.valid_fp_dst;
      r.valid_flags_dst = m.valid_flags_dst;
      r.icc_pdst = m.icc_pdst;
      r.old_icc_pdst = m.old_icc_pdst;
      r.fdst = m.fdst;
      r.xdst_valid = m.xdst_valid;
      r.xpdst = m.xpdst;
      r.old_xpdst = m.old_xpdst;
      r.crack0 = m.crack0;
      r.ldst = m.ldst;
      r.srcA_ptr = m.srcA_ptr;
      r.srcA_arch = m.srcA_arch;
      r.pdst = m.pdst;
      r.old_pdst = m.old_pdst;
      r.pc = m.pc;
      r.target_pc = c.target_pc;
      r.is_br = m.is_br;
      r.is_indirect = m.is_indirect;
      r.take_br = c.take_br;
      r.is_cache = m.is_cache;
      r.cache_act = m.cache_act;
      r.data = `MEM_WIDTH'(c.data);
      r.opcode = m.opcode;
      r.align_dsisr = m.align_dsisr;
      r.bpu_idx = m.bpu_idx;
      r.br_pred = m.br_pred;
      r.oldest_first = m.oldest_first;
      r.exec_cycle = c.exec_cycle;
      r.fwd_sel = c.fwd_sel;
      r.fwd_selB = c.fwd_selB;
      r.srcB_val = c.srcB_val;
      r.hi_nzA = c.hi_nzA;
      r.hi_nzB = c.hi_nzB;
      r.wr_echo = c.wr_echo;
      r.post_restart = m.post_restart;
`ifdef ENABLE_CYCLE_ACCOUNTING
      r.fetch_cycle = m.fetch_cycle;
      r.alloc_cycle = m.alloc_cycle;
      r.complete_cycle = c.complete_cycle;
`endif
      return r;
   endfunction // rob_merge
   logic [`M_WIDTH-1:0 ] r_addrs[ROB_ENTRIES-1:0];
   /* FP side table (1W at FP completion / 2R at retire), mirroring r_addrs:
    * each completed FP op's FPSCR effect (rob.vh FPF_*), indexed by ROB ptr,
    * applied at retire (gated by the fp_set_flags bit) */
   logic [`FPF_W-1:0] 	 r_fp_flags[ROB_ENTRIES-1:0];

   
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_complete;
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_sd_complete;
   /* a store with update (uop.ea_upd) also waits for its int half to write rA
    * (exec.sv ea_complete_*) */
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_ea_complete;
   logic 				  t_ea_complete_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  t_ea_complete_ptr;
   /* lwarx / stwcx. (uop.ppc[PPC_RESV]): the reservation, set when a lwarx
    * retires and cleared when a stwcx. retires.  stwcx. is serializing, so it
    * allocates after every lwarx; without r_resv its store half is dropped there,
    * else the l1d looks at r_resv again in the pass that writes the store
    * (MEM_STCX): the line must be in the l1d, so no snoop of it is under way.
    * The address is not compared (the ISS does not either), but a DMA snoop of
    * the line clears it: r_resv_line is the lwarx's line inside the page, a
    * partial match as r_ld_line's (a false hit only costs a retry).  r_hd_snp:
    * the line was snooped since the load at the ROB head got its data (the head
    * is never replayed, see r_snp_replay).  Between a DMA write's two snoops the
    * L2 fills nothing of its line (l2.sv w_win_blk).  formal/murphi/ppc_resv.m. */
   logic 				  r_resv, n_resv;
   logic [7:0] 				  r_resv_line, n_resv_line;
   logic 				  r_hd_snp;
   logic 				  t_resv_snp;   /* a snoop took it this cycle */
   /* TSO load->load against DMA.  A load younger than an uncached one (a driver's
    * status poll, which issues only at the head) runs first; if a DMA snoop then
    * completes on its line, the older load can see the device's "done" while the
    * younger one holds the pre-DMA data.  So each load records its line bits
    * inside the page (PA[11:4] = VA[11:4], known before translation) when sent
    * (r_ld_v, r_ld_line) and that it has its data (r_ld_done); a snoop whose line
    * bits match marks it (r_snp_replay, a partial match: a false hit only costs a
    * replay), and at the head a marked load restarts at its own pc instead of
    * retiring.  The head is never marked: every older load has retired, before
    * the snoop.  Only a load whose data came from a cacheable line
    * (core_mem_rsp.cached_ld) counts as having it: an uncached or ASI register
    * read must not run twice (a side effect: sun4m's timer limit read clears its
    * interrupt), and "only at the head" does not keep them out -- the l1d
    * performs one in a committable delay slot one entry behind the head
    * (w_req2_nonspec; NetBSD stalled at its clock setup under a storm).  All cleared at
    * retire and by t_clr_rob (every flush), so a mark lands only on a live load.
    * Retire reads the mark one cycle ahead (r_rp_head, r_rp_next).  A load that
    * crosses a line reads two (MEM_LWL at EA, then MEM_LWR on the next line):
    * r_ld_line keeps the first half's and r_ld_span says the next line was read
    * too, so a snoop on either line marks it (one line per half, as the store
    * buffer's r_sb_pa_ok / r_sb_pa_ok_hi). */
   logic [N_ROB_ENTRIES-1:0] 		  r_ld_v, r_ld_done, r_snp_replay, r_ld_span;
   logic [N_ROB_ENTRIES-1:0] 		  t_snp_hit, t_snp_mark, t_snp_rp;
   logic [7:0] 				  r_ld_line[N_ROB_ENTRIES-1:0];
   logic 				  r_rp_head, r_rp_next;
   logic 				  t_rp_adv1, t_rp_adv2;
   logic [`LG_ROB_ENTRIES-1:0] 		  t_rp_h1, t_rp_h2, t_rp_h3;
   /* ROB entry holds a memory op: a flush restarts without waiting for dead memory
    * ops (restart color) -- only non-memory ops still drain */
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_is_mem;
   wire [1:0] 				  w_exec_color_pending;
   /* the color the next restart flips TO must have nothing left in flight (1-bit
    * color: a straggler from two restarts ago would otherwise alias as live) */
/* debug knob RESTART_MIN_CYC=N: never leave DRAIN in fewer than N
 * cycles (tests for completions that trail a flush by a few pipeline stages) */
`ifdef RESTART_MIN_CYC
   logic [7:0] r_drain_age;
   always_ff@(posedge clk)
     begin
	r_drain_age <= (reset || (r_state != DRAIN)) ? 8'd0 :
		       ((r_drain_age == 8'hff) ? r_drain_age : (r_drain_age + 8'd1));
     end
   wire w_drain_min_ok = (r_drain_age >= `RESTART_MIN_CYC);
`else
   wire w_drain_min_ok = 1'b1;
`endif
`ifdef RESTART_MEM_QUIET
   /* debug knob: restart only once the memory system is empty (every accepted op
    * answered, nothing left to send), like main -- the color counters are not used */
   wire 				  w_next_color_busy = !mem_quiet | (w_exec_color_pending != 2'd0);
`else
   wire 				  w_next_color_busy = mem_color_busy[!restart_color] | w_exec_color_pending[!restart_color];
`endif
`ifdef VERILATOR
   /* debug only: a restart that waits a long time names what it is waiting on */
   logic [31:0] r_dbg_drain_cyc;
   always_ff@(posedge clk)
     begin
	r_dbg_drain_cyc <= (reset || (r_state != DRAIN)) ? 32'd0 : (r_dbg_drain_cyc + 32'd1);
	if(r_dbg_drain_cyc == 32'd100000)
	  begin
	     $display("[DRAINWAIT] cyc=%0d state=%0d nonmem_inflight=%x ds_done=%b color=%b mem_color_busy=%b exec_color_pending=%b div_ready=%b",
		      r_cycle, r_state, (r_rob_inflight & ~r_rob_is_mem), r_ds_done, restart_color,
		      mem_color_busy, w_exec_color_pending, t_divide_ready);
	  end
     end
`endif

   logic 				  t_core_store_data_ptr_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  t_core_store_data_ptr;
 		  
   logic 				  t_rob_head_complete, t_rob_next_head_complete;
   
   
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_inflight, r_rob_dead_insns;
   logic [N_ROB_ENTRIES-1:0] 		  t_clr_mask;
   
   rob_entry_t t_rob_head, t_rob_next_head, t_rob_tail, t_rob_next_tail;
   /* a load with update whose rB is its rD (decode_ppc.sv): uop0 rA += rB
    * (crack0), uop1 the load from 0(rA).  The pair is one instruction: the add
    * retires only with the load complete, and a load that faults or must
    * replay is taken at the add -- unretired, so rA is not updated.  Every
    * other load with update (uop0 the load, uop1 rA += d/rB) pairs the same way */
   logic 		       t_upd_pair;
   wire 		       w_rp_head;

   logic r_bank_sel;
   
   
      
   
   logic [`LG_PRF_ENTRIES-1:0]  n_prf_entry, n_prf_entry2;

   //rob
   logic [`LG_ROB_ENTRIES:0] r_rob_head_ptr, n_rob_head_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_next_head_ptr, n_rob_next_head_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_tail_ptr, n_rob_tail_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_next_tail_ptr, n_rob_next_tail_ptr;
   logic 		     t_rob_empty, t_rob_full, t_rob_next_full, t_rob_next_empty;
   
      
         
   /* indexed by the flat arch index (machine.vh N_INT_ARCH_REGS) */
   logic [`LG_PRF_ENTRIES-1:0] r_alloc_rat[`N_INT_ARCH_REGS-1:0];
   logic [`LG_PRF_ENTRIES-1:0] n_alloc_rat[`N_INT_ARCH_REGS-1:0];
   /* two write ports on each integer RAT.  Alloc: port 1 is slot 2's rd.
    * Retire: port 0 is the head's rd, port 1 the second retiree's rd. */
   logic 		       t_rat_wr1;
   logic 		       t_rrat_wr0, t_rrat_wr1;
   logic [LG_N_INT_ARCH-1:0]   t_rrat_idx0, t_rrat_idx1;
   logic [`LG_PRF_ENTRIES-1:0] t_rrat_val0, t_rrat_val1;
   logic [`LG_PRF_ENTRIES-1:0] r_retire_rat[`N_INT_ARCH_REGS-1:0];
   logic [`LG_PRF_ENTRIES-1:0] n_retire_rat[`N_INT_ARCH_REGS-1:0];
   /* the flags RAT: the physical register of the youngest icc writer (icc is
    * stored in the integer PRF beside the value, uop.vh) */
   /* the icc rename (machine.vh LG_ICC_PRF_ENTRIES): alloc / retire RAT, free
    * lists; two writers can rename in one cycle (the lowest free version for
    * the first, the highest for the second) */
   localparam N_ICC_PRF_ENTRIES = (1<<`LG_ICC_PRF_ENTRIES);
   /* somerset: one entry per flag register (CR0..CR7) */
   localparam N_FLAG_REGS = 8;
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_icc_retire_rat[N_FLAG_REGS-1:0], n_icc_retire_rat[N_FLAG_REGS-1:0];
   /* the flag retire RAT for exec's serializing ops (in-place committed
    * flags) */
   wire [N_FLAG_REGS*`LG_ICC_PRF_ENTRIES-1:0] w_flag_rrat;
   generate
      for(genvar k = 0; k < N_FLAG_REGS; k = k + 1)
	begin : flag_rrat_pack
	   assign w_flag_rrat[k*`LG_ICC_PRF_ENTRIES +: `LG_ICC_PRF_ENTRIES] = r_icc_retire_rat[k];
	end
   endgenerate
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_icc_alloc_rat[N_FLAG_REGS-1:0], n_icc_alloc_rat[N_FLAG_REGS-1:0];
   logic [N_ICC_PRF_ENTRIES-1:0]   r_icc_prf_free, n_icc_prf_free;
   logic [N_ICC_PRF_ENTRIES-1:0]   r_retire_icc_prf_free, n_retire_icc_prf_free;
   wire [`LG_ICC_PRF_ENTRIES:0]    w_icc_ffs_lo, w_icc_ffs_hi_rev;
   wire [`LG_ICC_PRF_ENTRIES-1:0]  w_icc_entry = w_icc_ffs_lo[`LG_ICC_PRF_ENTRIES-1:0];
   wire [`LG_ICC_PRF_ENTRIES-1:0]  w_icc_entry2 = (N_ICC_PRF_ENTRIES - 1) - w_icc_ffs_hi_rev[`LG_ICC_PRF_ENTRIES-1:0];
   /* at most one free version: both writers would get it */
   wire 			   w_icc_two_free = (w_icc_entry != w_icc_entry2);
   wire [N_ICC_PRF_ENTRIES-1:0]    w_icc_free_rev;
   generate
      for(genvar k = 0; k < N_ICC_PRF_ENTRIES; k = k + 1)
	begin : icc_free_rev
	   assign w_icc_free_rev[k] = r_icc_prf_free[N_ICC_PRF_ENTRIES - 1 - k];
	end
   endgenerate
   find_lowest_set_bit#(`LG_ICC_PRF_ENTRIES) ffs_icc_lo(.in(r_icc_prf_free), .y(w_icc_ffs_lo));
   find_lowest_set_bit#(`LG_ICC_PRF_ENTRIES) ffs_icc_hi(.in(w_icc_free_rev), .y(w_icc_ffs_hi_rev));

   /* somerset: XER's two renamed files, [XCA] CA and [XSO] {SO, OV} (uop.vh):
    * one RAT entry each, their own free lists, and like the icc rename two
    * writers per cycle (the lowest free entry for slot 0, the highest for slot
    * 1).  Entry 0 of each holds the reset value. */
   localparam LGX = `LG_XER_PRF_ENTRIES;
   localparam N_XER_PRF_ENTRIES = (1 << LGX);
   logic [LGX-1:0] 		   r_x_alloc_rat[1:0], n_x_alloc_rat[1:0];
   logic [LGX-1:0] 		   r_x_retire_rat[1:0], n_x_retire_rat[1:0];
   logic [N_XER_PRF_ENTRIES-1:0]   r_x_prf_free[1:0], n_x_prf_free[1:0];
   logic [N_XER_PRF_ENTRIES-1:0]   r_retire_x_prf_free[1:0], n_retire_x_prf_free[1:0];
   wire [LGX-1:0] 		   w_x_entry[1:0];    /* slot 0's */
   wire [LGX-1:0] 		   w_x_entry2[1:0];   /* slot 1's */
   wire [1:0] 			   w_x_two_free;
   wire [1:0] 			   w_x_none_free;
   generate
      for(genvar x = 0; x < 2; x = x + 1)
	begin : xer_free
	   wire [LGX:0] w_lo, w_hi_rev;
	   wire [N_XER_PRF_ENTRIES-1:0] w_rev;
	   for(genvar k = 0; k < N_XER_PRF_ENTRIES; k = k + 1)
	     begin : rev
		assign w_rev[k] = r_x_prf_free[x][N_XER_PRF_ENTRIES - 1 - k];
	     end
	   find_lowest_set_bit#(LGX) ffs_lo(.in(r_x_prf_free[x]), .y(w_lo));
	   find_lowest_set_bit#(LGX) ffs_hi(.in(w_rev), .y(w_hi_rev));
	   assign w_x_entry[x] = w_lo[LGX-1:0];
	   assign w_x_entry2[x] = (N_XER_PRF_ENTRIES - 1) - w_hi_rev[LGX-1:0];
	   assign w_x_two_free[x] = (w_x_entry[x] != w_x_entry2[x]);
	   assign w_x_none_free[x] = (r_x_prf_free[x] == 'd0);
	end
   endgenerate
   /* the committed {SO, OV} entry, for exec's serializing mullwo/divwo/divwuo */
   wire [LGX-1:0] 		   w_xso_rrat = r_x_retire_rat[`XSO];
   /* committed reference counts: how many committed mappings (GPR RAT entries
    * plus the flags RAT) hold each integer physical register.  Changed only at
    * retire; a register is freed when its count reaches 0.  p0 (%g0, also the
    * reset flags register) is pinned and never counted. */
   

   /* ---- FP rename domain: mirrors the integer domain (32 arch FP regs). ----
    * FR=1 / N32 model (32 full 64-bit regs, no even/odd arch pairing yet).
    * One FP dst alloc per cycle (dual-FP-dst is serialized via t_enough_next_fprfs). */
   logic [N_FP_PRF_ENTRIES-1:0]     n_fp_prf_free, r_fp_prf_free;
   logic [N_FP_PRF_ENTRIES-1:0]     n_retire_fp_prf_free, r_retire_fp_prf_free;
   logic [`LG_PRF_ENTRIES-1:0]      r_fp_alloc_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0]      n_fp_alloc_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0]      r_fp_retire_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0]      n_fp_retire_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0]      n_fp_prf_entry;
   logic [`LG_FP_PRF_ENTRIES:0]     t_fp_ffs0, t_fp_ffs1;   // bank0 (fpu) / bank1 (mem) free ptr
   logic 			   t_fp_b0_full, t_fp_b1_full;
   logic 			   w_fp_dst_is_mem;
   wire [N_FP_PRF_ENTRIES-1:0] 	   w_fp_free_b0, w_fp_free_b1;
   logic 			   t_enough_fprfs, t_enough_next_fprfs;
   logic 			   t_free_fp_reg, t_free_fp_reg_two;
   logic [`LG_PRF_ENTRIES-1:0]      t_free_fp_reg_ptr, t_free_fp_reg_two_ptr;

   /* FCSR (FCR31) Cause/Flags update -> exec (internal), driven at retire/fault */
   logic			   core_fpf0_we, core_fpf1_we;
   logic [`FPF_W-1:0]		   core_fpf0, core_fpf1;

   logic [N_ROB_ENTRIES-1:0] 	    uq_wait, mq_wait, fp_uq_wait, br_uq_wait;
   /* DEBUG: ROB-indexed mem-op PC readback from exec (dbg_trace_index[14]=1 mode). */
   wire [31:0] 			    w_dbg_memop_pc;
   

   
   
   wire 		     t_next_head_br;   /* the second retiring slot is a branch */
   logic 		     t_alloc, t_alloc_two, t_retire, t_retire_two,
			     t_rat_copy, t_clr_rob;

   logic 		     t_possible_to_alloc;
   
   
   logic 		     t_fold_uop, t_fold_uop2;
`ifdef VERILATOR
   /* a folded b retires as taken to pred_target: fetch must have steered it */
   always_ff@(posedge clk)
     begin
	if(!reset & t_alloc & t_fold_uop & (w_uop.op == P_B) & !w_uop.br_pred)
	  begin
	     $display("folded b at %x was not steered by fetch", w_uop.pc);
	     $fatal;
	  end
	if(!reset & t_alloc_two & t_fold_uop2 & (w_uop2.op == P_B) & !w_uop2.br_pred)
	  begin
	     $display("folded b at %x was not steered by fetch", w_uop2.pc);
	     $fatal;
	  end
     end // always_ff
`endif
   
   
   logic 		     t_clr_dq;
   logic 		     t_enough_iprfs;
   logic 		     t_enough_next_iprfs;
   

   
   
   logic 		     t_bump_rob_head;
   
   logic [(`M_WIDTH-1):0]    n_restart_pc, r_restart_pc;
   logic [(`M_WIDTH-1):0]    n_restart_src_pc, r_restart_src_pc;
   logic 		     n_restart_src_is_indirect, r_restart_src_is_indirect;
   /* DEBUG last-restart record (see dbg_trace_data, index[14]&index[4]).  The
    * retire ring only sees restarts that are FOLLOWED by a retire; this holds
    * the last one even when the machine wedges right after it. */
   localparam RST_WHY_NONE = 3'd0;
   localparam RST_WHY_MISPREDICT = 3'd1;
   localparam RST_WHY_EXCEPTION = 3'd2;
   localparam RST_WHY_SERIALIZE = 3'd3;
   localparam RST_WHY_CACHE_FLUSH = 3'd4;
   localparam RST_WHY_RESUME = 3'd5;
   localparam RST_WHY_SNOOP_REPLAY = 3'd6;
   logic [2:0] 		     n_restart_why, r_restart_why;
   logic [`LG_ROB_ENTRIES-1:0] n_restart_head_ptr, r_restart_head_ptr;
   logic [31:0] 	     r_restart_cycle;
   logic [31:0] 	     r_restart_count;
   logic [31:0] 	     r_restart_retired;
   
   logic [(`M_WIDTH-1):0]    n_branch_pc, r_branch_pc;
   
   logic [(`M_WIDTH-1):0] 	n_branch_target, r_branch_target;
   
   logic 				n_branch_is_indirect, r_branch_is_indirect;
   logic 		     n_took_branch, r_took_branch;
   logic 		     n_branch_valid, r_branch_valid;
   logic 		     n_branch_fault,r_branch_fault;
   logic [`LG_BPU_TBL_SZ-1:0] n_branch_bpu_idx, r_branch_bpu_idx;
         
   logic 		     n_restart_valid,r_restart_valid;

   logic 		     n_got_break, r_got_break;
   logic 		     n_pending_break, r_pending_break;
   logic 		     n_pending_ud, r_pending_ud;
   logic 		     n_pending_bad_addr, r_pending_bad_addr;
   logic 		     n_got_ud, r_got_ud;
   logic 		     n_got_bad_addr, r_got_bad_addr;
   

   logic 		     n_l1i_flush_complete, r_l1i_flush_complete;
   logic 		     n_l1d_flush_complete, r_l1d_flush_complete;
   logic 		     n_l2_flush_complete, r_l2_flush_complete;
   logic 		     n_xflush_pend, r_xflush_pend;
   logic 		     n_xflush_done, r_xflush_done;
   logic [`PA_WIDTH-1:`LG_PG_SZ] n_xflush_ppn, r_xflush_ppn;
   logic 		     n_xflush_whole, r_xflush_whole;
   logic 		     n_xflush_drop, r_xflush_drop;
   assign ext_flush_done = r_xflush_done;
   /* the op decode injects into the flush uop, and the page the L1D walks (read at the
    * ROB head; held here until ext_flush_done) */
   wire [`M_WIDTH-1:0] w_xflush_addr = `M_WIDTH'({r_xflush_ppn, {`LG_PG_SZ{1'b0}}});   /* RAM PAs fit 32 bits */
   wire opcode_t w_xflush_op = r_xflush_whole ? XFLUSH : (r_xflush_drop ? XPG_INV : XPG_WBINV);
   logic [31:0] 	     r_arch_a0;

   
   
   
   complete_t t_complete_bundle_1;
   logic 		     t_complete_valid_1;
   /* 2nd completion port: FP pipe (fpu) completes here, in parallel with port 1.
    * Ports 1 and 2 always carry distinct rob_ptrs (an insn completes on exactly
    * one port), so the banked rob writes below never collide. */
   complete_t t_complete_bundle_2;
   logic 		     t_complete_valid_2;
   /* SECOND_EXEC_PORT cheap-ALU completions: complete + data only (constant 0
    * without the knob) */
   complete_t t_complete_bundle_3;
   logic 		     t_complete_valid_3;
   
   logic 		     t_any_complete;
   

   
   
   


   
   logic [`LG_PRF_ENTRIES:0] 	    t_gpr_ffs, t_gpr_ffs2;
   logic 			    t_gpr_ffs_full, t_gpr_ffs2_full;
   wire 		     w_alu_even_full, w_alu_odd_full, w_mem_even_full, w_mem_odd_full;
   logic [1:0] 		     t_gpr_pool, t_gpr_pool2;   /* {half, parity} of the pool slot 1 / 2 pops */
   wire [`LG_PRF_ENTRIES:0]  w_ffs_alu_even, w_ffs_alu_odd, w_ffs_mem_even, w_ffs_mem_odd;
   
   logic 		     t_uq_full, t_uq_next_full;
   
   logic 		     t_uq_read;
   logic 		     n_ready_for_resume, r_ready_for_resume;
   
   
   mem_req_t t_mem_req;
   logic 		     t_mem_req_valid;

   logic 		     n_machine_clr, r_machine_clr;
   logic r_post_restart_arm;  /* arms at RAT->ACTIVE restart edge, stamps first alloc, disarms */
   logic 		     n_flush_req_l1d, r_flush_req_l1d;
   logic 		     n_flush_req_l1i, r_flush_req_l1i;
   logic 		     n_flush_line_req_l1i, r_flush_line_req_l1i;
   logic [`LG_L1I_NUM_SETS-1:0] n_flush_line_idx_l1i, r_flush_line_idx_l1i;
   
   logic 		     n_flush_cl_req, r_flush_cl_req;
   logic [(`M_WIDTH-1):0]    n_flush_cl_addr, r_flush_cl_addr;
   logic 		     n_flush_cl_inval, r_flush_cl_inval;
   logic 		     n_flush_pg_req, r_flush_pg_req;
   /* a restart's flush is under way (DRAIN / RAT): exec's
    * flash clear and the l1d's dead-op drain (drain_ds_complete) */
   logic 		     r_ds_done, n_ds_done;
   
   logic 		     t_can_retire_rob_head;
   logic 		     t_arch_fault;
   
   typedef enum logic [4:0] {
			     FLUSH_FOR_HALT = 'd0, //0			     
			     HALT = 'd1, //1
			     ACTIVE = 'd2 , //2
			     DRAIN = 'd3, //3
			     RAT = 'd4, //4
			     ALLOC_FOR_SERIALIZE = 'd6, //6
			     HALT_WAIT_FOR_RESTART = 'd7, //11
			     WAIT_FOR_SERIALIZE_AND_RESTART = 'd8, //12
			     ARCH_FAULT = 'd9,
			     CACHE_FLUSH = 'd14, // serializing CACHE op: nuke L1I/L1D/L2, then restart
			     DEAD = 'd15
			     } state_t;
   
   state_t r_state, n_state;
   logic 	r_pending_fault, n_pending_fault;
   logic        r_oldest_first_pending, n_oldest_first_pending;
   
   /* single-step: one architectural commit per 0->1 edge on `step` */
   logic        r_step_d, r_step_credit, n_step_credit;
   logic	r_single_step;
   wire         w_step_edge = step & ~r_step_d;

`ifdef ENABLE_DEBUG_WATCHPOINT
   // On-silicon HW breakpoint + store value+address watchpoint + fault-trap. Gated OFF
   // by default; henry binds bp_pc/bp_wp_x/fault_clear/dbg_frozen/dbg_wp_data
   // unconditionally, so when the guard is off the outputs tie to 0 (else branch) and no
   // compare logic is generated. Retiring insn matching bp_pc, or a store of bp_wp_val to
   // bp_wp_addr, latches r_bp_hit/r_wp_hit and freezes the core so GPRs/DRAM read coherent.
   // bp_pc/bp_wp_x are driver-programmable (slv_reg9-11), no re-synth.
   logic	r_bp_hit;
   /* fault_clear (ctrl bit18) doubles as bp resume: clears r_bp_hit so the core runs
    * full-speed to the NEXT bp_pc match (re-latches next hit). */
   /* bp_fault_only: freeze the pipe on a FAULT at bp_pc (the ROB head always carries the fault,
    * see t_arch_fault); else the classic retire-match.  A hot bp_pc that usually RETIRES would
    * freeze on every normal pass under retire-match -- fault-only waits for the rare crash. */
   wire		w_bp_match = bp_enable &
		(bp_fault_only
		 ? (t_arch_fault & (t_rob_head.pc[31:0] == bp_pc))
		 : ((t_retire     & (t_rob_head.pc[31:0]      == bp_pc)) |
		    (t_retire_two & (t_rob_next_head.pc[31:0] == bp_pc))));

   /* STORE value+address WATCHPOINT (rob_ptr-correlated).  The store ADDRESS (VA) rides
    * t_mem_req (with rob_ptr); the store DATA arrives later from the LSU's
    * store-data capture (t_core_store_data_ptr = its rob_ptr, lsu_sb.data).  On a store whose VA==bp_wp_addr,
    * remember its rob_ptr; when that rob_ptr's data arrives and equals bp_wp_val, FREEZE
    * -- i.e. freeze on the store that writes the CORRUPT value to the watched slot,
    * whichever instruction did it. */
   logic	r_wp_hit;
   logic	r_wp_pending;
   logic [`LG_ROB_ENTRIES-1:0] r_wp_robptr;
   logic [31:0]	r_wp_data;
   assign dbg_wp_data = r_wp_data;
   /* fault-only mode wants ONLY the fault-at-bp_pc freeze: suppress the store watchpoint too
    * (else a store matching a reset/stale bp_wp_addr spuriously freezes retirement -> boot hang). */
   /* PC+THRESHOLD store watchpoint -- the IRIX `be` small-int-in-a-pointer-field BIRTH catch
    * (2026-07-26).  The corrupt struct-field ADDRESS is nondeterministic heap, so we can't preset
    * bp_wp_addr to it; instead key on the store's PC (bp_wp_addr repurposed = producer PC, e.g.
    * 0f377124 `sw r21,0x1c(r17)`) and freeze when its DATA is SMALL (< bp_wp_val, e.g. 0x01000000)
    * -- a small int where a heap pointer belongs.  mem_req_t.pc is un-guarded for synth. */
   wire		w_wp_addr_match = bp_enable & ~bp_fault_only & t_mem_req_valid & t_mem_req.is_store &
		(t_mem_req.pc[31:0] == bp_wp_addr);
   wire		w_wp_data_here  = r_wp_pending & t_core_store_data_ptr_valid &
		(t_core_store_data_ptr == r_wp_robptr);
   /* freeze when the store DATA is a small int (below bp_wp_val threshold) = the corruption. */
   wire		w_wp_match      = w_wp_data_here & (lsu_sb.data[31:0] < bp_wp_val);


   /* this gets consumed by retirement logic */
   wire		w_step_ok   = (r_single_step | r_bp_hit | r_wp_hit) ? (t_step_edge) : 1'b1;
   assign dbg_frozen = {r_bp_hit, r_wp_hit, 1'b0};
`else
   /* debug watchpoint/fault-trap compiled out -- ports tied off, no compare logic generated */
   wire		w_step_ok   = r_single_step ? (t_step_edge) : 1'b1;
   assign dbg_frozen  = 3'd0;
   assign dbg_wp_data = 32'd0;
`endif

   always_comb
     begin
	n_step_last = r_step_last;
	t_step_edge = 1'b0;
	if(r_step_last & (step == 1'b0))
	  begin
	     n_step_last = 1'b0;
	  end
	else if((r_step_last == 1'b0) & (step == 1'b1))
	  begin
	     n_step_last = 1'b1;
	     t_step_edge = 1'b1;
	  end
     end // always_comb


   always_ff@(posedge clk)
     begin
	r_step_last <= reset ? 1'b0 : n_step_last;
	r_single_step <= reset ? 1'b0 : single_step;
`ifdef ENABLE_DEBUG_WATCHPOINT
	r_bp_hit <= reset ? 1'b0 : (fault_clear ? 1'b0 : (r_bp_hit | w_bp_match));
	r_wp_hit <= reset ? 1'b0 : (fault_clear ? 1'b0 : (r_wp_hit | w_wp_match));
	if(reset)
	  r_wp_data <= 32'd0;
	else if(w_wp_data_here)
	  r_wp_data <= lsu_sb.data[31:0];   /* exact data of the store to bp_wp_addr */
	/* single pending slot: remember the rob_ptr of a store to bp_wp_addr, cleared when
	 * its data arrives (or on fault_clear).  A newer match overwrites -- fine, since we
	 * only care about the store carrying the corrupt value bp_wp_val. */
	if(reset)
	  begin
	     r_wp_pending <= 1'b0;
	     r_wp_robptr  <= '0;
	  end
	else if(fault_clear)
	  begin
	     r_wp_pending <= 1'b0;
	  end
	else if(w_wp_addr_match)
	  begin
	     r_wp_pending <= 1'b1;
	     r_wp_robptr  <= t_mem_req.rob_ptr;
	  end
	else if(w_wp_data_here)
	  begin
	     r_wp_pending <= 1'b0;
	  end
`endif
     end


   logic [31:0] r_restart_cycles, n_restart_cycles;
   logic t_divide_ready;
   
   
   always_comb
     begin
	core_mem_req_valid = t_mem_req_valid;
	core_mem_req = t_mem_req;
	core_state = r_state;
     end // always_comb
   

   assign ready_for_resume = r_ready_for_resume;
   /* WAIT_FOR_SERIALIZE_AND_RESTART: the serializing op is alone in the ROB (an
    * SRMMU register access, performed by the l1d at the head) */
   assign head_of_rob_ptr_valid = (r_state == ACTIVE) | (r_state == WAIT_FOR_SERIALIZE_AND_RESTART);
   assign head_of_rob_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
   assign flush_req_l1d = r_flush_req_l1d;
   assign flush_req_l1i = r_flush_req_l1i;
   assign flush_line_req_l1i = r_flush_line_req_l1i;
   assign flush_line_idx_l1i = r_flush_line_idx_l1i;
   assign flush_cl_req = r_flush_cl_req;
   assign flush_cl_addr = r_flush_cl_addr;
   assign flush_cl_inval = r_flush_cl_inval;
   assign flush_pg_req = r_flush_pg_req;

   
   assign got_break = r_got_break;
   assign got_ud = r_got_ud;
   assign got_bad_addr = r_got_bad_addr;
   assign epc = r_epc;

   assign dbg_head_pc              = t_rob_head.pc[31:0];
   /* why is the head stuck? read-only debug packing of existing head signals.
    * [0] rob_empty (stall is upstream/fetch, not the head)
    * [1] head_complete (head done but not retiring => retire-gate blocked)
    * [2] can_retire   [3] faulted
    * [5:4] 0 (were the SPARC delay-slot flags)
    * [6] next_head_complete  [7] decode-queue empty */
   assign dbg_head_status = { 24'd0,
			      t_dq_empty,
			      w_rob_next_head_complete,
			      2'd0,
			      t_rob_head.faulted,
			      t_can_retire_rob_head,
			      w_rob_head_complete,
			      w_rob_empty };
`ifdef ENABLE_CYCLE_ACCOUNTING
   assign dbg_head_fetch_cycle     = t_rob_head.fetch_cycle[31:0];
   assign dbg_head_alloc_cycle     = t_rob_head.alloc_cycle[31:0];
`else
   assign dbg_head_fetch_cycle     = 'd0;
   assign dbg_head_alloc_cycle     = 'd0;
`endif
   assign dbg_serialize_cycle      = r_serialize_cycle;
   assign dbg_cycle                = r_cycle[31:0];
   assign dbg_oldest_first_pending = r_oldest_first_pending;
`ifdef GHOST_DEBUG
   always_ff@(negedge clk)
     begin
	if(t_retire & t_rob_head.faulted & (r_state == ACTIVE))
	  $display("[flt-retire] cyc=%d pc=%x head=%d nds=%b", r_cycle, t_rob_head.pc, r_rob_head_ptr, n_ds_done);
	if((r_state == DRAIN) | (r_state == RAT))
	  $display("[st] cyc=%d st=%d head=%d hv=%b ds=%b ret=%b hpc=%x", r_cycle, r_state, r_rob_head_ptr, head_of_rob_ptr_valid, r_ds_done, t_retire, t_rob_head.pc);
     end
`endif

   /* NULL-TARGET FREEZE.  A jump to VA 0 is architecturally legal but is
    * essentially never correct: the 2026-08-24 Linux oops was exactly that -- a
    * JALR that RETIRED with target 0 (epc=0, BadVA=0, ra=__split_vma+0x1a0).
    * Detecting it HERE instead of waiting for the kernel oops is what makes the
    * retire ring usable: the oops does not halt the machine, so the 256-entry
    * ring wraps in microseconds and the evidence is gone.  Freezing on the
    * event keeps the offending JALR and everything before it resident.
    *
    * Catches BOTH zero and BTB_POISON_PC, and the two mean different things:
    * poison => a COLD/INVALID BTB entry reached retire (the predictor made it);
    * zero   => a genuine NULL pointer in the program.  Without the poison split
    * these are indistinguishable, which is why the 2026-08-24 dump could not
    * say whether the predictor or the data was at fault.
    *
    * r_trace_frozen is a flop, so the triggering retire record is still written
    * this cycle and only later writes are suppressed.  Sticky until reset. */
   /* MUST check BOTH retire slots: the machine retires two per cycle, and an
    * indirect that commits in the SECOND slot (t_retire_two / t_rob_next_head)
    * would otherwise never be seen -- a detector that is structurally unable to
    * report the event it exists for. */
   /* COMMIT = either head-advance path (`if(t_retire || t_bump_rob_head)`, the
    * ROB free logic).  A MISPREDICTED branch asserts BOTH (measured: retire=1
    * bump=1 at the jalr commit), so t_retire alone was in fact sufficient for
    * the is_indirect triggers -- verified by directed test, and NOT the reason
    * the ring failed to freeze on 2026-08-27.  What t_retire cannot see is an
    * ARCH-FAULT commit: t_retire = t_rob_head_complete & !t_arch_fault, so a
    * faulting entry commits via t_bump_rob_head with t_retire LOW.  That is
    * what w_null_pc_head below needs, and it also puts the fault records --
    * the crash evidence -- into the ring instead of dropping them. */
   wire 	      w_head_commit = t_retire | t_bump_rob_head;
   wire 	      w_null_tgt_head = w_head_commit & t_rob_head.is_indirect &
				        ((t_rob_head.target_pc == 'd0) |
					 (t_rob_head.target_pc == `BTB_POISON_PC));
   wire 	      w_null_tgt_two  = t_retire_two & t_rob_next_head.is_indirect &
				        ((t_rob_next_head.target_pc == 'd0) |
					 (t_rob_next_head.target_pc == `BTB_POISON_PC));
   /* THE CRASH ITSELF, not one way of causing it.  On 2026-08-27 the board
    * took the __split_vma oops (epc=0, cause 2) and the ring did NOT freeze,
    * with the ring provably live -- so the transfer to 0 was NOT a committed
    * indirect with target 0.  The is_indirect triggers above are structurally
    * blind to an ERET into a corrupted EPC, or to any bad restart_pc.  An entry
    * FETCHED from 0 reaching commit catches all of them: the faulting entry
    * carries pc==0 and commits via t_bump_rob_head (t_retire is LOW on an arch
    * fault), which is why this needs w_head_commit and not t_retire. */
   wire 	      w_null_pc_head = w_head_commit & (t_rob_head.pc == 'd0);
   /* WILD RESTART -- the trigger that cannot be blind to the route taken.
    * Fires on ANY restart into the null page, which covers every way the core
    * can architecturally arrive at pc 0: a mispredicted branch resolving to 0
    * (target_pc) and an ERET into a corrupted EPC (resume_pc).  The
    * is_indirect triggers above see only the first of those, which is why they
    * stayed silent through the 2026-08-27 oops.  This is the silicon twin of
    * the sim-only `if(n_epc < 'd1000) $stop()` in the arch-fault path: the null
    * page is never mapped, so a restart into it is always a bug.  Reading
    * n_restart_* here is safe -- w_null_target is consumed only by always_ff
    * (a comb read would form a t_bump_rob_head/t_retire UNOPTFLAT loop). */
   wire 	      w_wild_restart = n_restart_valid &
				       (n_restart_pc[(`M_WIDTH-1):12] == 'd0);
   wire 	      w_null_target = w_null_tgt_head | w_null_tgt_two |
				      w_null_pc_head | w_wild_restart;

   /* The retire ring is a flight recorder: it NEVER back-pressures retirement.
    * (debug-infra defined this alongside its own ring; the merged tree uses the
    * r_rtrace ring, whose readback encoding is the one rtdump.cc decodes.) */
   wire        w_rt_stall = 1'b0;

`ifdef ENABLE_PC_TRACE
   /* ---- retire trace ring (rich) ---------------------------------------------
    * Every field below is ALREADY unconditional in rob_entry_t, so logging costs
    * ring storage only -- no new pipeline state.  Deliberately over-collects:
    * a reproduction costs ~2.5 h, so a missing field is far more expensive than
    * an unused one.
    *
    * 256 entries x 4 words (~1 BRAM36).  Readback reuses the existing debug port:
    *   dbg_trace_index[7:0] = entry, [9:8] = word
    *   w0 = pc[31:0]         w1 = target_pc[31:0]   (RESOLVED target for branches)
    *   w2 = data[31:0]       (core_mem_rsp.data for a load == the LOADED VALUE)
    *   w3 = {flags, ldst[4:0], opcode[7:0]}
    * take_br is the resolved branch direction -- it answers directly whether the
    * guard beqz was taken, which no register dump can show.
    *
    * Frozen on a retired indirect whose target is 0 or BTB_POISON_PC. */
   /* TWO BANKS, not one array with two write ports: the machine retires two per
    * cycle, and a single array written twice in a cycle will not infer as BRAM
    * (it degrades to LUTRAM, far too costly at 256x128).  Bank E holds the head
    * slot, bank O the second retire slot, both written in the same cycle and
    * sharing one pair index.  Readback keeps the LINEAR order the driver already
    * expects: entry[0] = E[0], entry[1] = O[0], entry[2] = E[1] ...  so
    * dbg_trace_index[0] selects the bank and [7:1] the row, and the driver needs
    * no change.  WHY this matters: logging only the head hid every second
    * instruction -- both 2026-08-29 captures were missing the nop between the
    * faulting load and the branch, so the retire stream was half blind. */
   localparam LG_RT_BANK = `LG_RTRACE_ENTRIES - 1;   /* per-bank depth, log2 */
   logic [215:0]       r_rtrace_e [(1<<LG_RT_BANK)-1:0];
   logic [215:0]       r_rtrace_o [(1<<LG_RT_BANK)-1:0];
   logic [LG_RT_BANK-1:0] r_rtrace_ptr;
   logic 	       r_rtrace_frozen;
   logic [215:0]       r_rtrace_row_e, r_rtrace_row_o;

   /* Cycles since the previous committed head, saturating.  Logged with every
    * record so a long push-out (mispredict recovery, miss, replay) is visible in
    * the trace itself; the value stored with a record is the gap that PRECEDED
    * it.  The record is 144b, not 128b, because each bank is 2 RAMB36 in 512x72
    * SDP mode -- 144b is already paid for, so these bits cost no extra BRAM. */
   localparam RT_GAP_W = 8;
   logic [RT_GAP_W-1:0] r_rt_gap, n_rt_gap;
   always_comb
     begin
	n_rt_gap = w_head_commit ? 'd0 :
		   (r_rt_gap == {RT_GAP_W{1'b1}}) ? r_rt_gap : (r_rt_gap + 'd1);
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rt_gap <= 'd0;
	  end
	else
	  begin
	     r_rt_gap <= n_rt_gap;
	  end
     end // always_ff

   /* ---- TIP-style stall ATTRIBUTION (3 bits, free) ----------------------
    * r_rt_gap already gives the CYCLES chargeable to each instruction (the
    * head-stall that preceded its retirement), so sum(gap)/insns reconciles to
    * CPI.  What it lacks is the REASON, which is what turns a gap histogram
    * into a time-proportional profile.  This adds the reason in the 3 bits that
    * were already sitting as `3'd0` padding at the top of the record -- so the
    * record stays 216b and the BRAM footprint does not change.
    *
    * Deliberately encodes only what CANNOT be recovered offline: the record
    * already carries opcode/is_store/is_br/faulted, so mem-vs-muldiv-vs-alu is
    * derived in post-processing by joining EXEC against opcode.  These codes
    * cover WHY retirement was blocked, which is invisible after the fact.
    *
    * Latched on the FIRST stalled cycle of a gap (r_rt_gap==0 and not
    * committing) and held, so the gap is attributed to what STARTED it rather
    * than to whatever happened to be true when it finally drained. */
   localparam [2:0] RT_ST_NONE  = 3'd0;  /* retired with no stall */
   localparam [2:0] RT_ST_FLUSH = 3'd1;  /* machine not ACTIVE: mispredict recovery/drain/restart */
   localparam [2:0] RT_ST_EMPTY = 3'd2;  /* ROB empty: FRONT-END starved (fetch/icache/TLB) */
   localparam [2:0] RT_ST_BP    = 3'd3;  /* retire back-pressure (single-step) */
   localparam [2:0] RT_ST_EXEC  = 3'd4;  /* head present, NOT complete: join w/ opcode offline */
   localparam [2:0] RT_ST_OTHER = 3'd7;  /* head complete but retire still gated */
   logic [2:0] r_rt_stall, n_rt_stall;
   wire [2:0]  w_rt_stall_cls = (r_state != ACTIVE)                     ? RT_ST_FLUSH :
			        t_rob_empty                             ? RT_ST_EMPTY :
			        w_rt_stall                              ? RT_ST_BP    :
			        (~t_rob_head_complete)                  ? RT_ST_EXEC  :
			                                                  RT_ST_OTHER;
   always_comb
     begin
	n_rt_stall = w_head_commit   ? RT_ST_NONE :
		     (r_rt_gap == 'd0) ? w_rt_stall_cls :   /* first stalled cycle: latch */
		                        r_rt_stall;         /* hold for the rest of the gap */
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rt_stall <= RT_ST_NONE;
	  end
	else
	  begin
	     r_rt_stall <= n_rt_stall;
	  end
     end // always_ff

   wire [31:0] 	       w_rt_flags = {25'd0,
				     t_rob_head.is_store,
				     t_rob_head.valid_dst,
				     t_rob_head.take_br,
				     t_rob_head.is_br,
				     t_rob_head.is_indirect,
				     1'b0,
				     t_rob_head.faulted};

   wire [31:0] 	       w_rt_flags2 = {25'd0,
				      t_rob_next_head.is_store,
				      t_rob_next_head.valid_dst,
				      t_rob_next_head.take_br,
				      t_rob_next_head.is_br,
				      t_rob_next_head.is_indirect,
				      1'b0,
				      t_rob_next_head.faulted};

   wire [215:0]        w_rt_rec_head = { r_rt_stall,
					 t_rob_head.hi_nzB,
					 t_rob_head.hi_nzA,
					 r_rob_head_ptr[`LG_ROB_ENTRIES-1:0],
					 t_rob_head.wr_echo,
					 t_rob_head.srcB_val,
					 t_rob_head.fwd_selB,
					 t_rob_head.post_restart,
					 2'd0,
					 t_rob_head.is_ret,
					 t_rob_head.fwd_sel,   /* {fwd_int,fwd_mem} operand-mux select at execute */
					 t_rob_head.srcA_arch[4:0],
					 t_rob_head.srcA_ptr,
					 t_rob_head.pdst,
					 t_rob_head.exec_cycle,
					 r_rt_gap,
					 {{(11-`LG_BPU_TBL_SZ){1'b0}}, t_rob_head.bpu_idx},   /* was pht_idx[10:0]; same 11b slot */
					 t_rob_head.br_pred,
					 w_rt_flags[6:0],
					 t_rob_head.ldst[4:0],
					 t_rob_head.opcode,
					 t_rob_head.data[31:0],
					 t_rob_head.target_pc[31:0],
					 t_rob_head.pc[31:0] };

   wire [215:0]        w_rt_rec_two  = { r_rt_stall,
					 t_rob_next_head.hi_nzB,
					 t_rob_next_head.hi_nzA,
					 r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0],
					 t_rob_next_head.wr_echo,
					 t_rob_next_head.srcB_val,
					 t_rob_next_head.fwd_selB,
					 t_rob_next_head.post_restart,
					 2'd0,
					 t_rob_next_head.is_ret,
					 t_rob_next_head.fwd_sel,   /* {fwd_int,fwd_mem} operand-mux select at execute */
					 t_rob_next_head.srcA_arch[4:0],
					 t_rob_next_head.srcA_ptr,
					 t_rob_next_head.pdst,
					 t_rob_next_head.exec_cycle,
					 r_rt_gap,
					 {{(11-`LG_BPU_TBL_SZ){1'b0}}, t_rob_next_head.bpu_idx},   /* was pht_idx[10:0]; same 11b slot */
					 t_rob_next_head.br_pred,
					 w_rt_flags2[6:0],
					 t_rob_next_head.ldst[4:0],
					 t_rob_next_head.opcode,
					 t_rob_next_head.data[31:0],
					 t_rob_next_head.target_pc[31:0],
					 t_rob_next_head.pc[31:0] };

   /* Filler for a cycle that retired ONE instruction: all-ones is impossible for
    * a real record (opcode ff is not a valid uop), so the dump shows ffffffff and
    * op=ff and an odd slot is never mistaken for a retired instruction. */
   wire [215:0]        w_rt_rec_none = {216{1'b1}};

   /* ---- ONE-SHOT capture mode (rt_oneshot, ctrl bit22) -------------------
    * Default is a continuously-wrapping ring that freezes on w_null_target,
    * i.e. "the last 1024 commits BEFORE a trigger".  Right for fault capture,
    * wrong for profiling: the window is only ~82us at CPI 8, it always ENDS at
    * the trigger, and a coherent dump requires HALTING the core because a live
    * ring reads torn (three reads of one index return three different values).
    *
    * One-shot: a rising edge on rt_oneshot rewinds the ring and arms it; it
    * records the next 1024 commits then freezes ITSELF.  The dump is then
    * coherent WITH THE CORE STILL RUNNING -- so the soak is never interrupted
    * and many independent windows can be sampled over time, which is what a
    * time-proportional profile needs.  Costs two flops and a comparator. */
   logic 	       r_rt_os_d, r_rt_os_arm;
   wire 	       w_rt_os_edge = rt_oneshot & ~r_rt_os_d;
   wire 	       w_rt_full    = (r_rtrace_ptr == {LG_RT_BANK{1'b1}});

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rtrace_ptr <= 'd0;
	     r_rtrace_frozen <= 1'b0;
	     r_rt_os_d <= 1'b0;
	     r_rt_os_arm <= 1'b0;
	  end
	else
	  begin
	     r_rt_os_d <= rt_oneshot;
	     if(w_rt_os_edge)
	       begin
		  /* rewind + arm: the window STARTS here instead of ending at a trigger */
		  r_rtrace_ptr <= 'd0;
		  r_rtrace_frozen <= 1'b0;
		  r_rt_os_arm <= 1'b1;
	       end
	     else
	       begin
		  /* fault_clear (ctrl bit18) releases the freeze and puts the ring
		   * back into continuous wrapping mode.  Previously r_rtrace_frozen
		   * cleared ONLY on reset or another one-shot edge, so a one-shot
		   * profiling capture left FAULT capture blind for the rest of the
		   * run and the only way back was a PL reprogram -- which restarts
		   * the soak and destroys the very window being profiled.  Also
		   * cancels a one-shot still in flight.  w_null_target is evaluated
		   * AFTER this, so a trigger firing in the same cycle as the clear
		   * still freezes and the capture is not lost. */
		  if(fault_clear)
		    begin
		       r_rtrace_frozen <= 1'b0;
		       r_rt_os_arm <= 1'b0;
		    end
		  if(w_null_target)
		    begin
		       r_rtrace_frozen <= 1'b1;
		    end
		  if(w_head_commit & !r_rtrace_frozen)
		    begin
		       r_rtrace_e[r_rtrace_ptr] <= w_rt_rec_head;
		       r_rtrace_o[r_rtrace_ptr] <= t_retire_two ? w_rt_rec_two : w_rt_rec_none;
		       r_rtrace_ptr <= r_rtrace_ptr + 'd1;
		       if(r_rt_os_arm & w_rt_full)
			 begin
			    r_rtrace_frozen <= 1'b1;   /* buffer full: self-freeze */
			    r_rt_os_arm <= 1'b0;
			 end
		    end
	       end
	  end
	r_rtrace_row_e <= r_rtrace_e[dbg_trace_index[LG_RT_BANK:1]];
	r_rtrace_row_o <= r_rtrace_o[dbg_trace_index[LG_RT_BANK:1]];
     end // always_ff

   /* linear next-write slot = pair index * 2, so the driver's 0..255 walk is unchanged */
   wire [215:0]        w_rtrace_row = r_rtrace_sel ? r_rtrace_row_o : r_rtrace_row_e;
   logic 	       r_rtrace_sel;
   always_ff@(posedge clk)
     begin
	r_rtrace_sel <= dbg_trace_index[0];
     end
   /* Keep the frozen flag at bit 15 regardless of ring depth so the host decode
    * (frozen=(s>>15)&1, wptr=s&0x7fff) is independent of LG_RTRACE_ENTRIES. */
   assign dbg_trace_wptr = {r_rtrace_frozen, {(14-LG_RT_BANK){1'b0}}, r_rtrace_ptr, 1'b0};
   /* 216b record = 7 words.  Word select is {index[18], index[16:15]} so index[17]
    * stays free for the GHR readback in core_l1d_l1i (w_hist_sel = index[17:15]>=4). */
   wire [2:0] w_rt_word = {dbg_trace_index[18], dbg_trace_index[16:15]};
   /* DEBUG: index[14]=1 snarfs the ROB-indexed mem-op PC shadow (rob slot in
    * index[3:0]) instead of a ring word.  index[14] is unused by ring reads (row
    * = index[10:1] at LG_RTRACE_ENTRIES<=11, word = index[18]/[16:15]), and with
    * index[17:15]<4 and index[19]=0 the outer core_l1d_l1i mux passes it through. */
   /* DEBUG: index[14]&index[4] snarfs the last-restart record, word = index[2:0].
    * word0's 0x5A top byte is the live-probe discriminator. */
   wire w_rst_sel = dbg_trace_index[14] & dbg_trace_index[4];
   wire [31:0] w_rst_word0 = {8'h5A, 8'd0, {(8-`LG_ROB_ENTRIES){1'b0}}, r_restart_head_ptr, 5'd0, r_restart_why};
   wire [31:0] w_rst_word = (dbg_trace_index[2:0] == 3'd0) ? w_rst_word0 :
			    (dbg_trace_index[2:0] == 3'd1) ? r_restart_pc[31:0] :
			    (dbg_trace_index[2:0] == 3'd2) ? r_restart_src_pc[31:0] :
			    (dbg_trace_index[2:0] == 3'd3) ? r_restart_cycle :
			    (dbg_trace_index[2:0] == 3'd4) ? r_restart_count :
			    r_restart_retired;
   assign dbg_trace_data = w_rst_sel ? w_rst_word :
			   dbg_trace_index[14] ? w_dbg_memop_pc :
			   (w_rt_word == 3'd4) ? w_rtrace_row[159:128] :
			   (w_rt_word == 3'd5) ? w_rtrace_row[191:160] :
			   (w_rt_word == 3'd6) ? {8'd0, w_rtrace_row[215:192]} :
			   (w_rt_word == 3'd7) ? 32'd0 :
			   (dbg_trace_index[16:15] == 2'd0) ? w_rtrace_row[31:0]   :
			   (dbg_trace_index[16:15] == 2'd1) ? w_rtrace_row[63:32]  :
			   (dbg_trace_index[16:15] == 2'd2) ? w_rtrace_row[95:64]  :
			                                      w_rtrace_row[127:96];
`elsif ENABLE_TRACE_BUFFER
   // ---- trace buffer: log head + next_head {pc,counters,flags} on retire OR arch-fault (incl. II) ----
   // row = 12 words = 2 records; record = {pc, fetch_cycle, alloc_cycle, complete_cycle, retire_cycle, {valid,faulted,cause}}
   // NOTE: verilator-only (see machine.vh) -- the 256x384b RAM dominates FPGA build time.
   logic [11:0][31:0] r_trace_ram [255:0];
   logic [7:0] 	      r_trace_wptr;
   logic [11:0][31:0] r_trace_row;
   logic 	      r_trace_frozen;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_trace_frozen <= 1'b0;
	  end
	else if(w_null_target)
	  begin
	     r_trace_frozen <= 1'b1;
	  end
     end // always_ff

   wire 	      w_trace_we   = (t_retire | (t_arch_fault & (r_state == ARCH_FAULT))) & (r_state != DEAD) & !r_trace_frozen;

`ifdef VERILATOR
   /* make the event loud in sim too -- on silicon it shows up by itself as
    * epc/BadVA = deadcafc in the oops, but a sim run would otherwise only
    * reveal it via the frozen-ring bit, which nobody thinks to read. */
   always_ff@(posedge clk)
     begin
	/* only the FIRST event -- w_null_target can be driven by sticky sources, so an unqualified print emits every cycle
	 * for the rest of the run (8.9GB of log in two minutes of a Linux boot). */
	if(w_null_target & (~r_trace_frozen))
	  begin
	     if(w_wild_restart)
	       begin
		  $display("[WILD-RESTART] cyc=%d restart_pc=%x (head pc=%x op=%d)",
			   r_cycle, n_restart_pc, t_rob_head.pc, t_rob_head.opcode);
	       end
	     if(w_null_pc_head)
	       begin
		  $display("[NULL-PC] cyc=%d commit of an entry FETCHED from 0 (faulted=%b)",
			   r_cycle, t_rob_head.faulted);
	       end
	     $display("[NULL-TARGET] cyc=%d slot=%s pc=%x target=%x src=%s",
		      r_cycle, w_null_tgt_head ? "head" : "two",
		      w_null_tgt_head ? t_rob_head.pc : t_rob_next_head.pc,
		      w_null_tgt_head ? t_rob_head.target_pc : t_rob_next_head.target_pc,
		      ((w_null_tgt_head ? t_rob_head.target_pc : t_rob_next_head.target_pc)
		       == `BTB_POISON_PC) ? "COLD-BTB-POISON" : "REAL-NULL");
	  end
     end // always_ff
`endif
   wire [31:0] 	      w_head_flags = {25'd0, (t_retire | t_arch_fault), t_arch_fault, 5'd0};
   wire [31:0] 	      w_next_flags = {25'd0, t_retire_two, 1'b0, 5'd0};
   always_ff@(posedge clk)
     begin
	if(reset) r_trace_wptr <= 8'd0;
	else if(w_trace_we)
	  begin
	     r_trace_ram[r_trace_wptr] <=
		{ w_next_flags, r_cycle[31:0], t_rob_next_head.complete_cycle[31:0], t_rob_next_head.alloc_cycle[31:0], t_rob_next_head.fetch_cycle[31:0], t_rob_next_head.pc[31:0],
		  w_head_flags, r_cycle[31:0], t_rob_head.complete_cycle[31:0],      t_rob_head.alloc_cycle[31:0],      t_rob_head.fetch_cycle[31:0],      t_rob_head.pc[31:0] };
	     r_trace_wptr <= r_trace_wptr + 8'd1;
	  end
	r_trace_row <= r_trace_ram[dbg_trace_index[11:4]];
     end
   /* MSB of the wptr readback = "ring is frozen on a null-target event", so the
    * host can tell a captured trace from a live wrapping one with no new reg. */
   assign dbg_trace_wptr = {7'd0, r_trace_frozen, r_trace_wptr};   /* port widened to 16b for the 32K PC-trace ring */
   assign dbg_trace_data = r_trace_row[dbg_trace_index[3:0]];
`elsif STALL_SNAP
   /* debug: stall snapshot on the otherwise-unused trace port (index[4:0] = word).
    * The machine is wedged when this is read, so live values are the snapshot. */
   logic [31:0] r_snap_since_retire;
   logic [31:0] r_snap_word;
   always_ff@(posedge clk)
     begin
	r_snap_since_retire <= (reset || t_retire) ? 32'd0 : (r_snap_since_retire + 32'd1);
	r_snap_word <= (dbg_trace_index[4:0] == 5'd0) ? {16'h5AA5, 2'd0, r_state, t_rob_head_complete, t_rob_head.faulted, t_rob_empty, 6'd0} :
		       (dbg_trace_index[4:0] == 5'd1) ? t_rob_head.pc[31:0] :
		       (dbg_trace_index[4:0] == 5'd2) ? {1'b0, t_rob_head.srcA_ptr, 1'b0, t_rob_head.pdst, 1'b0, t_rob_head.old_pdst, {(8-`LG_ROB_ENTRIES-1){1'b0}}, r_rob_head_ptr} :
		       (dbg_trace_index[4:0] == 5'd3) ? {{(32-N_ROB_ENTRIES){1'b0}}, r_rob_inflight} :
		       (dbg_trace_index[4:0] == 5'd4) ? {24'd0, mem_quiet, mem_color_busy, restart_color, w_exec_color_pending, memq_empty, 1'b0} :
		       (dbg_trace_index[4:0] == 5'd5) ? r_snap_since_retire :
		       (dbg_trace_index[4:0] == 5'd6) ? {1'b0, r_alloc_rat[arch_idx(27)], 1'b0, r_retire_rat[arch_idx(27)], 1'b0, r_alloc_rat[arch_idx(26)], 1'b0, r_retire_rat[arch_idx(26)]} :
		       (dbg_trace_index[4:0] == 5'd7) ? {{(8-`LG_ROB_ENTRIES-1){1'b0}}, r_rob_tail_ptr, 24'd0} :
		       (dbg_trace_index[4:0] >= 5'd8 && dbg_trace_index[4:0] < 5'd18) ? w_dbg_exec_snap[{dbg_trace_index[4:0] - 5'd8, 5'd0} +: 32] :
		       32'hDEADBEEF;
     end
   assign dbg_trace_wptr = 'd0;
   assign dbg_trace_data = r_snap_word;
`else
   assign dbg_trace_wptr = 'd0;
   assign dbg_trace_data = 'd0;
`endif

   assign l1i_flush_done = n_l1i_flush_complete;
   assign l1d_flush_done = n_l1d_flush_complete;
   assign l2_flush_done = n_l2_flush_complete;
   
   assign dbg_rob_inflight = r_rob_inflight;
   popcount #(`LG_ROB_ENTRIES) inflight0 (.in(r_rob_inflight), 
					  .out(inflight));

   
   wire uop_t w_uop, w_uop2;
   uop_t t_dec_uop, t_alloc_uop;
   uop_t t_dec_uop2, t_alloc_uop2;
   /* somerset: a cracked instruction's second uop (decode_ppc uop_b) */
   uop_t t_dec_uop_b, t_dec_uop2_b;
   wire w_dec0_crack, w_dec1_crack;
   /* lmw/stmw sequencer: r_seq_k is the next register's offset from rD */
   wire w_dec0_multi, w_dec1_multi;
   logic [5:0] r_seq_k, n_seq_k;
   /* string ops: decode builds each step's uop from r_seq_k and names the last */
   wire w_dec0_str, w_dec0_str_last, w_dec0_str_drain;
   /* the decoded rD's GPR number (arch index - 1) plus k reaches r31; dcbz: the
    * eighth word */
   wire w_seq_last = w_dec0_str ? w_dec0_str_last :
		     t_dec_uop.ppc[`PPC_DCBZ] ? (r_seq_k[4:0] == 5'd7) :
		     (((t_dec_uop.is_store ? t_dec_uop.srcB[4:0] : t_dec_uop.dst[4:0]) - 5'd1 + r_seq_k[4:0]) == 5'd31);
   /* lswx/stswx read XER's byte count at decode: before step 0, wait until
    * everything older has retired (the ROB and the decode queue are empty), so
    * r_xer_bc, the committed count, is this instruction's */
   logic [6:0] r_xer_bc;
   wire w_str_hold = w_dec0_str_drain && (r_seq_k == 6'd0) &&
		     !(t_rob_empty && (r_dq_cnt == 'd0));

   /* integer RAT read ports: 4 rename reads, 2 displaced-mapping reads.  A uop
    * that reads more than srcA/srcB from the GPRs (srcC: a reg+reg address
    * index) allocates alone (t_enough_next_iprfs), so it borrows slot 2's
    * rename port. */
   wire w_uop_cd  = w_uop.srcC_valid & !w_uop.flags_src_valid;
   wire w_uop2_cd = w_uop2.srcC_valid & !w_uop2.flags_src_valid;
   wire [LG_N_INT_ARCH-1:0] w_rat_rp2 = w_uop_cd ? arch_idx(w_uop.srcC) : arch_idx(w_uop2.srcA);
   wire [LG_N_INT_ARCH-1:0] w_rat_rp3 = arch_idx(w_uop2.srcB);
   wire [LG_N_INT_ARCH-1:0] w_rat_op1 = arch_idx(w_uop2.dst);
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd0 = r_alloc_rat[arch_idx(w_uop.srcA)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd1 = r_alloc_rat[arch_idx(w_uop.srcB)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd2 = r_alloc_rat[w_rat_rp2];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd3 = r_alloc_rat[w_rat_rp3];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_old0 = r_alloc_rat[arch_idx(w_uop.dst)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_old1 = r_alloc_rat[w_rat_op1];
   uop_t t_dq_push_uop, t_dq_push_uop2;   /* what the decode queue takes */
      
   /* a cracked instruction takes both decode-queue slots: insn_two waits */
   assign insn_ack = !t_dq_full && insn_valid && (r_state == ACTIVE) && !r_oldest_first_pending &&
		     !(w_dec0_crack && t_dq_next_full) &&
		     !(w_dec0_multi && !w_seq_last) &&   /* lmw/stmw: held until its r31 uop */
		     !w_str_hold;
   assign insn_ack_two = !t_dq_full &&
			 insn_valid &&
			 !t_dq_next_full &&
			 insn_valid_two && (r_state == ACTIVE) && !r_oldest_first_pending &&
			 !w_dec0_crack && !w_dec1_crack && !w_dec0_multi && !w_dec1_multi;
   
   assign restart_pc = r_restart_pc;
   assign restart_src_pc = r_restart_src_pc;
   assign restart_src_is_indirect = r_restart_src_is_indirect;

   assign dead_rob_mask = r_rob_dead_insns;
   assign restart_valid = r_restart_valid;


   
   assign branch_pc = r_branch_pc;
   assign branch_target = r_branch_target;
   assign branch_is_indirect = r_branch_is_indirect;
   assign branch_pc_valid = r_branch_valid;
   assign branch_fault = r_branch_fault;
   assign branch_bpu_idx = r_branch_bpu_idx;
   
   assign took_branch = r_took_branch;
   
   
   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : r_cycle + 'd1;

     end

   /* DEBUG last-restart record: stamp the cycle + count on the restart edge
    * (restart_valid is held until acked in the serialize/flush states), and
    * count retires since -- 0 retired = wedged straight out of the restart. */
   wire w_restart_edge = n_restart_valid & !r_restart_valid;
   always_ff@(posedge clk)
     begin
	r_restart_cycle <= reset ? 'd0 : w_restart_edge ? r_cycle[31:0] : r_restart_cycle;
	r_restart_count <= reset ? 'd0 : w_restart_edge ? (r_restart_count + 'd1) : r_restart_count;
	r_restart_retired <= (reset | w_restart_edge) ? 'd0 :
			     (r_restart_retired + {30'd0, t_retire_two, t_retire & !t_retire_two});
     end // always_ff@ (posedge clk)



`ifdef VERILATOR
   logic [31:0] r_clear_cnt;
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_clear_cnt <= 'd0;
	  end
	else if(n_ds_done)
	  begin
	     r_clear_cnt <=  r_clear_cnt + 'd1;
	  end
     end
`endif


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_flush_req_l1i <= 1'b0;
	     r_flush_line_req_l1i <= 1'b0;
	     r_flush_line_idx_l1i <= 'd0;
	     r_flush_req_l1d <= 1'b0;
	     r_flush_cl_req <= 1'b0;
	     r_flush_cl_addr <= 'd0;
	     r_flush_cl_inval <= 1'b0;
	     r_flush_pg_req <= 1'b0;
	     r_restart_pc <= 'd0;
	     r_restart_src_pc <= 'd0;
	     r_restart_src_is_indirect <= 1'b0;
	     r_restart_why <= RST_WHY_NONE;
	     r_restart_head_ptr <= 'd0;
	     r_branch_pc <= 'd0;
	     r_branch_target <= 'd0;
	     r_branch_is_indirect <= 1'b0;
	     r_took_branch <= 1'b0;
	     r_branch_valid <= 1'b0;
	     r_branch_fault <= 1'b0;
	     r_branch_bpu_idx <= 'd0;
	     r_restart_valid <= 1'b0;
	     r_got_break <= 1'b0;
	     r_pending_break <= 1'b0;
	     r_pending_ud <= 1'b0;
	     r_pending_bad_addr <= 1'b0;	     	     
	     r_got_ud <= 1'b0;
	     r_got_bad_addr <= 1'b0;
	     r_ready_for_resume <= 1'b0;
	     r_l1i_flush_complete <= 1'b0;
	     r_l1d_flush_complete <= 1'b0;
	     r_l2_flush_complete <= 1'b0;
	     r_xflush_pend <= 1'b0;
	     r_xflush_done <= 1'b0;
	     r_xflush_ppn <= 'd0;
	     r_xflush_whole <= 1'b1;
	     r_xflush_drop <= 1'b0;
	     r_ds_done <= 1'b0;
	     drain_ds_complete <= 1'b0;
	     r_epc <= 'd0;
	  end
	else
	  begin
	     r_flush_req_l1d <= n_flush_req_l1d;
	     r_flush_req_l1i <= n_flush_req_l1i;
	     r_flush_line_req_l1i <= n_flush_line_req_l1i;
	     r_flush_line_idx_l1i <= n_flush_line_idx_l1i;
	     r_flush_cl_req <= n_flush_cl_req;
	     r_flush_cl_addr <= n_flush_cl_addr;
	     r_flush_cl_inval <= n_flush_cl_inval;
	     r_flush_pg_req <= n_flush_pg_req;
	     r_restart_pc <= n_restart_pc;
	     r_restart_src_pc <= n_restart_src_pc;
	     r_restart_src_is_indirect <= n_restart_src_is_indirect;
	     r_restart_why <= n_restart_why;
	     r_restart_head_ptr <= n_restart_head_ptr;
	     r_branch_pc <= n_branch_pc;
	     r_branch_target <= n_branch_target;
	     r_branch_is_indirect <= n_branch_is_indirect;
	     r_took_branch <= n_took_branch;
	     r_branch_valid <= n_branch_valid;
	     r_branch_fault <= n_branch_fault;
	     r_branch_bpu_idx <= n_branch_bpu_idx;
	     r_restart_valid <= n_restart_valid;
	     r_got_break <= n_got_break;
	     r_pending_break <= n_pending_break;
	     r_pending_ud <= n_pending_ud;
	     r_pending_bad_addr <= n_pending_bad_addr;	     	     
	     r_got_ud <= n_got_ud;
	     r_got_bad_addr <= n_got_bad_addr;
	     r_ready_for_resume <= n_ready_for_resume;
	     r_l1i_flush_complete <= n_l1i_flush_complete;
	     r_l1d_flush_complete <= n_l1d_flush_complete;
	     r_l2_flush_complete <= n_l2_flush_complete;
	     r_xflush_pend <= n_xflush_pend;
	     r_xflush_done <= n_xflush_done;
	     r_xflush_ppn <= n_xflush_ppn;
	     r_xflush_whole <= n_xflush_whole;
	     r_xflush_drop <= n_xflush_drop;
	     r_ds_done <= n_ds_done;
	     drain_ds_complete <= r_ds_done;
	     r_epc <= n_epc;
	  end
     end // always_ff@ (posedge clk)

   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_state <= FLUSH_FOR_HALT;
	     r_restart_cycles <= 'd0;
	     r_machine_clr <= 1'b0;
	     r_post_restart_arm <= 1'b0;
	     r_got_restart_ack <= 1'b0;
	     r_pending_fault <= 1'b0;
	     r_oldest_first_pending <= 1'b0;
	     r_serialize_cycle <= 32'd0;
	  end
	else
	  begin
	     r_state <= n_state;
	     r_restart_cycles <= n_restart_cycles;
	     r_machine_clr <= n_machine_clr;
	     if(r_state == RAT && n_state == ACTIVE)
	       begin
		  r_post_restart_arm <= 1'b1;
	       end
	     else if(t_alloc)
	       begin
		  r_post_restart_arm <= 1'b0;
	       end
	     r_got_restart_ack <= n_got_restart_ack;
	     r_pending_fault <= n_pending_fault;
	     r_oldest_first_pending <= n_oldest_first_pending;
	     r_serialize_cycle <= (n_oldest_first_pending && !r_oldest_first_pending) ? r_cycle[31:0] : r_serialize_cycle;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_arch_a0 <= 'd0;
	  end
	else if(t_rob_head.valid_dst && t_retire && t_rob_head.ldst == 'd4)
	  begin
	     r_arch_a0 <= t_rob_head.data[31:0];
	  end
     end
   
   /* the committed XER byte count (arch 42) for lswx/stswx (w_str_hold) */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_xer_bc <= 7'd0;
`ifdef VERILATOR
	     if(have_checkpoint() != 0)
	       begin
		  r_xer_bc <= 7'(ckpt_reg(75));
	       end
`endif
	  end
	else if(t_retire_two && t_rob_next_head.valid_dst && (t_rob_next_head.ldst == 'd42))
	  begin
	     r_xer_bc <= t_rob_next_head.data[6:0];
	  end
	else if(t_retire && t_rob_head.valid_dst && (t_rob_head.ldst == 'd42))
	  begin
	     r_xer_bc <= t_rob_head.data[6:0];
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
   	if(reset)
   	  begin
   	     retire_reg_ptr <= 'd0;
   	     retire_reg_data <= 'd0;
   	     retire_reg_valid <= 1'b0;
   	     retire_reg_two_ptr <= 'd0;
   	     retire_reg_two_data <= 'd0;
   	     retire_reg_two_valid <= 1'b0;
   	     retire_fp_reg_ptr <= 'd0;
   	     retire_fp_reg_data <= 'd0;
   	     retire_fp_reg_valid <= 1'b0;
   	     retire_fp_reg_two_ptr <= 'd0;
   	     retire_fp_reg_two_data <= 'd0;
   	     retire_fp_reg_two_valid <= 1'b0;
   	     retire_valid <= 1'b0;
	     retire_two_valid <= 1'b0;
	     
   	     retire_pc <= 'd0;
	     retire_two_pc <= 'd0;
	     retire_op <= 'd0;
	     retire_two_op <= 'd0;
	     
	     retired_call <= 1'b0;
	     retired_ret <= 1'b0;
	     retired_rob_ptr_valid <= 1'b0;
	     
	     retired_rob_ptr_two_valid <= 1'b0;
	     retired_rob_ptr <= 'd0;
	     retired_rob_ptr_two <= 'd0;
   	  end
   	else
   	  begin
   	     retire_reg_ptr <= t_rob_head.ldst;
   	     /* a write to arch 0 (a compare's dummy dst) is not architectural */
   	     retire_reg_data <= t_rob_head.data[`M_WIDTH-1:0];
   	     retire_reg_valid <= t_rob_head.valid_dst && (t_rob_head.ldst != 'd0) && t_retire;
   	     retire_reg_two_ptr <= t_rob_next_head.ldst;
   	     retire_reg_two_data <= t_rob_next_head.data[`M_WIDTH-1:0];
   	     retire_reg_two_valid <= t_rob_next_head.valid_dst && (t_rob_next_head.ldst != 'd0) && t_retire_two;
   	     retire_fp_reg_ptr <= t_rob_head.ldst[4:0];
   	     retire_fp_reg_data <= t_rob_head.data;
   	     retire_fp_reg_valid <= t_rob_head.valid_fp_dst && t_retire;
   	     retire_fp_reg_two_ptr <= t_rob_next_head.ldst[4:0];
   	     retire_fp_reg_two_data <= t_rob_next_head.data;
   	     retire_fp_reg_two_valid <= t_rob_next_head.valid_fp_dst && t_retire_two;
	     
   	     /* an injected ext_flush uop (XFLUSH/XPG_*) leaves the ROB like any CACHE op
   	      * but is NOT an architectural instruction -- it replaced the insn at .pc,
   	      * which the restart re-executes -- so it must not count as retired (an IRQ
   	      * uop never retires either: it commits through the fault path). */
   	     /* somerset: a cracked instruction's uop0 neither (its uop1 retires it) */
   	     /* (an update pair retiring as a unit reports in slot 1: same pc) */
   	     retire_valid <= t_retire & !is_xflush(t_rob_head.opcode) & (!t_rob_head.crack0 | t_retire_two);
	     retire_two_valid <= t_retire_two & !t_rob_head.crack0;
   	     retire_pc <= t_rob_head.pc;
	     retire_two_pc <= t_rob_next_head.pc;
`ifdef VERILATOR
	     retire_insn <= r_rob_raw_insn[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	     retire_two_insn <= r_rob_raw_insn[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
`endif
	     retired_ret <= t_rob_head.is_ret && t_retire;
	     retired_call <= t_rob_head.is_call && t_retire;

	     retire_op <= t_rob_head.opcode;
	     retire_two_op <= t_rob_next_head.opcode;
	     
	     retired_rob_ptr_valid <= t_retire;
	     
	     retired_rob_ptr_two_valid <= t_retire_two;
	     retired_rob_ptr <= r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
	     retired_rob_ptr_two <= r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0];
   	  end
     end
`ifdef VERILATOR
   logic [63:0] last_retire_pc;
   always_ff@(posedge clk)
     begin
	if(retire_valid)
	  begin
	     last_retire_pc <= 64'(retire_pc);
	  end
     end
   always_ff@(negedge clk)
     begin
	localparam ZP = (64-`M_WIDTH);	
	
	/* sim-only "ran off into nowhere" guard, tuned for the Linux kernel (all
	 * kseg0 @ 0x88xxxxxx).  DISABLED: it false-trips on IRIX, which legitimately
	 * executes uncached in kseg1 -- its cache-init jumps to the kseg1 alias of its
	 * own text (e.g. `or v0,0x88011734,0xa0000000; jr v0` -> 0xa8011734) to size/
	 * flush the caches uncached.  The FPGA has no such guard anyway. */
	// if(retire_valid & retire_pc[63] & (retire_pc[31:0] > 32'h89000000)
	//    & ~((retire_pc[31:0] >= 32'hbfc00000) & (retire_pc[31:0] <= 32'hbfc0ffff)))
	//   begin
	//      $display("jumped into lala land at with pc %x at cycle %d, last retire pc %x", retire_pc, r_cycle, last_retire_pc);
	//      $stop();
	//   end
	
	

	record_alloc(t_rob_full ? 32'd1 : 32'd0,
		     t_alloc ? 32'd1 : 32'd0,
		     t_alloc_two ? 32'd1 : 32'd0,
		     t_dq_empty ? 32'd1 : 32'd0,
		     
		     t_uq_full ? 32'd1 : 32'd0,
		     t_uq_next_full ? 32'd1 : 32'd0,
		     
		     t_dq_empty ? 32'd0 : 32'd1,
		     !t_dq_next_empty && !t_dq_empty ? 32'd1 : 32'd0,
		     t_possible_to_alloc ? 32'd1 : 32'd0);
			    
   	if(t_retire)
   	  begin
`ifdef PIPETRACE
	     pt_retire({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]});
`endif
	     record_retirement({{ZP{1'b0}},t_rob_head.pc}, 
   			       t_rob_head.fetch_cycle,
   			       t_rob_head.alloc_cycle,
   			       t_rob_head.complete_cycle,
   			       r_cycle,
			       t_rob_head.faulted ? 32'd1 : 32'd0,
			       32'd0,
			       32'd0,
			       32'd0);
   	  end
   	if(t_retire_two)
   	  begin
`ifdef PIPETRACE
	     pt_retire({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]});
`endif
	     record_retirement({{ZP{1'b0}},t_rob_next_head.pc},
   			       t_rob_next_head.fetch_cycle,
   			       t_rob_next_head.alloc_cycle,
   			       t_rob_next_head.complete_cycle,
   			       r_cycle,
			       t_rob_next_head.faulted ? 32'd1 : 32'd0,
			       32'd0,
			       32'd0,
			       32'd0);	     
   	  end // if (t_retire_two)


	if(r_state == RAT && n_state == ACTIVE)
	  begin
	     record_restart(r_restart_cycles);
	  end
	if(r_state == DRAIN && n_state == RAT)
	  begin
	     record_ds_restart(r_restart_cycles);
	  end
	    
     end // always_ff@ (negedge clk)
`endif
   
   
//`define DEBUG
`ifdef VERILATOR
   logic [31:0] t_faults, t_branches;
   rob_entry_t t_dbg_rob;
   always_comb
     begin
	t_faults = 'd0;
	t_branches = 'd0;
	t_dbg_rob = '0;
	for(logic [`LG_ROB_ENTRIES:0] i = r_rob_head_ptr; i != (r_rob_tail_ptr); i=rob_ptr_inc(i, 2'd1))
	  begin
	     t_dbg_rob = i[0] ? rob_merge(r_mrob_odd[i[`LG_ROB_ENTRIES-1:1]], r_rob_odd[i[`LG_ROB_ENTRIES-1:1]]) :
		  rob_merge(r_mrob_even[i[`LG_ROB_ENTRIES-1:1]], r_rob_even[i[`LG_ROB_ENTRIES-1:1]]);
	     if(r_rob_complete[i[`LG_ROB_ENTRIES-1:0]]  && t_dbg_rob.faulted)
	       begin
		  t_faults = t_faults + 'd1;
	       end
	     if(t_dbg_rob.is_br && r_rob_complete[i[`LG_ROB_ENTRIES-1:0]])
	       begin
		  t_branches = t_branches + 'd1;
	       end
	  end
     end // always_comb
   
   always_ff@(negedge clk)
     begin
	record_faults(t_faults);
	record_branches(t_branches);
     end
`endif
   
//`define DUMP_ROB
`ifdef DUMP_ROB
   rob_entry_t t_dbg_dump;
   always_ff@(negedge clk)
     begin
 	if(r_cycle > 'd50)
	  begin
	     $display("cycle %d : oldp %b, state = %d, aluc  %b, memc %b,head_ptr %d, inflight %d, complete %b,  can_retire_rob_head %b, t_faulted_head_and_serializing_delay %b, head pc %x, empty %b, full %b", 
		      r_cycle,
		      r_oldest_first_pending,
		      r_state,
		      t_complete_valid_1,
		      core_mem_rsp_valid,
		      r_rob_head_ptr,
		      r_rob_inflight,
		      t_rob_head_complete && !t_rob_empty, 
		      t_can_retire_rob_head,
		      t_faulted_head_and_serializing_delay,
		      t_rob_head.pc,
		      t_rob_empty, 
		      t_rob_full);

	     for(logic [`LG_ROB_ENTRIES:0] i = r_rob_head_ptr; i != (r_rob_tail_ptr); i=rob_ptr_inc(i, 2'd1))
	       begin
		  t_dbg_dump = i[0] ? rob_merge(r_mrob_odd[i[`LG_ROB_ENTRIES-1:1]], r_rob_odd[i[`LG_ROB_ENTRIES-1:1]]) :
		  rob_merge(r_mrob_even[i[`LG_ROB_ENTRIES-1:1]], r_rob_even[i[`LG_ROB_ENTRIES-1:1]]);
		  $display("\trob entry %d, pc %x, complete %b, is br %b, faulted %b",
			   i[`LG_ROB_ENTRIES-1:0],
			   t_dbg_dump.pc,
			   r_rob_complete[i[`LG_ROB_ENTRIES-1:0]],
			   t_dbg_dump.is_br,
			   t_dbg_dump.faulted,
			   );
	       end
	  end
     end // always_ff@ (negedge clk)
`endif
   logic t_restart_complete;
   
   wire	w_rob_next_empty = (r_rob_next_head_ptr == r_rob_tail_ptr);
   assign w_rob_empty = (r_rob_head_ptr == r_rob_tail_ptr);

   assign w_rob_head_complete = r_rob_sd_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] &
	r_rob_ea_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] &
	r_rob_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
   
   assign w_rob_next_head_complete = r_rob_sd_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
	r_rob_ea_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
	r_rob_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
   
								      
   wire	w_can_retire = w_rob_empty ? 1'b0 : w_rob_head_complete;

   /* ---- the OEA (604e): committed supervisor state, interpret.cc state_t ----
    * MSR, SRR0/1, SPRG0-3, DAR, DSISR, SDR1, SR0-15, the BATs, HID0/1, PIR,
    * EAR, IABR, DABR, the PMU registers (storage only), TB and DEC.  The
    * P_MFOEA/P_MTOEA/P_RFI ops are serializing: alone in the machine, a read
    * sees the committed value (oea_rdata, by the id latched at allocation)
    * and a write lands when the op completes (WAIT_FOR_SERIALIZE_AND_RESTART,
    * as it restarts the front end), before anything younger decodes.  TB and
    * DEC count as the ISS's do, once per instruction retired and once per
    * exception taken, so mftb/mfdec (serializing: everything older counted)
    * read one tick ahead -- the ISS ticks before it executes.  So DEC and TB
    * writes land at retirement, where the tick is.  With TB_CYCLES (set by the
    * Kansas SoC, kansas rtl/soc.vh) they tick once per TB_DIV clock cycles instead: the
    * board's real time, which the checker takes from here. */
   localparam logic [31:0] MSR_SRR1_MASK = 32'h0000ff73;
   localparam logic [31:0] MSR_MTMSR_MASK = 32'h0005ff73;   /* | ILE | POW */
   localparam MSR_EE = 15;
   localparam MSR_PR = 14;
   localparam MSR_FP = 13;
   localparam MSR_ME = 12;
   localparam MSR_IP = 6;
   localparam MSR_ILE = 16;
   /* the PVR: a 604e (version 9, revision 2.2) or a 750 G3 (machine.vh PPC_750) */
`ifdef PPC_750
   localparam logic [31:0] PVR_CPU = 32'h00080202;
`else
   localparam logic [31:0] PVR_CPU = 32'h00090202;
`endif

   logic [31:0] r_msr, n_msr;
   logic [31:0] r_srr0, n_srr0, r_srr1, n_srr1;
   logic [31:0] r_dar, n_dar, r_dsisr, n_dsisr, r_sdr1, n_sdr1;
   logic [3:0][31:0] r_sprg, n_sprg;
   logic [15:0][31:0] r_sr, n_sr;
   logic [15:0][31:0] r_bat, n_bat;   /* IBAT0U, IBAT0L, ... IBAT3L, DBAT0U, ... DBAT3L */
   logic [7:0][31:0] r_oea_pmu, n_oea_pmu;
   logic [31:0] r_hid0, n_hid0, r_hid1, n_hid1, r_pir, n_pir, r_ear, n_ear;
   logic [31:0] r_iabr, n_iabr, r_dabr, n_dabr;
`ifdef PPC_750
   /* L2CR: L2IP (bit 31) is never stored, a global invalidate is done at once;
    * THRM1/2 read TIV (bit 1) set when V (bit 31) is, TIN (bit 0) clear */
   logic [31:0] r_l2cr, n_l2cr, r_ictc, n_ictc, r_thrm1, n_thrm1, r_thrm2, n_thrm2, r_thrm3, n_thrm3;
`endif
   logic [63:0] r_tb, n_tb;
   logic [31:0] r_dec, n_dec;
   logic 	r_dec_pending, n_dec_pending;
   /* the timebase prescaler (machine.vh TB_DIV): retirements + exceptions
    * since the last tick.  TB_DIV is 1 or >= 3, so a cycle's (at most three)
    * events tick at most once */
   localparam TB_DIV = `TB_DIV;
   logic [3:0] r_tb_pre, n_tb_pre;
   logic [3:0] t_tb_sum;
   logic 	t_tb_tick;
   /* an mfspr/mtspr's own tick (it retires alone, everything older has);
    * none with TB_CYCLES: a read sees the committed count */
`ifdef TB_CYCLES
   wire 	w_tb_own = 1'b0;
`else
   wire 	w_tb_own = (TB_DIV == 1) || (r_tb_pre == 4'(TB_DIV - 1));
`endif
   /* the serializing op's register id (uop.imm), latched as it allocates alone */
   logic [11:0] r_ser_id;
   always_ff@(posedge clk)
     begin
	if((r_state == ALLOC_FOR_SERIALIZE) && t_alloc)
	  begin
	     r_ser_id <= w_uop.imm[11:0];
	  end
     end

   /* the decrementer interrupt: requested when DEC[0] goes 0 -> 1, taken
    * (decode turns the next instruction into it) while MSR[EE].  The
    * external interrupt is taken the same way, and outranks it (604e). */
   wire w_dec_irq = oea & r_dec_pending & r_msr[MSR_EE];
   logic r_ext_irq;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_ext_irq <= 1'b0;
	  end
	else
	  begin
	     r_ext_irq <= ext_irq;
	  end
     end // always_ff
   wire w_ext_irq = oea & r_ext_irq & r_msr[MSR_EE];
   /* only at an instruction boundary: never into an lmw/stmw/string step
    * sequence under way (r_seq_k != 0), whose earlier steps may have retired */
   wire w_irq = (w_ext_irq | w_dec_irq) & (r_seq_k == 6'd0);

   /* P_MFOEA's value */
   logic [31:0] w_oea_rdata;
   wire [63:0] w_tb_next = r_tb + 64'(w_tb_own);
   always_comb
     begin
	w_oea_rdata = 32'd0;
	if(r_ser_id == `OEA_ID_MSR)
	  begin
	     w_oea_rdata = r_msr;
	  end
	else if(r_ser_id[11:10] == 2'b10)
	  begin
	     w_oea_rdata = r_sr[r_ser_id[3:0]];
	  end
	else if((r_ser_id >= 12'd528) && (r_ser_id <= 12'd543))
	  begin
	     w_oea_rdata = r_bat[r_ser_id[3:0]];
	  end
	else if((r_ser_id >= 12'd952) && (r_ser_id <= 12'd959))
	  begin
	     w_oea_rdata = r_oea_pmu[r_ser_id[2:0]];
	  end
	else if((r_ser_id >= 12'd272) && (r_ser_id <= 12'd275))
	  begin
	     w_oea_rdata = r_sprg[r_ser_id[1:0]];
	  end
	else
	  begin
	     case(r_ser_id)
	       12'd18: w_oea_rdata = r_dsisr;
	       12'd19: w_oea_rdata = r_dar;
	       12'd22: w_oea_rdata = r_dec - 32'(w_tb_own);
	       12'd25: w_oea_rdata = r_sdr1;
	       12'd26: w_oea_rdata = r_srr0;
	       12'd27: w_oea_rdata = r_srr1;
	       12'd268: w_oea_rdata = w_tb_next[31:0];
	       12'd269: w_oea_rdata = w_tb_next[63:32];
	       12'd282: w_oea_rdata = r_ear;
	       12'd287: w_oea_rdata = PVR_CPU;
`ifdef PPC_750
	       12'd1017: w_oea_rdata = r_l2cr;
	       12'd1019: w_oea_rdata = r_ictc;
	       12'd1020: w_oea_rdata = r_thrm1 | {1'b0, r_thrm1[0], 30'd0};
	       12'd1021: w_oea_rdata = r_thrm2 | {1'b0, r_thrm2[0], 30'd0};
	       12'd1022: w_oea_rdata = r_thrm3;
`endif
	       12'd1008: w_oea_rdata = r_hid0;
	       12'd1009: w_oea_rdata = r_hid1;
	       12'd1010: w_oea_rdata = r_iabr;
	       12'd1013: w_oea_rdata = r_dabr;
	       12'd1023: w_oea_rdata = r_pir;
	       default: w_oea_rdata = 32'd0;
	     endcase
	  end
     end // always_comb

   /* the exception the faulting ROB head takes (interpret.cc take_exc):
    * vector offset, SRR0, the SRR1 cause bits, and DAR/DSISR when it sets
    * them.  The alignment DSISR (lwarx/stwcx., and FP loads/stores not word
    * aligned) comes from the instruction word (decode_ppc.sv align_dsisr) */
   logic [11:0] w_exc_vec;
   logic [31:0] w_exc_srr0, w_exc_cause, w_exc_dsisr;
   logic 	w_exc_dar_v;
   /* a translation fault's cause bits (SRR1 for an ISI, DSISR for a DSI;
    * mmu_ppc.sv): no translation, protection, no-execute (N or G) */
   wire [31:0] 	w_xc_bits = (t_rob_head.mmu.ft == FT_INVALID) ? 32'h40000000 :
		(t_rob_head.mmu.ft == FT_PRIVILEGE) ? 32'h10000000 : 32'h08000000;
   always_comb
     begin
	w_exc_vec = 12'h700;
	w_exc_srr0 = t_rob_head.pc[31:0];
	w_exc_cause = 32'd0;
	w_exc_dsisr = 32'd0;
	w_exc_dar_v = 1'b0;
	if(t_rob_head.is_ii)
	  begin
	     case(t_rob_head.data[7:0])
	       `EXC_ISI:
		 begin
		    w_exc_vec = 12'h400;
		    w_exc_cause = w_xc_bits;
		 end
	       `EXC_ILLEGAL: w_exc_cause = 32'h00080000;
	       `EXC_PRIV: w_exc_cause = 32'h00040000;
	       `EXC_FPU: w_exc_vec = 12'h800;
	       `EXC_SC:
		 begin
		    w_exc_vec = 12'hc00;
		    w_exc_srr0 = t_rob_head.pc[31:0] + 32'd4;
		 end
	       `EXC_DEC: w_exc_vec = 12'h900;
	       `EXC_EXT: w_exc_vec = 12'h500;
	       default: w_exc_cause = 32'h00080000;
	     endcase
	  end
	else if(t_rob_head.trap)
	  begin
	     w_exc_cause = 32'h00020000;
	  end
	else if(t_rob_head.mmu.fault)
	  begin
	     /* DSI: DAR = the EA, DSISR = the cause and the store bit */
	     w_exc_vec = 12'h300;
	     w_exc_dar_v = 1'b1;
	     w_exc_dsisr = w_xc_bits | (t_rob_head.mmu.at[2] ? 32'h02000000 : 32'd0);
	  end
	else if(t_rob_head.is_bad_addr)
	  begin
	     w_exc_vec = 12'h600;
	     w_exc_dar_v = 1'b1;
	     w_exc_dsisr = {15'd0, t_rob_head.align_dsisr};
	  end
	else
	  begin
	     /* anything else (a bus error, ...) has no OEA meaning yet */
	     w_exc_cause = 32'h00080000;
	  end
     end // always_comb
   wire [31:0] w_exc_target = {r_msr[MSR_IP] ? 12'hfff : 12'h000, 8'd0, w_exc_vec};
   /* ARCH_FAULT with the OEA: the exception is taken (set in the FSM) */
   logic t_take_exc;
   /* WAIT_FOR_SERIALIZE_AND_RESTART: the serializing op at the head is done
    * and the front end restarts (set in the FSM) */
   logic t_ser_done;

   always_comb
     begin
	
	t_restart_complete = 1'b0;
	t_take_exc = 1'b0;
	t_ser_done = 1'b0;
	

	n_machine_clr = r_machine_clr;
	t_alloc = 1'b0;
	t_alloc_two = 1'b0;
	t_possible_to_alloc = 1'b0;
	n_oldest_first_pending = r_oldest_first_pending;
	
	t_retire = 1'b0;
	t_retire_two = 1'b0;
	core_fpf0_we = 1'b0;
	core_fpf1_we = 1'b0;
	core_fpf0 = '0;
	core_fpf1 = '0;
	t_rat_copy = 1'b0;
	t_clr_rob = 1'b0;
	t_clr_dq = 1'b0;
	n_state = r_state;
	n_restart_cycles = r_restart_cycles + 'd1;
	n_restart_pc = r_restart_pc;
	n_restart_src_pc = r_restart_src_pc;
	n_restart_src_is_indirect = r_restart_src_is_indirect;
	n_restart_why = r_restart_why;
	n_restart_head_ptr = r_restart_head_ptr;
	n_restart_valid = 1'b0;
	t_bump_rob_head = 1'b0;

	n_pending_fault = r_pending_fault;
	n_epc = r_epc;
	
	
	t_enough_iprfs = !((w_uop.dst_valid) && t_gpr_ffs_full) &&
			 !(w_uop.flags_dst_valid && (r_icc_prf_free == 'd0)) &&
			 !(w_uop.xdst_valid[`XCA] && w_x_none_free[`XCA]) &&
			 !(w_uop.xdst_valid[`XSO] && w_x_none_free[`XSO]);
	t_enough_fprfs = !((w_uop.fp_dst_valid) && (w_uop.is_mem ? t_fp_b1_full : t_fp_b0_full));


	t_enough_next_iprfs = !((w_uop2.dst_valid) && t_gpr_ffs2_full) &&
			      /* srcC GPR readers allocate alone (they borrow slot 2's RAT port) */
			      !w_uop_cd && !w_uop2_cd &&
			      /* a second icc writer needs a second free version */
			      !(w_uop2.flags_dst_valid && ((r_icc_prf_free == 'd0) ||
							   (w_uop.flags_dst_valid && !w_icc_two_free))) &&
			      /* and a second XER writer a second free entry */
			      !(w_uop2.xdst_valid[`XCA] && (w_x_none_free[`XCA] ||
							    (w_uop.xdst_valid[`XCA] && !w_x_two_free[`XCA]))) &&
			      !(w_uop2.xdst_valid[`XSO] && (w_x_none_free[`XSO] ||
							    (w_uop.xdst_valid[`XSO] && !w_x_two_free[`XSO])));
	/* one FP dst alloc per cycle: slot 1 FP-dst needs a free FP reg AND slot 0 not also FP-dst */
	t_enough_next_fprfs = !((w_uop2.fp_dst_valid) && ((w_uop2.is_mem ? t_fp_b1_full : t_fp_b0_full) || w_uop.fp_dst_valid));



	
	/* a direct b / ba (no link) is resolved by the front end (predecode 10,
	 * l1i.sv t_br_target): fold it, as r9999 folds J.  bl / bla write LR, so
	 * they still issue. */
	t_fold_uop = (w_uop.op == NOP |
		      w_uop.op == II |
		      ((w_uop.op == P_B) & !w_uop.dst_valid));

	t_fold_uop2 = (w_uop2.op == NOP |
		      w_uop2.op == II |
		      ((w_uop2.op == P_B) & !w_uop2.dst_valid));
	
	n_ds_done = r_ds_done;
	n_flush_req_l1d = 1'b0;
	n_flush_req_l1i = 1'b0;
	n_flush_line_req_l1i = 1'b0;
	n_flush_line_idx_l1i = r_flush_line_idx_l1i;
	n_flush_cl_req = 1'b0;
	n_flush_cl_addr = r_flush_cl_addr;
	n_flush_cl_inval = r_flush_cl_inval;
	n_flush_pg_req = 1'b0;
	n_got_break = r_got_break;
	n_pending_break = r_pending_break;
	n_pending_ud = r_pending_ud;
	n_pending_bad_addr = r_pending_bad_addr;
	n_got_ud = r_got_ud;
	n_got_bad_addr = r_got_bad_addr;
	n_got_restart_ack = r_got_restart_ack;
	n_ready_for_resume = 1'b0;
	n_l1i_flush_complete = r_l1i_flush_complete || l1i_flush_complete || l1i_flush_line_complete;
	n_l1d_flush_complete = r_l1d_flush_complete || l1d_flush_complete;
	n_l2_flush_complete = r_l2_flush_complete || l2_flush_complete;
	n_xflush_pend = r_xflush_pend | ext_flush_req;
	n_xflush_ppn = r_xflush_ppn;
	n_xflush_whole = r_xflush_whole;
	n_xflush_drop = r_xflush_drop;
	if(ext_flush_req & !r_xflush_pend)
	  begin
	     n_xflush_ppn = ext_flush_ppn;
	     n_xflush_whole = ext_flush_whole;
	     n_xflush_drop = ext_flush_drop;
	  end
	n_xflush_done = 1'b0;
	
	
	if(r_state == ACTIVE)
	  begin
	     n_got_restart_ack = 1'b0;
	  end
	else if(!r_got_restart_ack)
	  begin
	     n_got_restart_ack = restart_ack;
	  end	
	
	t_can_retire_rob_head = 1'b0;
	
	if(w_can_retire)
	  begin
	     t_can_retire_rob_head = w_step_ok & !w_rt_stall;
	  end

	if(t_complete_valid_1)
	  begin
	     n_pending_fault = r_pending_fault | t_complete_bundle_1.faulted;
	  end
	if(t_complete_valid_2)
	  begin
	     n_pending_fault = n_pending_fault | t_complete_bundle_2.faulted;
	  end

	t_arch_fault = t_rob_head.faulted & 
		       (t_rob_head.is_ii |
			t_rob_head.is_fpe |
			t_rob_head.is_bad_addr |
			t_rob_head.mmu.fault |
			t_rob_head.is_bus_err |
			t_rob_head.overflow | 
			t_rob_head.trap);
	
	
	unique case (r_state)
	  ACTIVE:
	    begin
	       if(t_can_retire_rob_head)
		 begin
		    //$display("t_rob_head.faulted = %b, pc =%x", 
		    //t_rob_head.faulted, t_rob_head.pc);
		    
		    if(t_rob_head.faulted)
		      begin
			 if(t_arch_fault)
			   begin
			      n_state = ARCH_FAULT;
			   end
			 else
			   begin
			      n_ds_done = 1'b1;
			      n_state = DRAIN;
			      n_restart_cycles = 'd1;
			      n_restart_valid = 1'b1;
			      n_restart_why = RST_WHY_MISPREDICT;
			      n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
			      t_bump_rob_head = 1'b1;			      
			   end // else: !if(t_rob_head.is_ii)
			 n_machine_clr = 1'b1;
			 /* a mispredicted branch: its resolved target (or pc + 4) */
			 n_restart_pc = t_rob_head.target_pc;
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_src_is_indirect = t_rob_head.is_indirect && !t_rob_head.is_ret;
		      end // if (t_rob_head.faulted)
		    else if(w_rp_head)
		      begin
			 /* a DMA snoop hit this load's line after it took its data and
			  * before an older load did (r_snp_replay): do not retire it, run
			  * it again */
			 n_ds_done = 1'b1;
			 n_state = DRAIN;
			 n_machine_clr = 1'b1;
			 n_restart_cycles = 'd1;
			 n_restart_valid = 1'b1;
			 n_restart_pc = t_rob_head.pc;
			 n_restart_why = RST_WHY_SNOOP_REPLAY;
			 n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_src_is_indirect = 1'b0;
		      end
		    else if(!t_dq_empty)
		      begin
			// if(t_faulted_head_and_serializing_delay)
			 //begin
			 //$display("situation where we need to allocate after fault due to serializing insn");
			 //end
			 
			 if(w_uop.serializing_op)
			   begin
			      if(/*r_inflight*/t_rob_empty)
				begin
				   n_state = ALLOC_FOR_SERIALIZE;
				end
			   end
			 else
			   begin
			      t_possible_to_alloc = !t_rob_full
						    && !t_uq_full
						    && !t_dq_empty;

			      t_alloc = !t_rob_full
					&& !t_uq_full
					&& !t_dq_empty
					&& t_enough_iprfs
					&& t_enough_fprfs
					&& !r_oldest_first_pending
					&& !r_pending_fault;


			      t_alloc_two = t_alloc
					    && (w_uop.is_br ? !w_uop2.is_br : 1'b1)   /* one branch per cycle */
					    && !w_uop.oldest_first
					    && !w_uop2.serializing_op
					    && !w_uop2.oldest_first
					    && !t_dq_next_empty
					    && !t_rob_next_full
					    && !t_uq_next_full
					    && t_enough_next_iprfs
					    && t_enough_next_fprfs
					    ;

			      //&& (w_uop2.op == NOP || w_uop2.op == J);
			   end // else: !if(w_uop.serializing_op && !t_dq_empty)
		      end // if (!t_dq_empty)
		    t_retire = t_rob_head_complete & !t_arch_fault & (t_rob_head.faulted | !w_rp_head);
`ifdef SINGLE_RETIRE
		    /* Bug-hunt knob: force single (in-order, one-per-cycle) retirement.
		     * Two purposes: it halves the retire-PC ring (one record per row,
		     * no slot-2 entry to miss), and it BISECTS the bug -- if
		     * __split_vma still reproduces with dual retire off, the entire
		     * dual-retire path is exonerated. */
		    t_retire_two = 1'b0;
`else
		    t_retire_two = !t_rob_next_empty
				   & !r_rp_head
				   & !r_rp_next
		    		   & !t_rob_head.faulted
		    		   & !t_rob_next_head.faulted 				    
		    		   & t_rob_head_complete
		    		   & t_rob_next_head_complete				    
				   /* one branch per cycle (the predictor/history update has one
				    * port), as rv64core: a correctly-predicted branch at the head now
				    * retires WITH its delay slot.  Mispredicted ones are faulted and
				    * already excluded above, which covers the restart / drain paths
				    * and a not-taken branch-likely. */
				   & (t_rob_head.is_br ? !t_rob_next_head.is_br : 1'b1)
				   & !t_rob_head.crack0   /* somerset: uop0 of a cracked instruction retires alone (an update pair: below) */
				   & !t_rob_next_head.crack0
				   & !t_rob_next_head.is_ret
				   & !t_rob_next_head.is_call
				   & ~single_step;
`endif
		    /* an update pair retires both uops in one cycle or neither: the
		     * add alone would leave the load at the head, where a snoop mark
		     * read a cycle late replays it at the shared pc and runs the add
		     * twice */
		    if(t_upd_pair)
		      begin
			 t_retire_two = t_retire & !t_rob_head.faulted;
		      end
		    /* FP ops retiring this cycle: their FPSCR effects, in order
		     * (exec.sv; the serializing FP ops wrote theirs in place) */
		    if(t_retire & t_rob_head.fp_set_flags)
		      begin
			 core_fpf0_we = 1'b1;
			 core_fpf0 = r_fp_flags[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
		      end
		    if(t_retire_two & t_rob_next_head.fp_set_flags)
		      begin
			 core_fpf1_we = 1'b1;
			 core_fpf1 = r_fp_flags[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
		      end
		 end // if (t_can_retire_rob_head)
	       else if(!t_dq_empty)
		 begin
		    if(w_uop.serializing_op && t_rob_empty)
		      begin
			 n_state =  ALLOC_FOR_SERIALIZE;
		      end // if (w_uop.serializing_op)
		    else if(!w_uop.serializing_op)
		      begin
			 t_possible_to_alloc = !t_rob_full
					       && !t_uq_full
					       && !t_dq_empty;
			 
			 t_alloc = !t_rob_full
				   && !w_uop.serializing_op
				   && !t_uq_full
				   && !t_dq_empty
				   && t_enough_iprfs
				   && t_enough_fprfs
				   && !r_oldest_first_pending
				   && !r_pending_fault;


			 t_alloc_two = t_alloc
				       && (w_uop.is_br ? !w_uop2.is_br : 1'b1)   /* one branch per cycle */
				       && !w_uop.oldest_first
				       && !w_uop2.serializing_op
				       && !w_uop2.oldest_first
				       && !t_dq_next_empty
				       && !t_rob_next_full
				       && !t_uq_next_full
				       && t_enough_next_iprfs
				       && t_enough_next_fprfs
				       ;

		      end
		 end
	    end // case: ACTIVE
	  DRAIN:	    
	    begin
	       /* restart once non-memory ops have drained; dead memory ops are left in
		* flight and their responses dropped by color (was: r_rob_inflight == 0
		* && memq_empty, i.e. wait out every wrong-path miss) */
	       if(((r_rob_inflight & ~r_rob_is_mem) == 'd0) && !w_next_color_busy && t_divide_ready && w_drain_min_ok)
		 begin
		    //$display("%d : wait for drain and memq_empty  took  %d cycles",r_cycle, r_restart_cycles);		    
		    n_state = RAT;
`ifdef REPORT_FAULTS		    
		    $display(">>> restarting after fault at cycle %d", r_cycle);
`endif
		 end // if (r_rob_inflight == 'd0 && memq_empty)


	    end // case: DRAIN
	  RAT:
	    begin
	       t_rat_copy = 1'b1;
	       t_clr_rob = 1'b1;
	       t_clr_dq = 1'b1;
	       n_machine_clr = 1'b0;
	       
	       if(n_got_restart_ack)
		 begin
		    n_state = ACTIVE;
		    n_pending_fault = 1'b0;
		    n_ds_done = 1'b0;
		    t_restart_complete = 1'b1;
		 end
	    end
	  ALLOC_FOR_SERIALIZE:
	    begin
	       /* check the non-integer free lists too -- find_lowest_set_bit hands
		* out index 0 on an empty bank, i.e. physreg 0. */
	       t_alloc = !t_rob_full && !t_uq_full
			 && !t_dq_empty
			 && t_enough_iprfs
			 && t_enough_fprfs;
	       n_state = t_alloc ? WAIT_FOR_SERIALIZE_AND_RESTART : ALLOC_FOR_SERIALIZE;
	    end
	  WAIT_FOR_SERIALIZE_AND_RESTART:
	    begin
	       /* a SPARC flush makes earlier stores visible to instruction fetch: its
		* L1I line invalidate (and the refetch, whose fill probes the L1D)
		* waits for every older store to be written into the L1D -- an LSU
		* store slot frees only when the l1d has written it (st_done) */
	       if(t_rob_head_complete && !((t_rob_head.opcode == S_FLUSH) && w_lsu_st_pending))
		 begin
		    if(t_rob_head.is_cache | is_xflush(t_rob_head.opcode))
		      begin
`ifdef IRIX_CACHE_TRACE
			 $display("[cache] pc=%x act=%0d EA=%x",
				  t_rob_head.pc[31:0], t_rob_head.cache_act,
				  t_rob_head.data[31:0] & 32'h1fffffff);
`endif
			 /* CACHE op: D-side does a surgical per-line writeback of the
			  * addressed line to L2 (flush_cl at EA = rob.data); I-side
			  * invalidates the addressed L1I set (flush_line). Fake
			  * the completes of the caches we don't touch so CACHE_FLUSH's
			  * uniform all-three wait still fires. Restart afterward to
			  * refetch (mandatory once L1I is gone; harmless for D). */
			 if(t_rob_head.opcode == XFLUSH)
			   begin
			      /* injected whole-cache ext_flush: the whole L1D, and the
			       * sequencer chains the L2. */
			      n_flush_req_l1d = 1'b1;
			      n_l1i_flush_complete = 1'b1;          /* not flushing L1I */
			   end
			 else if(is_xflush(t_rob_head.opcode))
			   begin
			      /* injected page op (XPG_WBINV / XPG_INV) on the page latched with
			       * the request (one pending at a time).  The L1D walks the page line
			       * by line and carries each line to the L2 itself, so no L2 flush. */
			      n_flush_pg_req = 1'b1;
			      n_flush_cl_addr = w_xflush_addr;
			      n_flush_cl_inval = (t_rob_head.opcode == XPG_INV);
			      n_l1i_flush_complete = 1'b1;          /* not flushing L1I */
			      n_l2_flush_complete  = 1'b1;          /* the page walk covers the L2 */
			   end
			 else if((t_rob_head.cache_act == CA_D_LINE_WB) || (t_rob_head.cache_act == CA_D_LINE_INV))
			   begin
			      n_flush_cl_req  = 1'b1;
			      /* EA = base+offset, masked to a physical address (kseg0/kseg1
			       * unmapped: PA = VA & 0x1fffffff) so L1D can tag-match it and
			       * the L2 drop targets the right line. */
			      n_flush_cl_addr = t_rob_head.data[`M_WIDTH-1:0] & 32'h1fffffff;
			      n_flush_cl_inval = (t_rob_head.cache_act == CA_D_LINE_INV); /* drop, no WB */
			      n_l1i_flush_complete = 1'b1;          /* not flushing L1I */
			      n_l2_flush_complete  = 1'b1;          /* flush_cl bypasses the L2 flush */
			   end
			 else
			   begin
			      /* I-side op (Index/Hit Invalidate_I, Fill_I, Index tag ops, and
			       * the secondary-I ops r9999 routes here): invalidate the one L1I
			       * set the EA indexes, both ways -- a superset of what each op
			       * needs.  Was a whole-L1I flush per op: IRIX's
			       * __cache_wb_inval runs one op per 16B over a whole DMA buffer
			       * (userdma -> _bclean_caches), ~29% of all cycles under Doom. */
			      n_flush_line_req_l1i = 1'b1;
			      n_flush_line_idx_l1i = t_rob_head.data[`LG_L1D_CL_LEN+`LG_L1I_NUM_SETS-1:`LG_L1D_CL_LEN];
			      n_l1d_flush_complete = 1'b1;          /* not flushing L1D */
			      n_l2_flush_complete  = 1'b1;          /* no L2 work for an L1I line */
			   end
			 n_state = CACHE_FLUSH;
		      end
		    else
		      begin
			 t_clr_dq = 1'b1;
			 /* somerset: no serializing op branches, so the next pc (a
			  * multiply or divide completes with no target); rfi: SRR0 */
			 n_restart_pc = (t_rob_head.opcode == P_RFI) ? {r_srr0[31:2], 2'b00} : (t_rob_head.pc + 'd4);
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_why = RST_WHY_SERIALIZE;
			 n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
			 n_restart_src_is_indirect = 1'b0;
			 n_restart_valid = 1'b1;
			 n_pending_fault = 1'b0;
			 if(n_got_restart_ack)
			   begin
			      /* restart debug removed */
			      t_ser_done = 1'b1;
			      n_state = ACTIVE;
			      /* a serializing FP op's FPSCR effect (an FP record form) */
			      if(t_rob_head.fp_set_flags)
				begin
				   core_fpf0_we = 1'b1;
				   core_fpf0 = r_fp_flags[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
				end
			   end
		      end
		 end
	    end
	  CACHE_FLUSH:
	    begin
	       /* hold until L1I, L1D and L2 flushes have all completed, then
		* restart at the CACHE op's sequential target (refetch the I-stream
		* now that L1I is empty). Mirrors WAIT_FOR_SERIALIZE_AND_RESTART.
		* NB: keep the latched completes asserted until the restart is
		* acked -- clearing them early drops the condition before the ack
		* and deadlocks. */
	       if(n_l1i_flush_complete && n_l1d_flush_complete && n_l2_flush_complete)
		 begin
		    t_clr_dq = 1'b1;
		    /* an injected ext_flush replaced the instruction at .pc: re-run it */
		    n_restart_pc = is_xflush(t_rob_head.opcode) ? t_rob_head.pc : t_rob_head.target_pc;
		    n_restart_src_pc = t_rob_head.pc;
		    n_restart_why = RST_WHY_CACHE_FLUSH;
		    n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    n_pending_fault = 1'b0;
		    if(n_got_restart_ack)
		      begin
			 n_l1i_flush_complete = 1'b0;
			 n_l1d_flush_complete = 1'b0;
			 n_l2_flush_complete = 1'b0;
			 if(is_xflush(t_rob_head.opcode))
			   begin
			      n_xflush_pend = 1'b0;
			      n_xflush_done = 1'b1;
			   end
			 n_state = ACTIVE;
		      end
		 end
	    end
	  FLUSH_FOR_HALT:
	    begin
	       //$display("%d : %b %b %b", r_cycle, n_l1i_flush_complete, n_l1d_flush_complete, n_l2_flush_complete);
	       if(n_l1i_flush_complete && n_l1d_flush_complete && n_l2_flush_complete)
		 begin
		    n_state = HALT;
		    n_got_break = r_pending_break;
		    n_got_bad_addr = r_pending_bad_addr;
		    n_got_ud = r_pending_ud;
		    n_pending_break = 1'b0;
		    n_pending_ud = 1'b0;
		    n_pending_bad_addr = 1'b0;
		    n_ready_for_resume = 1'b1;		    		    
		    n_l1i_flush_complete = 1'b0;
		    n_l1d_flush_complete = 1'b0;
		    n_l2_flush_complete = 1'b0;
		 end	       
	    end
	  HALT:
	    begin
	       if(resume)
		 begin
		    n_restart_pc = resume_pc;
		    n_restart_src_pc = t_rob_head.pc;
		    n_restart_why = RST_WHY_RESUME;
		    n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    /* through DRAIN and RAT, as a mispredict restart: a halt after a
		     * fault (ARCH_FAULT) leaves the younger ROB entries, their
		     * renames, their queued uops and machine_clr behind, and the
		     * testbench's --user syscall emulation resumes from it (at
		     * reset all of it is clean) */
		    n_ds_done = 1'b1;
		    n_machine_clr = 1'b1;
		    n_restart_cycles = 'd1;
		    n_state = DRAIN;
		    n_got_break = 1'b0;
		    n_got_ud = 1'b0;
		    t_clr_dq = 1'b1;			    
		 end
	       else
		 begin
		    n_ready_for_resume = 1'b1;		    
		 end
	    end // case: HALT
	  HALT_WAIT_FOR_RESTART:
	    begin
	       n_pending_fault = 1'b0;
	       if(n_got_restart_ack)
		 begin
		    n_state = ACTIVE;
		 end
	    end
	  ARCH_FAULT:
	    begin
	       /* a fault at the ROB head: the faulting instruction does not retire.
		* With the OEA it takes its exception; without, error mode, which
		* halts.  Write the dirty L1D (the L2 chains its own flush, as for XFLUSH)
		* back before halting, so memory holds the final state; the L1I
		* holds nothing dirty */
	       n_epc = t_rob_head.pc;
	       t_bump_rob_head = 1'b1;
	       /* somerset: an FP op the RTL does not implement (a denormal, an enabled
		* exception's special result) halts, as the ISS does */
	       if(oea && !t_rob_head.is_fpe)
		 begin
		    /* --system: the exception (the OEA block moves the state);
		     * restart at its vector, through DRAIN and RAT as a
		     * mispredict */
		    t_take_exc = 1'b1;
		    n_restart_pc = w_exc_target;
		    n_restart_src_pc = t_rob_head.pc;
		    n_restart_why = RST_WHY_EXCEPTION;
		    n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    n_ds_done = 1'b1;
		    n_machine_clr = 1'b1;
		    n_restart_cycles = 'd1;
		    t_clr_dq = 1'b1;
		    n_state = DRAIN;
		 end
	       else
		 begin
		    n_pending_break = 1'b1;
		    n_flush_req_l1d = !halt_no_flush;
		    n_l1i_flush_complete = 1'b1;
		    if(halt_no_flush)
		      begin
			 n_l1d_flush_complete = 1'b1;
			 n_l2_flush_complete = 1'b1;
		      end
		    n_state = FLUSH_FOR_HALT;
		 end
	    end
	  DEAD:
	    begin
	       n_state = DEAD;
	    end
	  default:
	    begin
	    end
	endcase // unique case (r_state)

	if(t_clr_rob)
	  n_oldest_first_pending = 1'b0;
	else if((t_retire && t_rob_head.oldest_first) ||
		(t_retire_two && t_rob_next_head.oldest_first))
	  n_oldest_first_pending = 1'b0;
	else if(t_alloc && w_uop.oldest_first)
	  n_oldest_first_pending = 1'b1;

     end // always_comb
   
      
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rob_head_ptr <= 'd0;
	     r_rob_tail_ptr <= 'd0;
	     r_rob_next_head_ptr <= 'd1;
	     r_rob_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_rob_head_ptr <= n_rob_head_ptr;
	     r_rob_tail_ptr <= n_rob_tail_ptr;
	     r_rob_next_head_ptr <= n_rob_next_head_ptr;
	     r_rob_next_tail_ptr <= n_rob_next_tail_ptr;
	  end
     end // always_ff@ (posedge clk)



   always_ff@(posedge clk)
     begin
	/* XER's files start in entry 0 */
	for(integer x = 0; x < 2; x = x + 1)
	  begin
	     if(reset)
	       begin
		  r_x_alloc_rat[x] <= 'd0;
		  r_x_retire_rat[x] <= 'd0;
	       end
	     else
	       begin
		  r_x_alloc_rat[x] <= t_rat_copy ? r_x_retire_rat[x] : n_x_alloc_rat[x];
		  r_x_retire_rat[x] <= n_x_retire_rat[x];
	       end
	  end
	/* flag register k starts in version k */
	for(integer k = 0; k < N_FLAG_REGS; k = k + 1)
	  begin
	     if(reset)
	       begin
		  r_icc_alloc_rat[k] <= k[`LG_ICC_PRF_ENTRIES-1:0];
		  r_icc_retire_rat[k] <= k[`LG_ICC_PRF_ENTRIES-1:0];
	       end
	     else
	       begin
		  r_icc_alloc_rat[k] <= t_rat_copy ? r_icc_retire_rat[k] : n_icc_alloc_rat[k];
		  r_icc_retire_rat[k] <= n_icc_retire_rat[k];
	       end
	  end
     end // always_ff@ (posedge clk)

   /* per entry; reset is the identity map (arch i -> physreg i, as r9999):
    * arch 0 is the zero register on the never-written physreg 0, and the
    * free lists (int_fl SKIP) leave physregs 1..N_INT_ARCH-1 out */
   generate
      for(genvar i = 0; i < N_INT_ARCH; i = i + 1)
	begin : int_rat
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alloc_rat[i] <= `LG_PRF_ENTRIES'(i);
		     r_retire_rat[i] <= `LG_PRF_ENTRIES'(i);
		  end
		else
		  begin
		     r_alloc_rat[i] <= t_rat_copy ? r_retire_rat[i] : n_alloc_rat[i];
		     r_retire_rat[i] <= n_retire_rat[i];
		  end
	     end // always_ff@ (posedge clk)
	end // block: int_rat
   endgenerate

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(logic [`LG_PRF_ENTRIES-1:0] i_rat = 'd0; i_rat < 'd32; i_rat = i_rat + 'd1)
	       begin
		  /* somerset: 32 FPRs, FPR n on physical n */
		  r_fp_alloc_rat[i_rat[4:0]] <= i_rat;
		  r_fp_retire_rat[i_rat[4:0]] <= i_rat;
	       end
	  end
	else
	  begin
	     r_fp_alloc_rat <= t_rat_copy ? r_fp_retire_rat : n_fp_alloc_rat;
	     r_fp_retire_rat <= n_fp_retire_rat;
	  end
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset)
	  begin
	     for(integer i = 0; i < 32; i = i + 1)
	       begin
		  if(n_fp_retire_rat[i] != r_fp_retire_rat[i])
		    begin
		       fp_rrat_wr(i, 32'(n_fp_retire_rat[i]));
		    end
	       end
	     /* somerset: the flag registers' committed versions (top.cc mirror) */
	     for(integer i = 0; i < N_FLAG_REGS; i = i + 1)
	       begin
		  if(n_icc_retire_rat[i] != r_icc_retire_rat[i])
		    begin
		       flag_rrat_wr(i, 32'(n_icc_retire_rat[i]));
		    end
	       end
	     for(integer x = 0; x < 2; x = x + 1)
	       begin
		  if(n_x_retire_rat[x] != r_x_retire_rat[x])
		    begin
		       xer_rrat_wr(x, 32'(n_x_retire_rat[x]));
		    end
	       end
	  end
     end // always_ff@ (posedge clk)
`endif

   // always_ff@(negedge clk)
   //   begin
   // 	if(t_alloc) $display("alloc1 %x at cycle %d of type %d, monitor=%b", w_uop.pc, r_cycle, w_uop.op, w_uop.op == MONITOR);
   // 	if(t_alloc_two) $display("alloc2 %x at cycle %d of type %d, monitor=%b", w_uop2.pc, r_cycle, w_uop2.op, w_uop2.op == MONITOR);
   //   end
   // 	if(n_state == ACTIVE && r_state == RAT)
   // 	  begin
   // 	     $display("RESTART COMPLETE at cycle %d", r_cycle);
   // 	  end
   // 	if(w_uop.pc == 'h20d2c && w_uop.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x SLL with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop.pc, w_uop.srcA, t_alloc_uop.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(w_uop2.pc == 'h20d2c && w_uop2.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x SLL with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop2.pc, w_uop2.srcA, t_alloc_uop2.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(w_uop.pc == 'h20d28 && w_uop.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x dst %d with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop.pc, t_alloc_uop.dst, w_uop.srcA, t_alloc_uop.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(w_uop2.pc == 'h20d28 && w_uop2.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x dst %d with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop2.pc, t_alloc_uop2.dst, w_uop2.srcA, t_alloc_uop2.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
	
   //   end

   
   always_comb
     begin
	n_alloc_rat = r_alloc_rat;
	t_rat_wr1 = 1'b0;
	n_icc_alloc_rat = r_icc_alloc_rat;
	n_x_alloc_rat = r_x_alloc_rat;
	n_fp_alloc_rat = r_fp_alloc_rat;
	
	t_alloc_uop = w_uop;
	t_alloc_uop2 = w_uop2;
	/* XER's files: the youngest entry (slot 1 bypasses slot 0's write) */
	for(integer x = 0; x < 2; x = x + 1)
	  begin
	     t_alloc_uop.xsrc[x] = r_x_alloc_rat[x];
	     t_alloc_uop2.xsrc[x] = w_uop.xdst_valid[x] ? w_x_entry[x] : r_x_alloc_rat[x];
	  end
`ifdef VERILATOR
	t_alloc_uop.clear_id = r_clear_cnt;
	t_alloc_uop2.clear_id = r_clear_cnt;
`endif
	
	if(w_uop.srcA_valid)
	  begin
	     t_alloc_uop.srcA = w_rat_rd0;
	  end
	if(w_uop.srcB_valid)
	  begin
	     t_alloc_uop.srcB = w_rat_rd1;
	  end
	/* FP sources: looked up in the FP RAT (mutually exclusive with the int valids above) */
	if(w_uop.fp_srcA_valid)
	  t_alloc_uop.srcA = r_fp_alloc_rat[w_uop.srcA[4:0]];
	if(w_uop.fp_srcB_valid)
	  t_alloc_uop.srcB = r_fp_alloc_rat[w_uop.srcB[4:0]];
	/* an icc reader takes the youngest icc version (srcC carries nothing) */
	if(w_uop.flags_src_valid)
	  begin
	     t_alloc_uop.icc_src = r_icc_alloc_rat[w_uop.fsrc[2:0]];
	     t_alloc_uop.srcC_valid = 1'b0;
	  end
	else if(w_uop.srcC_valid)
	  begin
	     t_alloc_uop.srcC = w_rat_rd2;   /* slot 2's port (allocates alone) */
	  end
	if(w_uop.fp_srcC_valid)
	  t_alloc_uop.srcC = r_fp_alloc_rat[w_uop.srcC[4:0]];

	//2nd uop begins here
	if(w_uop2.srcA_valid)
	  begin
	     t_alloc_uop2.srcA = (w_uop.dst_valid && (w_uop.dst != 'd0) && (w_uop2.srcA == w_uop.dst)) ?
				 n_prf_entry : w_rat_rd2;
	  end
	if(w_uop2.srcB_valid )
	  begin
	     t_alloc_uop2.srcB = (w_uop.dst_valid && (w_uop.dst != 'd0) && (w_uop2.srcB == w_uop.dst)) ?
				 n_prf_entry : w_rat_rd3;
	  end
	/* FP sources for slot 1, with bypass from a slot-0 FP dst */
	if(w_uop2.fp_srcA_valid)
	  t_alloc_uop2.srcA = (w_uop.fp_dst_valid && (w_uop2.srcA[4:0] == w_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[w_uop2.srcA[4:0]];
	if(w_uop2.fp_srcB_valid)
	  t_alloc_uop2.srcB = (w_uop.fp_dst_valid && (w_uop2.srcB[4:0] == w_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[w_uop2.srcB[4:0]];
	/* slot 2 never renames srcC from the GPRs: such a uop allocates alone,
	 * from slot 1 */
	if(w_uop2.flags_src_valid)
	  begin
	     t_alloc_uop2.icc_src = (w_uop.flags_dst_valid && (w_uop.fdst == w_uop2.fsrc)) ? w_icc_entry :
				    r_icc_alloc_rat[w_uop2.fsrc[2:0]];
	     t_alloc_uop2.srcC_valid = 1'b0;
	  end

	if(w_uop2.fp_srcC_valid)
	  t_alloc_uop2.srcC = (w_uop.fp_dst_valid && (w_uop2.srcC[4:0] == w_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[w_uop2.srcC[4:0]];
	

	if(t_alloc)
	  begin
	     if(w_uop.dst_valid)
	       begin
		  /* a write to %g0 (cmp) gets a register but leaves %g0 mapped to p0 */
		  if(w_uop.dst != 'd0)
		    begin
		       n_alloc_rat[arch_idx(w_uop.dst)] = n_prf_entry;
		    end
		  for(integer x = 0; x < 2; x = x + 1)
		    begin
		       if(w_uop.xdst_valid[x])
			 begin
			    n_x_alloc_rat[x] = w_x_entry[x];
			    t_alloc_uop.xdst[x] = w_x_entry[x];
			 end
		    end
		  t_alloc_uop.dst = n_prf_entry;
	       end
	     else if(w_uop.fp_dst_valid)
	       begin
		  n_fp_alloc_rat[w_uop.dst[4:0]] = n_fp_prf_entry;
		  t_alloc_uop.dst = n_fp_prf_entry;
	       end
	     /* a flag writer: an integer op (with a dst) or fcmp (without) */
	     if(w_uop.flags_dst_valid)
	       begin
		  n_icc_alloc_rat[w_uop.fdst[2:0]] = w_icc_entry;
		  t_alloc_uop.icc_dst = w_icc_entry;
	       end

	     t_alloc_uop.rob_ptr = r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end // if (t_alloc)

	if(t_alloc_two)
	  begin
	     if(w_uop2.dst_valid)
	       begin
		  if(w_uop2.dst != 'd0)
		    begin
		       t_rat_wr1 = 1'b1;
		    end
		  for(integer x = 0; x < 2; x = x + 1)
		    begin
		       if(w_uop2.xdst_valid[x])
			 begin
			    n_x_alloc_rat[x] = w_x_entry2[x];
			    t_alloc_uop2.xdst[x] = w_x_entry2[x];
			 end
		    end
		  t_alloc_uop2.dst = n_prf_entry2;
	       end
	     else if(w_uop2.fp_dst_valid)
	       begin
		  n_fp_alloc_rat[w_uop2.dst[4:0]] = n_fp_prf_entry;
		  t_alloc_uop2.dst = n_fp_prf_entry;
	       end
	     if(w_uop2.flags_dst_valid)
	       begin
		  n_icc_alloc_rat[w_uop2.fdst[2:0]] = w_icc_entry2;
		  t_alloc_uop2.icc_dst = w_icc_entry2;
	       end
	     t_alloc_uop2.rob_ptr = r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end
	/* w_rat_op1 is the same select as the displaced-mapping read */
	if(t_rat_wr1)
	  begin
	     n_alloc_rat[w_rat_op1] = n_prf_entry2;
	  end
	
     end // always_comb


   //always_ff@(negedge clk)
   //begin
   //$display("r_cycle %d : $v1 -> %d", r_cycle, n_alloc_rat[arch_idx('d3)]);
   //end
  
   always_comb
     begin
	n_retire_rat = r_retire_rat;
	t_rrat_wr0 = 1'b0;
	t_rrat_idx0 = 'd0;
	t_rrat_val0 = 'd0;
	t_rrat_wr1 = 1'b0;
	t_rrat_idx1 = 'd0;
	t_rrat_val1 = 'd0;
	n_icc_retire_rat = r_icc_retire_rat;
	n_x_retire_rat = r_x_retire_rat;
	n_fp_retire_rat = r_fp_retire_rat;
	
	
	
	t_free_fp_reg = 1'b0;
	t_free_fp_reg_ptr = 'd0;
	t_free_fp_reg_two = 1'b0;
	t_free_fp_reg_two_ptr = 'd0;

	n_retire_fp_prf_free = r_retire_fp_prf_free;
	
	n_branch_pc = {{HI_EBITS{1'b0}}, 32'd0};
	n_branch_target = 'd0;
	n_branch_is_indirect = 1'b0;
	n_took_branch = 1'b0;
	n_branch_valid = 1'b0;
	n_branch_fault = 1'b0;
	n_branch_bpu_idx = 'd0;
	
	if(t_retire)
	  begin
	     /* the integer and icc free lists are updated below (w_ret0 / w_ret1) */
	     if(t_rob_head.valid_dst)
	       begin
		  if(t_rob_head.ldst != 'd0)
		    begin
		       t_rrat_wr0 = 1'b1;
		       t_rrat_idx0 = arch_idx(t_rob_head.ldst);
		       t_rrat_val0 = t_rob_head.pdst;
		    end
		  for(integer x = 0; x < 2; x = x + 1)
		    begin
		       if(t_rob_head.xdst_valid[x])
			 begin
			    n_x_retire_rat[x] = t_rob_head.xpdst[x];
			 end
		    end
	       end
	     else if(t_rob_head.valid_fp_dst)
	       begin
		  t_free_fp_reg = 1'b1;
		  t_free_fp_reg_ptr = t_rob_head.old_pdst;
		  n_fp_retire_rat[t_rob_head.ldst[4:0]] = t_rob_head.pdst;
		  n_retire_fp_prf_free[t_rob_head.pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
		  n_retire_fp_prf_free[t_rob_head.old_pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	       end

	     if(t_retire_two && t_rob_next_head.valid_dst)
	       begin
		  if(t_rob_next_head.ldst != 'd0)
		    begin
		       t_rrat_wr1 = 1'b1;
		       t_rrat_idx1 = arch_idx(t_rob_next_head.ldst);
		       t_rrat_val1 = t_rob_next_head.pdst;
		    end
		  for(integer x = 0; x < 2; x = x + 1)
		    begin
		       if(t_rob_next_head.xdst_valid[x])
			 begin
			    n_x_retire_rat[x] = t_rob_next_head.xpdst[x];
			 end
		    end
	       end
	     else if(t_retire_two && t_rob_next_head.valid_fp_dst)
	       begin
		  t_free_fp_reg_two = 1'b1;
		  t_free_fp_reg_two_ptr = t_rob_next_head.old_pdst;
		  n_fp_retire_rat[t_rob_next_head.ldst[4:0]] = t_rob_next_head.pdst;
		  n_retire_fp_prf_free[t_rob_next_head.pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
		  n_retire_fp_prf_free[t_rob_next_head.old_pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	       end
	     /* the flag writers (an integer op, or fcmp with no dst), in order */
	     if(t_rob_head.valid_flags_dst)
	       begin
		  n_icc_retire_rat[t_rob_head.fdst[2:0]] = t_rob_head.icc_pdst;
	       end
	     if(t_retire_two && t_rob_next_head.valid_flags_dst)
	       begin
		  n_icc_retire_rat[t_rob_next_head.fdst[2:0]] = t_rob_next_head.icc_pdst;
	       end

	     /* train on whichever retiring slot holds the branch: with a branch and its
	      * delay slot retiring together the branch is in the HEAD slot (at most one
	      * branch retires per cycle -- see t_retire_two) */
	     n_branch_pc = t_next_head_br ? t_rob_next_head.pc : t_rob_head.pc;
	     n_branch_target = t_next_head_br ? t_rob_next_head.target_pc : t_rob_head.target_pc;
	     n_branch_is_indirect = t_next_head_br ? (t_rob_next_head.is_indirect && !t_rob_next_head.is_ret) :
				    (t_rob_head.is_indirect && !t_rob_head.is_ret);
	     n_took_branch = t_next_head_br ? t_rob_next_head.take_br : t_rob_head.take_br;
	     n_branch_valid = t_next_head_br ? t_rob_next_head.is_br :  t_rob_head.is_br;
	     n_branch_fault = t_rob_head.faulted;
	     n_branch_bpu_idx = t_next_head_br ? t_rob_next_head.bpu_idx : t_rob_head.bpu_idx;
	  end // if (t_retire)
	if(t_rrat_wr0)
	  begin
	     n_retire_rat[t_rrat_idx0] = t_rrat_val0;
	  end
	if(t_rrat_wr1)
	  begin
	     n_retire_rat[t_rrat_idx1] = t_rrat_val1;
	  end
	
     end // always_comb
   
   
   always_comb
     begin
	t_rob_tail.faulted  = 1'b0;
	t_rob_tail.valid_dst  = 1'b0;
	t_rob_tail.valid_fp_dst = 1'b0;
	t_rob_tail.ldst  = 'd0;
	t_rob_tail.pdst  = 'd0;
	t_rob_tail.old_pdst  = 'd0;
	t_rob_tail.valid_flags_dst = 1'b0;
	t_rob_tail.icc_pdst = 'd0;
	t_rob_tail.old_icc_pdst = 'd0;
	t_rob_tail.xdst_valid = 2'd0;
	t_rob_tail.xpdst = '0;
	t_rob_tail.old_xpdst = '0;
	t_rob_tail.fdst = w_uop.fdst;
	t_rob_tail.crack0 = w_uop.crack0;
	/* renamed srcA + its arch name, for the retire trace's rename self-check */
	t_rob_tail.srcA_ptr  = t_alloc_uop.srcA;
	t_rob_tail.srcA_arch = w_uop.srcA;
	t_rob_tail.post_restart = r_post_restart_arm;
	t_rob_tail.pc = t_alloc_uop.pc;
	/* default to sequential next-PC so a serializing op restarts at pc+4;
	 * branches overwrite this with the resolved target at completion (~1963). */
	t_rob_tail.target_pc = ((t_alloc_uop.op == P_B) & !t_alloc_uop.dst_valid) ? t_alloc_uop.pred_target :
			       (t_alloc_uop.pc + 'd4);

	t_rob_tail.is_call = t_alloc_uop.is_call;
	t_rob_tail.is_ret = t_alloc_uop.is_ret;
	t_rob_tail.is_cache  = t_alloc_uop.is_cache;
	t_rob_tail.cache_act = t_alloc_uop.cache_act;
	t_rob_tail.is_indirect = 1'b0;   /* was SPARC jmpl: no PowerPC op trains the BTB as indirect yet */
	
	t_rob_tail.is_ii = 1'b0;
	t_rob_tail.is_fpe = 1'b0;
	t_rob_tail.fp_set_flags = 1'b0;
	t_rob_tail.overflow = 1'b0;
	t_rob_tail.trap = 1'b0;
	
	t_rob_tail.is_bad_addr = 1'b0;
	t_rob_tail.mmu = '0;
	t_rob_tail.is_bus_err = 1'b0;
	t_rob_tail.take_br = 1'b0;
	t_rob_tail.is_br = t_alloc_uop.is_br;
	t_rob_tail.is_store = is_store(t_alloc_uop.op);
	t_rob_tail.resv = {t_alloc_uop.ppc[`PPC_RESV] & t_alloc_uop.serializing_op,
			   t_alloc_uop.ppc[`PPC_RESV] & !t_alloc_uop.serializing_op};

	
	t_rob_tail.data = 'd0;
	t_rob_tail.opcode = t_alloc_uop.op;
	t_rob_tail.align_dsisr = t_alloc_uop.align_dsisr;
	t_rob_tail.bpu_idx = t_alloc_uop.bpu_idx;
	t_rob_tail.br_pred = t_alloc_uop.br_pred;
	t_rob_tail.oldest_first = w_uop.oldest_first;
	
	t_rob_next_tail.faulted  = 1'b0;
	t_rob_next_tail.valid_dst  = 1'b0;
	t_rob_next_tail.valid_fp_dst = 1'b0;
	t_rob_next_tail.ldst  = 'd0;
	t_rob_next_tail.pdst  = 'd0;
	t_rob_next_tail.old_pdst  = 'd0;
	t_rob_next_tail.valid_flags_dst = 1'b0;
	t_rob_next_tail.icc_pdst = 'd0;
	t_rob_next_tail.old_icc_pdst = 'd0;
	t_rob_next_tail.xdst_valid = 2'd0;
	t_rob_next_tail.xpdst = '0;
	t_rob_next_tail.old_xpdst = '0;
	t_rob_next_tail.fdst = w_uop2.fdst;
	t_rob_next_tail.crack0 = w_uop2.crack0;
	t_rob_next_tail.srcA_ptr  = t_alloc_uop2.srcA;
	t_rob_next_tail.srcA_arch = w_uop2.srcA;
	t_rob_next_tail.post_restart = r_post_restart_arm & ~t_alloc;
	t_rob_next_tail.pc = t_alloc_uop2.pc;
	t_rob_next_tail.target_pc = ((t_alloc_uop2.op == P_B) & !t_alloc_uop2.dst_valid) ? t_alloc_uop2.pred_target :
				    (t_alloc_uop2.pc + 'd4);
	t_rob_next_tail.opcode = t_alloc_uop2.op;
	t_rob_next_tail.align_dsisr = t_alloc_uop2.align_dsisr;
	t_rob_next_tail.is_call = t_alloc_uop2.is_call;
	
	t_rob_next_tail.is_ret = t_alloc_uop2.is_ret;
	t_rob_next_tail.is_cache = t_alloc_uop2.is_cache;
	t_rob_next_tail.cache_act = t_alloc_uop2.cache_act;
	t_rob_next_tail.is_indirect = 1'b0;
	t_rob_next_tail.is_fpe = 1'b0;
	t_rob_next_tail.fp_set_flags = 1'b0;
	t_rob_next_tail.overflow = 1'b0;
	t_rob_next_tail.trap = 1'b0;
	
	t_rob_next_tail.is_ii = 1'b0;
	t_rob_next_tail.is_bad_addr = 1'b0;
	t_rob_next_tail.mmu = '0;
	t_rob_next_tail.is_bus_err = 1'b0;
	t_rob_next_tail.take_br = 1'b0;
	t_rob_next_tail.is_br = t_alloc_uop2.is_br;	
	t_rob_next_tail.is_store = is_store(t_alloc_uop2.op);
	t_rob_next_tail.resv = {t_alloc_uop2.ppc[`PPC_RESV] & t_alloc_uop2.serializing_op,
				t_alloc_uop2.ppc[`PPC_RESV] & !t_alloc_uop2.serializing_op};
	
	t_rob_next_tail.data = 'd0;
	t_rob_next_tail.bpu_idx = t_alloc_uop2.bpu_idx;
	t_rob_next_tail.br_pred = t_alloc_uop2.br_pred;
	t_rob_next_tail.oldest_first = w_uop2.oldest_first;
	
`ifdef ENABLE_CYCLE_ACCOUNTING
	// unconditional defaults so the cycle fields never infer a latch (only assigned in if(t_alloc)/if(t_alloc_two) below)
	t_rob_tail.fetch_cycle = t_alloc_uop.fetch_cycle;
	t_rob_tail.alloc_cycle = r_cycle;
	t_rob_tail.complete_cycle = 'd0;
	t_rob_next_tail.fetch_cycle = t_alloc_uop2.fetch_cycle;
	t_rob_next_tail.alloc_cycle = r_cycle;
	t_rob_next_tail.complete_cycle = 'd0;
`endif
	
	if(t_alloc)
	  begin	     
`ifdef ENABLE_CYCLE_ACCOUNTING
	     t_rob_tail.fetch_cycle = t_alloc_uop.fetch_cycle;
	     t_rob_tail.alloc_cycle = r_cycle;
	     t_rob_tail.complete_cycle = 'd0;
`endif	     
	     if(w_uop.dst_valid)
	       begin
		  t_rob_tail.valid_dst = 1'b1;
		  /* this is correct, we do not want the renamed version */
		  t_rob_tail.ldst = w_uop.dst;
		  t_rob_tail.pdst = n_prf_entry;
		  t_rob_tail.old_pdst = w_rat_old0;
		  t_rob_tail.xdst_valid = w_uop.xdst_valid;
		  for(integer x = 0; x < 2; x = x + 1)
		    begin
		       t_rob_tail.xpdst[x] = w_x_entry[x];
		       t_rob_tail.old_xpdst[x] = r_x_alloc_rat[x];
		    end
	       end
	     else if(w_uop.fp_dst_valid)
	       begin
		  t_rob_tail.valid_fp_dst = 1'b1;
		  t_rob_tail.ldst = w_uop.dst;
		  t_rob_tail.pdst = n_fp_prf_entry;
		  t_rob_tail.old_pdst = r_fp_alloc_rat[w_uop.dst[4:0]];
	       end
	     t_rob_tail.valid_flags_dst = w_uop.flags_dst_valid;
	     t_rob_tail.icc_pdst = w_icc_entry;
	     t_rob_tail.old_icc_pdst = r_icc_alloc_rat[w_uop.fdst[2:0]];
	     
	     if(t_fold_uop)
	       begin
`ifdef ENABLE_CYCLE_ACCOUNTING
		  t_rob_tail.complete_cycle = r_cycle;
`endif		  
		  if(w_uop.op == II)
		    begin
		       t_rob_tail.faulted = 1'b1;
		       t_rob_tail.is_ii = 1'b1;
		       t_rob_tail.data = `MEM_WIDTH'(w_uop.imm[7:0]);   /* the decode trap type */
		       t_rob_tail.mmu = w_uop.mmu;   /* an instruction_access_exception's FSR */
		    end
		  else if(w_uop.op == P_B)
		    begin
		       t_rob_tail.take_br = 1'b1;
		    end
	       end
	     
	  end // if (t_alloc)


	if(t_alloc_two)
	  begin

	     
`ifdef ENABLE_CYCLE_ACCOUNTING
	     t_rob_next_tail.fetch_cycle = t_alloc_uop2.fetch_cycle;
	     t_rob_next_tail.alloc_cycle = r_cycle;
	     t_rob_next_tail.complete_cycle = 'd0;
`endif
	     if(w_uop2.dst_valid)
	       begin
		  t_rob_next_tail.valid_dst = 1'b1;
		  /* this is correct, we do not want the renamed version */
		  t_rob_next_tail.ldst = w_uop2.dst;
		  t_rob_next_tail.pdst = n_prf_entry2;
		  t_rob_next_tail.old_pdst = (w_uop.dst_valid && (w_uop.dst != 'd0) && (w_uop.dst == w_uop2.dst)) ?
					     t_rob_tail.pdst : w_rat_old1;
		  t_rob_next_tail.xdst_valid = w_uop2.xdst_valid;
		  for(integer x = 0; x < 2; x = x + 1)
		    begin
		       t_rob_next_tail.xpdst[x] = w_x_entry2[x];
		       t_rob_next_tail.old_xpdst[x] = w_uop.xdst_valid[x] ? w_x_entry[x] : r_x_alloc_rat[x];
		    end
	       end
	     else if(w_uop2.fp_dst_valid)
	       begin
		  t_rob_next_tail.valid_fp_dst = 1'b1;
		  t_rob_next_tail.ldst = w_uop2.dst;
		  t_rob_next_tail.pdst = n_fp_prf_entry;
		  t_rob_next_tail.old_pdst = (w_uop.fp_dst_valid && (w_uop.dst == w_uop2.dst)) ? t_rob_tail.pdst : r_fp_alloc_rat[w_uop2.dst[4:0]];
	       end
	     t_rob_next_tail.valid_flags_dst = w_uop2.flags_dst_valid;
	     t_rob_next_tail.icc_pdst = w_icc_entry2;
	     t_rob_next_tail.old_icc_pdst = (w_uop.flags_dst_valid && (w_uop.fdst == w_uop2.fdst)) ? w_icc_entry :
					    r_icc_alloc_rat[w_uop2.fdst[2:0]];




	     if(t_fold_uop2)
	       begin
`ifdef ENABLE_CYCLE_ACCOUNTING
		  t_rob_next_tail.complete_cycle = r_cycle;
`endif		  
		  if(w_uop2.op == II)
		    begin
		       t_rob_next_tail.faulted = 1'b1;
		       t_rob_next_tail.is_ii = 1'b1;
		       t_rob_next_tail.data = `MEM_WIDTH'(w_uop2.imm[7:0]);
		       t_rob_next_tail.mmu = w_uop2.mmu;
		    end
		  else if(w_uop2.op == P_B)
		    begin
		       t_rob_next_tail.take_br = 1'b1;
		    end
	       end // if (t_fold_uop2)
	  end // if (t_alloc_two)
	
	

	

     end // always_comb
   


   always_comb
     begin
	n_resv = r_resv;
	n_resv_line = r_resv_line;
	t_resv_snp = r_resv & snp_done & (snp_line == r_resv_line);
	if(t_resv_snp)
	  begin
	     n_resv = 1'b0;
	  end
	if(t_retire & t_rob_head.resv[0])
	  begin
	     t_resv_snp = r_hd_snp | t_snp_hit[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	     n_resv = !t_resv_snp;
	     n_resv_line = r_ld_line[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	  end
	if(t_retire & t_rob_head.resv[1])
	  begin
	     n_resv = 1'b0;
	  end
	if(t_retire_two & t_rob_next_head.resv[0])
	  begin
	     t_resv_snp = t_snp_hit[t_rp_h1];   /* an earlier snoop stops it retiring (r_rp_next) */
	     n_resv = !t_resv_snp;
	     n_resv_line = r_ld_line[t_rp_h1];
	  end
	if(t_retire_two & t_rob_next_head.resv[1])
	  begin
	     n_resv = 1'b0;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_resv <= reset ? 1'b0 : n_resv;
	r_resv_line <= n_resv_line;
     end // always_ff
   assign resv_held = r_resv;

`ifdef VERILATOR
   /* the checker has no snoops: tell it that this stwcx. fails because of one */
   logic 				  r_resv_lost;
   /* and check t_resv_snp at a lwarx's retirement against every snoop of its
    * line since its data came */
   logic [N_ROB_ENTRIES-1:0] 		  r_ld_snpd;
   logic 				  t_lwarx_snpd;
   always_comb
     begin
	t_lwarx_snpd = t_retire_two & t_rob_next_head.resv[0] ?
		       (r_ld_snpd[t_rp_h1] | t_snp_hit[t_rp_h1]) :
		       (r_ld_snpd[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] |
			t_snp_hit[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]]);
     end // always_comb
   always_ff@(posedge clk)
     begin
	for(integer i = 0; i < N_ROB_ENTRIES; i = i + 1)
	  begin
	     r_ld_snpd[i] <= r_ld_v[i] && (r_ld_snpd[i] || t_snp_hit[i]);
	  end
	if(!reset && ((t_retire & t_rob_head.resv[0]) | (t_retire_two & t_rob_next_head.resv[0])))
	  begin
	     if(t_lwarx_snpd != t_resv_snp)
	       begin
		  $display("[resv] cyc %0d: lwarx retires, snooped %b but t_resv_snp %b", r_cycle, t_lwarx_snpd, t_resv_snp);
		  $stop();
	       end
	     if(t_resv_snp)
	       begin
		  resv_snp_at_retire();
	       end
	  end
     end // always_ff
   always_ff@(posedge clk)
     begin
	r_resv_lost <= !reset && !n_resv && (t_resv_snp || r_resv_lost) &&
		       !(t_retire & t_rob_head.resv[1]);
	if(!reset && (r_state == ALLOC_FOR_SERIALIZE) && t_alloc && w_uop.ppc[`PPC_RESV] && r_resv_lost)
	  begin
	     resv_lost(0);
	  end
     end // always_ff
`endif

   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     r_rob_complete <= 'd0;
	     r_rob_sd_complete <= 'd0;
	     r_rob_ea_complete <= 'd0;
	     r_rob_is_mem <= 'd0;
	  end
	else
	  begin
	     if(t_alloc)
	       begin
		  r_rob_is_mem[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= w_uop.is_mem;
		  r_rob_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_fold_uop;
		  /* must match exec.sv w_uop_has_sdata: an FP store's data operand is
		   * fp_srcB (srcB_valid=0).  Without the fp term sdc1/swc1 retired
		   * BEFORE their data half was read; the src physreg could then be
		   * freed + reallocated (find-lowest free list) to a younger load that
		   * sits behind the dataless graduated store in the L1D -> deadlock
		   * (applu jacld_ wedge), or to an op that completes -> wrong store data. */
		  /* a store waits for its data */
		  r_rob_sd_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !(w_uop.is_mem & (w_uop.srcB_valid | (w_uop.fp_srcB_valid & w_uop.is_store)));
		  r_rob_ea_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !w_uop.ea_upd;
	       end
	     if(t_alloc_two)
	       begin
		  r_rob_is_mem[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= w_uop2.is_mem;
		  r_rob_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_fold_uop2;
		  r_rob_sd_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !(w_uop2.is_mem & (w_uop2.srcB_valid | (w_uop2.fp_srcB_valid & w_uop2.is_store)));
		  r_rob_ea_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !w_uop2.ea_upd;
	       end
	     if(t_complete_valid_1)
	       begin
		  //$display("rob entry %d marked complete by port 1", t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]);
		  r_rob_complete[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_1.complete;
	       end
	     if(t_complete_valid_2)
	       begin
		  r_rob_complete[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_2.complete;
	       end
	     if(t_complete_valid_3)
	       begin
		  r_rob_complete[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_3.complete;
	       end

	     if(core_mem_rsp_valid)
	       begin
		  //$display("rob entry %d marked complete by mem port", core_mem_rsp.rob_ptr);
		  r_rob_complete[core_mem_rsp.rob_ptr] <= 1'b1;
	       end

	     if(t_core_store_data_ptr_valid)
	       begin
		  r_rob_sd_complete[t_core_store_data_ptr] <= 1'b1;
	       end
	     if(t_ea_complete_valid)
	       begin
		  r_rob_ea_complete[t_ea_complete_ptr] <= 1'b1;
	       end
	  end
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   /* debug only: the RAT/free-list restore reads the REGISTERED retire state, so a
    * retirement in the same cycle would be invisible to it (its pdst would come back
    * free while committed) */
   always_ff@(negedge clk)
     begin
	if(!reset && t_rat_copy && (t_retire || t_retire_two))
	  $display("[RATCOPYRETIRE] cyc=%0d state=%0d retire=%b retire_two=%b pc=%x", r_cycle, r_state, t_retire, t_retire_two, t_rob_head.pc);
     end
`endif
`ifdef VERILATOR
   /* debug only: in ACTIVE a completion must land on an entry that is in flight -- one
    * that is not came from a flushed path (during DRAIN these are routine and wiped by
    * the RAT clear).  NOTE: blind to a stale completion on a slot a NEW op already
    * occupies (it is in flight); exec's [STALEEXEC] epoch check covers that case. */
   always_ff@(negedge clk)
     begin
	if(!reset && !t_clr_rob && (r_state == ACTIVE) && t_complete_valid_1 && !r_rob_inflight[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]])
	  $display("[STALECOMPL] cyc=%0d port1 rob=%0d state=%0d", r_cycle, t_complete_bundle_1.rob_ptr, r_state);
	if(!reset && !t_clr_rob && (r_state == ACTIVE) && t_complete_valid_2 && !r_rob_inflight[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]])
	  $display("[STALECOMPL] cyc=%0d port2 rob=%0d state=%0d", r_cycle, t_complete_bundle_2.rob_ptr, r_state);
	if(!reset && !t_clr_rob && (r_state == ACTIVE) && t_complete_valid_3 && !r_rob_inflight[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:0]])
	  $display("[STALECOMPL] cyc=%0d port3 rob=%0d state=%0d", r_cycle, t_complete_bundle_3.rob_ptr, r_state);
	if(!reset && !t_clr_rob && (r_state == ACTIVE) && core_mem_rsp_valid && !r_rob_inflight[core_mem_rsp.rob_ptr])
	  $display("[STALECOMPL] cyc=%0d mem rob=%0d state=%0d", r_cycle, core_mem_rsp.rob_ptr, r_state);
     end
`endif
   
   always_comb
     begin
	t_mrob_even_we = 1'b0;
	t_mrob_odd_we = 1'b0;
	t_mrob_even_addr = r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1];
	t_mrob_odd_addr = r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1];
	t_mrob_even_data = rob_to_mrob(t_rob_tail);
	t_mrob_odd_data = rob_to_mrob(t_rob_tail);
	if(!(reset || t_clr_rob))
	  begin
	     if(t_alloc)
	       begin
		  if(r_rob_tail_ptr[0])
		    begin
		       t_mrob_odd_we = 1'b1;
		    end
		  else
		    begin
		       t_mrob_even_we = 1'b1;
		    end
	       end
	     if(t_alloc_two)
	       begin
		  if(r_rob_next_tail_ptr[0])
		    begin
		       t_mrob_odd_we = 1'b1;
		       t_mrob_odd_addr = r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1];
		       t_mrob_odd_data = rob_to_mrob(t_rob_next_tail);
		    end
		  else
		    begin
		       t_mrob_even_we = 1'b1;
		       t_mrob_even_addr = r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1];
		       t_mrob_even_data = rob_to_mrob(t_rob_next_tail);
		    end
	       end
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_mrob_even_we)
	  begin
	     r_mrob_even[t_mrob_even_addr] <= t_mrob_even_data;
	  end
	if(t_mrob_odd_we)
	  begin
	     r_mrob_odd[t_mrob_odd_addr] <= t_mrob_odd_data;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     for(integer i = 0; i < (ROB_ENTRIES/2); i=i+1)
	       begin
		  r_rob_even[i].faulted <= 1'b0;
		  r_rob_odd[i].faulted <= 1'b0;
	       end
	  end
	else
	  begin
	     if(t_alloc)
	       begin
		  if(r_rob_tail_ptr[0])
		    r_rob_odd[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= rob_to_crob(t_rob_tail);
		  else
		    r_rob_even[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= rob_to_crob(t_rob_tail);
`ifdef ENABLE_EXC_RING
		  r_fetch_insn[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_alloc_uop.insn;
`endif
`ifdef VERILATOR
		  r_rob_raw_insn[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_alloc_uop.raw_insn;
`endif
	       end
	     if(t_alloc_two)
	       begin
		  if(r_rob_next_tail_ptr[0])
		    r_rob_odd[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= rob_to_crob(t_rob_next_tail);
		  else
		    r_rob_even[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= rob_to_crob(t_rob_next_tail);
`ifdef ENABLE_EXC_RING
		  r_fetch_insn[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_alloc_uop2.insn;
`endif
`ifdef VERILATOR
		  r_rob_raw_insn[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_alloc_uop2.raw_insn;
`endif
	       end
	     if(t_complete_valid_1)
	       begin
		  if(t_complete_bundle_1.rob_ptr[0]) begin
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_1.faulted;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_1.restart_pc;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_1.is_ii;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_1.take_br;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_1.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_1.overflow;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_1.trap;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_selB <= t_complete_bundle_1.fwd_selB;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].srcB_val <= t_complete_bundle_1.srcB_val;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzA <= t_complete_bundle_1.hi_nzA;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzB <= t_complete_bundle_1.hi_nzB;
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_1.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_odd[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  else begin
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_1.faulted;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_1.restart_pc;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_1.is_ii;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_1.take_br;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_1.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_1.overflow;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_1.trap;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_selB <= t_complete_bundle_1.fwd_selB;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].srcB_val <= t_complete_bundle_1.srcB_val;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzA <= t_complete_bundle_1.hi_nzA;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].hi_nzB <= t_complete_bundle_1.hi_nzB;
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_1.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_even[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
	       end
	     if(t_complete_valid_2)
	       begin
		  if(t_complete_bundle_2.rob_ptr[0]) begin
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_2.faulted;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_fpe <= t_complete_bundle_2.faulted & !t_complete_bundle_2.br_unit;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fp_set_flags <= !t_complete_bundle_2.br_unit;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_2.restart_pc;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_2.is_ii;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_2.take_br;
`ifdef VERILATOR
		     /* FP results reach the ROB only for the checker (machine.vh ROB_DATA_WIDTH) */
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_2.data;
`endif
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_2.overflow;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_2.trap;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_2.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  else begin
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= t_complete_bundle_2.faulted;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_fpe <= t_complete_bundle_2.faulted & !t_complete_bundle_2.br_unit;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fp_set_flags <= !t_complete_bundle_2.br_unit;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].target_pc <= t_complete_bundle_2.restart_pc;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_ii <= t_complete_bundle_2.is_ii;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].take_br <= t_complete_bundle_2.take_br;
`ifdef VERILATOR
		     /* FP results reach the ROB only for the checker (machine.vh ROB_DATA_WIDTH) */
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_2.data;
`endif
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].overflow <= t_complete_bundle_2.overflow;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].trap <= t_complete_bundle_2.trap;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0];
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fwd_sel <= t_complete_bundle_2.fwd_sel;
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  /* the FP side table (1W), read at retire (see core_fpf*) */
		  r_fp_flags[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_2.fp_flags;
	       end
	     if(t_complete_valid_3)
	       begin
		  /* cheap ALU: nothing faults or branches, so only the result (and the
		   * debug stamps port 1 writes) -- the rest was set at allocation */
		  if(t_complete_bundle_3.rob_ptr[0]) begin
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_3.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:0];
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_odd[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  else begin
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= t_complete_bundle_3.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:0];
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_even[t_complete_bundle_3.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
	       end
	     if(core_mem_rsp_valid)
	       begin
		  if(core_mem_rsp.rob_ptr[0]) begin
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= core_mem_rsp.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= core_mem_rsp.bad_addr | core_mem_rsp.bus_err | core_mem_rsp.mmu.fault;
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].mmu <= core_mem_rsp.mmu;
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_bad_addr <= core_mem_rsp.bad_addr;
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_bus_err <= core_mem_rsp.bus_err;
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:0];
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_odd[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  else begin
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].data <= core_mem_rsp.data[`ROB_DATA_WIDTH-1:0];
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].faulted <= core_mem_rsp.bad_addr | core_mem_rsp.bus_err | core_mem_rsp.mmu.fault;
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].mmu <= core_mem_rsp.mmu;
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_bad_addr <= core_mem_rsp.bad_addr;
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_bus_err <= core_mem_rsp.bus_err;
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].exec_cycle <= r_cycle[7:0];
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].wr_echo <= core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:0];
`ifdef ENABLE_CYCLE_ACCOUNTING
		     r_rob_even[core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:1]].complete_cycle <= r_cycle;
`endif
		  end
		  r_addrs[core_mem_rsp.rob_ptr] <= core_mem_rsp.data[`M_WIDTH-1:0];
	       end
	  end
     end // always_ff@ (posedge clk)


   
   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin 
	     r_rob_dead_insns <= 'd0;
	  end
	else
	  begin
	     if(t_retire)
	       begin
		  r_rob_dead_insns[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;		  
	       end
	     if(t_retire_two)
	       begin
		  r_rob_dead_insns[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	       end
	     if(t_alloc)
	       begin
		  r_rob_dead_insns[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
	       end
	     if(t_alloc_two)
	       begin
		  r_rob_dead_insns[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
	       end
	  end // else: !if(reset || t_clr_rob)
     end // always_ff@ (posedge clk)


   always_comb
     begin
	t_clr_mask = uq_wait|mq_wait|fp_uq_wait|br_uq_wait;
	if(t_complete_valid_1)
	  begin
	     t_clr_mask[t_complete_bundle_1.rob_ptr] = 1'b1;
	  end
	if(t_complete_valid_2)
	  begin
	     t_clr_mask[t_complete_bundle_2.rob_ptr] = 1'b1;
	  end
	if(t_complete_valid_3)
	  begin
	     t_clr_mask[t_complete_bundle_3.rob_ptr] = 1'b1;
	  end
	if(core_mem_rsp_valid)
	  begin
	     t_clr_mask[core_mem_rsp.rob_ptr] = 1'b1;
	  end
     end
    
   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     /* at restart everything still in flight is dead (memory ops keep going
	      * and are dropped by restart color) */
	     r_rob_inflight <= 'd0;
	  end
	else
	  begin
	     if(r_ds_done)
	       begin
		  r_rob_inflight <= r_rob_inflight & (~t_clr_mask);
	       end
	     else
	       begin
		  if(t_complete_valid_1)
		    begin
		       //$display("cycle %d, 1 rob ptr %d complete\n", r_cycle, t_complete_bundle_1.rob_ptr);
		       r_rob_inflight[t_complete_bundle_1.rob_ptr] <= 1'b0;
		    end
		  if(t_complete_valid_2)
		    begin
		       r_rob_inflight[t_complete_bundle_2.rob_ptr] <= 1'b0;
		    end
		  if(t_complete_valid_3)
		    begin
		       r_rob_inflight[t_complete_bundle_3.rob_ptr] <= 1'b0;
		    end
		  if(core_mem_rsp_valid)
		    begin
		       //$display("cycle %d, M rob ptr %d complete\n", r_cycle, core_mem_rsp.rob_ptr);
		       r_rob_inflight[core_mem_rsp.rob_ptr] <= 1'b0;
		    end
		  if(t_alloc && !t_fold_uop)
		    begin
		       r_rob_inflight[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
		    end
		  if(t_alloc_two && !t_fold_uop2)
		    begin
		       r_rob_inflight[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;
		    end
	       end
	  end // else: !if(reset)
     end // always_ff@ (posedge clk)
	          
   
   /* the snoop replay marks (r_snp_replay) */
   always_comb
     begin
	t_rp_adv1 = t_retire | t_bump_rob_head;
	t_rp_adv2 = t_rp_adv1 & t_retire_two;
	t_rp_h1 = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] + 'd1;
	t_rp_h2 = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] + 'd2;
	t_rp_h3 = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] + 'd3;
	for(integer i = 0; i < N_ROB_ENTRIES; i = i + 1)
	  begin
	     /* a response landing this cycle counts as having its data */
	     t_snp_hit[i] = snp_done && r_ld_v[i] &&
			    ((r_ld_line[i] == snp_line) || (r_ld_span[i] && ((r_ld_line[i] + 8'd1) == snp_line))) &&
			    (r_ld_done[i] || (core_mem_rsp_valid && core_mem_rsp.cached_ld &&
					      (core_mem_rsp.rob_ptr == `LG_ROB_ENTRIES'(i))));
	     t_snp_mark[i] = t_snp_hit[i] &&
			     (r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] != `LG_ROB_ENTRIES'(i));
	  end
	t_snp_rp = r_snp_replay | t_snp_mark;
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     r_ld_v <= 'd0;
	     r_ld_done <= 'd0;
	     r_snp_replay <= 'd0;
	     r_rp_head <= 1'b0;
	     r_rp_next <= 1'b0;
	     r_hd_snp <= 1'b0;
	  end
	else
	  begin
	     r_snp_replay <= t_snp_rp;
	     if(core_mem_req_valid && core_mem_req_ack && !core_mem_req.is_store &&
		!core_mem_req.is_atomic && !core_mem_req.commit)
	       begin
		  r_ld_v[core_mem_req.rob_ptr] <= 1'b1;
	       end
	     if(core_mem_rsp_valid && core_mem_rsp.cached_ld)
	       begin
		  r_ld_done[core_mem_rsp.rob_ptr] <= 1'b1;
	       end
	     if(t_rp_adv1)
	       begin
		  r_ld_v[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
		  r_ld_done[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
		  r_snp_replay[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	       end
	     if(t_rp_adv2)
	       begin
		  r_ld_v[t_rp_h1] <= 1'b0;
		  r_ld_done[t_rp_h1] <= 1'b0;
		  r_snp_replay[t_rp_h1] <= 1'b0;
	       end
	     r_hd_snp <= !t_rp_adv1 && (r_hd_snp || t_snp_hit[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]]);
	     /* the marks of the next head and the one after it */
	     r_rp_head <= t_rp_adv2 ? t_snp_rp[t_rp_h2] :
			  t_rp_adv1 ? t_snp_rp[t_rp_h1] : t_snp_rp[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	     r_rp_next <= t_rp_adv2 ? t_snp_rp[t_rp_h3] :
			  t_rp_adv1 ? t_snp_rp[t_rp_h2] : t_snp_rp[t_rp_h1];
	  end
     end // always_ff

   always_ff@(posedge clk)
     begin
	if(core_mem_req_valid && core_mem_req_ack && !core_mem_req.is_store &&
	   !core_mem_req.is_atomic && !core_mem_req.commit)
	  begin
	     /* the second half of a crossing load: keep the first half's line */
	     if(core_mem_req.op == MEM_LWR)
	       begin
		  r_ld_span[core_mem_req.rob_ptr] <= 1'b1;
	       end
	     else
	       begin
		  r_ld_line[core_mem_req.rob_ptr] <= core_mem_req.addr[11:4];
		  r_ld_span[core_mem_req.rob_ptr] <= 1'b0;
	       end
	  end
     end // always_ff
`ifdef VERILATOR
   /* a mark only the first-half line catches: a single line, overwritten by
    * the second half's request, would have let this load retire stale */
   always_ff@(posedge clk)
     begin
	for(integer i = 0; i < N_ROB_ENTRIES; i = i + 1)
	  begin
	     if(!reset && !t_clr_rob && t_snp_mark[i] && !r_snp_replay[i] && r_ld_span[i] &&
		(r_ld_line[i] == snp_line))
	       begin
		  $display("[ldspan] cyc %0d: snoop on line %x marks split load rob %0d by its first half",
			   r_cycle, snp_line, i);
	       end
	  end
     end // always_ff@ (posedge clk)
`endif

   /* the fault queue: the ROB entries of every uop that can fault or redirect
    * (memory ops, branches, FP, II -- illegal, privileged, sc, fetch faults,
    * interrupts --, traps, flushes, restarts, serializing ops), in program order.
    * Pushed at allocation, popped as they leave the ROB (retire or head bump),
    * cleared with the ROB.  A memory op at its head has nothing older that can
    * still fault or redirect: only plain ALU ops (a cracked update load's add)
    * can be in front of it, so it is non-speculative.  The l1d's test for an
    * uncached access, a walk under a cached fault, M = 0 and fences, which as
    * "at the ROB head" deadlocked lbzux r6,r10,r6: its add at the head waited
    * on the load, the load on reaching the head.  The registered head is the
    * next-state one, exact: a slot freed this cycle is never matched stale. */
   function automatic logic may_fault(input uop_t u);
      return u.is_mem | u.is_br | u.is_fp | (u.op == II) | (u.op == P_TW) |
	(u.op == S_FLUSH) | u.must_restart | u.serializing_op;
   endfunction // may_fault

   localparam N_FQ = 1 << `LG_ROB_ENTRIES;
   logic [`LG_ROB_ENTRIES-1:0] r_fq[N_FQ-1:0];
   logic [`LG_ROB_ENTRIES:0]   r_fq_head, n_fq_head, r_fq_tail, n_fq_tail;
   logic [`LG_ROB_ENTRIES:0]   t_fq_count;
   logic 		       t_fq_push0, t_fq_push1, t_fq_leave_head;
   logic [1:0] 		       t_fq_pop;
   logic [`LG_ROB_ENTRIES-1:0] t_fq0, t_fq1;
   logic 		       r_nonspec_valid;
   logic [`LG_ROB_ENTRIES-1:0] r_nonspec_ptr;

   always_comb
     begin
	t_fq_count = r_fq_tail - r_fq_head;
	t_fq0 = r_fq[r_fq_head[`LG_ROB_ENTRIES-1:0]];
	t_fq1 = r_fq[r_fq_head[`LG_ROB_ENTRIES-1:0] + `LG_ROB_ENTRIES'(1)];
	t_fq_push0 = t_alloc & may_fault(w_uop);
	t_fq_push1 = t_alloc_two & may_fault(w_uop2);
	/* the entries leaving the ROB this cycle: the head (retire or bump), and
	 * the next head when two retire */
	t_fq_leave_head = t_retire | t_bump_rob_head;
	t_fq_pop = 2'd0;
	if(t_fq_leave_head && (t_fq_count != 'd0) && (t_fq0 == r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]))
	  begin
	     t_fq_pop = (t_retire_two && (t_fq_count > 'd1) &&
			 (t_fq1 == r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0])) ? 2'd2 : 2'd1;
	  end
	else if(t_retire_two && (t_fq_count != 'd0) && (t_fq0 == r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]))
	  begin
	     t_fq_pop = 2'd1;
	  end
	n_fq_head = t_clr_rob ? 'd0 : (r_fq_head + {{(`LG_ROB_ENTRIES-1){1'b0}}, t_fq_pop});
	n_fq_tail = t_clr_rob ? 'd0 :
		    (r_fq_tail + {{(`LG_ROB_ENTRIES){1'b0}}, t_fq_push0} + {{(`LG_ROB_ENTRIES){1'b0}}, t_fq_push1});
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fq_head <= 'd0;
	     r_fq_tail <= 'd0;
	     r_nonspec_valid <= 1'b0;
	     r_nonspec_ptr <= 'd0;
	  end
	else
	  begin
	     r_fq_head <= n_fq_head;
	     r_fq_tail <= n_fq_tail;
	     /* the head after this cycle's pushes and pops.  Pops take only
	      * entries already queued, so the new head is an old entry or, when
	      * the queue drains to its old tail, the first entry pushed now */
	     r_nonspec_valid <= ((n_state == ACTIVE) | (n_state == WAIT_FOR_SERIALIZE_AND_RESTART)) &
				(n_fq_head != n_fq_tail);
	     r_nonspec_ptr <= (n_fq_head == r_fq_tail) ?
			      (t_fq_push0 ? r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0] : r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]) :
			      r_fq[n_fq_head[`LG_ROB_ENTRIES-1:0]];
	  end
	if(!t_clr_rob && t_fq_push0)
	  begin
	     r_fq[r_fq_tail[`LG_ROB_ENTRIES-1:0]] <= r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end
	if(!t_clr_rob && t_fq_push1)
	  begin
	     r_fq[`LG_ROB_ENTRIES'(r_fq_tail[`LG_ROB_ENTRIES-1:0] + {{(`LG_ROB_ENTRIES-1){1'b0}}, t_fq_push0})] <= r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end
     end // always_ff

`ifdef VERILATOR
   /* every fault or redirect must come from a queued op (may_fault): a faulted
    * head that is not the queue's head is a class may_fault() misses, which
    * would let a younger memory op act as non-speculative.  A cracked update
    * load's add carries its load's fault (t_upd_pair): the load is queued */
   always_ff@(negedge clk)
     begin
	if(!reset && (r_state == ACTIVE) && t_rob_head_complete && t_rob_head.faulted &&
	   !((t_fq_count != 'd0) &&
	     ((t_fq0 == r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]) ||
	      (t_upd_pair && (t_fq0 == r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0])))))
	  begin
	     $display("[FQMISS] cycle %0d: faulted head pc %x op %0d is not the fault queue's head",
		      r_cycle, t_rob_head.pc, t_rob_head.opcode);
	  end
     end // always_ff
`endif
   assign nonspec_rob_ptr_valid = r_nonspec_valid;
   assign nonspec_rob_ptr = r_nonspec_ptr;

   always_comb
     begin
	n_rob_head_ptr = r_rob_head_ptr;
	n_rob_tail_ptr = r_rob_tail_ptr;
	n_rob_next_head_ptr = r_rob_next_head_ptr;
	n_rob_next_tail_ptr = r_rob_next_tail_ptr;
	
	//rob control 
	if(t_clr_rob)
	  begin
	     n_rob_head_ptr = 'd0;
	     n_rob_tail_ptr = 'd0;
	     n_rob_next_head_ptr = 'd1;
	     n_rob_next_tail_ptr = 'd1;
	  end
	else
	  begin
	     if(t_alloc && !t_alloc_two)
	       begin
		  n_rob_tail_ptr = rob_ptr_inc(r_rob_tail_ptr, 2'd1);
		  n_rob_next_tail_ptr = rob_ptr_inc(r_rob_next_tail_ptr, 2'd1);
	       end
	     else if(t_alloc && t_alloc_two)
	       begin
		  n_rob_tail_ptr = rob_ptr_inc(r_rob_tail_ptr, 2'd2);
		  n_rob_next_tail_ptr = rob_ptr_inc(r_rob_next_tail_ptr, 2'd2);
	       end

	     
	     if(t_retire || t_bump_rob_head)
	       begin
		  n_rob_head_ptr = t_retire_two ? rob_ptr_inc(r_rob_head_ptr, 2'd2) : 
				   rob_ptr_inc(r_rob_head_ptr, 2'd1);
		  n_rob_next_head_ptr = t_retire_two ? rob_ptr_inc(r_rob_next_head_ptr, 2'd2) : 
					rob_ptr_inc(r_rob_next_head_ptr, 2'd1);
	       end
	  end // else: !if(t_clr_rob)


	
	
	
	t_rob_empty = (r_rob_head_ptr == r_rob_tail_ptr);
	t_rob_next_empty = (r_rob_next_head_ptr == r_rob_tail_ptr);
	t_rob_full = (r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] == r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]) && (r_rob_head_ptr != r_rob_tail_ptr);
	t_rob_next_full = (r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] == r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]) && (r_rob_head_ptr != r_rob_next_tail_ptr);



	
     end // always_comb


   always_comb
     begin
	t_rob_head = r_rob_head_ptr[0] ? rob_merge(r_mrob_odd[r_rob_head_ptr[`LG_ROB_ENTRIES-1:1]], r_rob_odd[r_rob_head_ptr[`LG_ROB_ENTRIES-1:1]]) :
	  rob_merge(r_mrob_even[r_rob_head_ptr[`LG_ROB_ENTRIES-1:1]], r_rob_even[r_rob_head_ptr[`LG_ROB_ENTRIES-1:1]]);
	t_rob_next_head = r_rob_next_head_ptr[0] ? rob_merge(r_mrob_odd[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]], r_rob_odd[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]]) :
	  rob_merge(r_mrob_even[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]], r_rob_even[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]]);
	
	t_rob_head_complete = r_rob_sd_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] &
			      r_rob_ea_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] &
			      r_rob_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	
	t_rob_next_head_complete = r_rob_sd_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
				   r_rob_ea_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
				   r_rob_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
	/* the load must end the instruction: a string op's step 0 is also a cracked
	 * S_ADD (the base into T1) followed by a load, but more steps follow */
	t_upd_pair = t_rob_head.crack0 && (t_rob_head.opcode == S_ADD) &&
		     (r_rob_next_head_ptr != r_rob_tail_ptr) && is_load(t_rob_next_head.opcode) &&
		     !t_rob_next_head.crack0;
	/* the common order (rB != rD, and every D-form lhau/lwzu/lfdu...): uop0 the
	 * load (crack0), uop1 rA += d.  Retired as one too: alone, the load left its
	 * add at the head, so each update load took two retire cycles, and a snoop
	 * mark on the add replayed the whole instruction (the load again) at the
	 * shared pc.  A string op's steps after its S_ADD base never end in S_ADD,
	 * and lmw's end in a load, so this matches only the decode crack. */
	if(t_rob_head.crack0 && is_load(t_rob_head.opcode) &&
	   (r_rob_next_head_ptr != r_rob_tail_ptr) && (t_rob_next_head.opcode == S_ADD) &&
	   !t_rob_next_head.crack0)
	  begin
	     t_upd_pair = 1'b1;
	  end
	/* uop0 does not retire before uop1 is even in the ROB (in order, it is the
	 * next entry, so this waits only on allocation; an lmw step waits for its
	 * next step the same way) */
	if(t_rob_head.crack0 && ((t_rob_head.opcode == S_ADD) | is_load(t_rob_head.opcode)) &&
	   (r_rob_next_head_ptr == r_rob_tail_ptr))
	  begin
	     t_rob_head_complete = 1'b0;
	  end
	if(t_upd_pair)
	  begin
	     t_rob_head_complete = t_rob_head_complete & t_rob_next_head_complete;
	     if(t_rob_next_head.faulted)
	       begin
		  t_rob_head.faulted = 1'b1;
		  t_rob_head.data = t_rob_next_head.data;
		  t_rob_head.mmu = t_rob_next_head.mmu;
		  t_rob_head.is_bad_addr = t_rob_next_head.is_bad_addr;
		  t_rob_head.is_bus_err = t_rob_next_head.is_bus_err;
	       end
	  end
     end // always_comb
   assign w_rp_head = r_rp_head | (t_upd_pair & r_rp_next);

   

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* the initial RAT maps FPR n to physical n (bank 0): those are taken */
	     for(integer i = 0; i < N_FP_PRF_ENTRIES; i = i + 1)
	       begin
		  r_fp_prf_free[i] <= (i >= 32);
		  r_retire_fp_prf_free[i] <= (i >= 32);
	       end
	  end
	else
	  begin
	     r_fp_prf_free <= t_rat_copy ? r_retire_fp_prf_free : n_fp_prf_free;
	     r_retire_fp_prf_free <= n_retire_fp_prf_free;
	  end
     end // always_ff@ (posedge clk)



   
   /* FP free-list banked to match fp_regfile: bank0 = low half (ptr MSB=0) = fpu-arith
    * results; bank1 = high half (MSB=1) = mem-pipe FP results (loads + mtc1).  Allocate
    * the (single, per the gating) fp dst from the bank matching its producing write port
    * -- is_mem (load/mtc1) -> bank1, else (fpu arith) -> bank0 -- so the ptr MSB the
    * regfile reads by is meaningful.  Free/retire stay on the flat r_fp_prf_free vector. */
   generate
      for(genvar fpgi = 0; fpgi < N_FP_PRF_ENTRIES; fpgi = fpgi + 1)
	begin : fp_free_bank_split
	   assign w_fp_free_b0[fpgi] = (fpgi <  N_FP_PRF_ENTRIES/2) ? r_fp_prf_free[fpgi] : 1'b0;
	   assign w_fp_free_b1[fpgi] = (fpgi >= N_FP_PRF_ENTRIES/2) ? r_fp_prf_free[fpgi] : 1'b0;
	end
   endgenerate
   find_lowest_set_bit#(`LG_FP_PRF_ENTRIES) ffs_fp0(.in(w_fp_free_b0), .y(t_fp_ffs0));
   find_lowest_set_bit#(`LG_FP_PRF_ENTRIES) ffs_fp1(.in(w_fp_free_b1), .y(t_fp_ffs1));
   always_comb
     begin
	n_fp_prf_free = r_fp_prf_free;
	t_fp_b0_full = t_fp_ffs0[`LG_FP_PRF_ENTRIES];
	t_fp_b1_full = t_fp_ffs1[`LG_FP_PRF_ENTRIES];
	w_fp_dst_is_mem = (t_alloc & w_uop.fp_dst_valid) ? w_uop.is_mem :
			  (t_alloc_two & w_uop2.fp_dst_valid) ? w_uop2.is_mem : 1'b0;
	/* zero-extended into the integer-width uop/ROB register fields */
	n_fp_prf_entry = {{(`LG_PRF_ENTRIES-`LG_FP_PRF_ENTRIES){1'b0}},
			  (w_fp_dst_is_mem ? t_fp_ffs1[`LG_FP_PRF_ENTRIES-1:0] : t_fp_ffs0[`LG_FP_PRF_ENTRIES-1:0])};
	if(t_alloc & w_uop.fp_dst_valid)
	  n_fp_prf_free[n_fp_prf_entry[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	if(t_alloc_two & w_uop2.fp_dst_valid)
	  n_fp_prf_free[n_fp_prf_entry[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	if(t_free_fp_reg)
	  n_fp_prf_free[t_free_fp_reg_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	if(t_free_fp_reg_two)
	  n_fp_prf_free[t_free_fp_reg_two_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
     end


   always_ff@(posedge clk)
     begin
	r_bank_sel <= reset ? 1'b0 : ~r_bank_sel;
     end

   always_comb
     begin
	/* uop1 takes the bank_sel parity, uop2 the opposite (the two renamed dsts
	 * differ even within one bank); bank chosen by is_mem.  A store with
	 * update's dst (rA) is written by its int half: the ALU bank.  The branch
	 * queue's CTR write (is_bru with a dst: bdnz ...) uses the MEM bank's port,
	 * a stwcx.'s dst (the l1d's answer) too. */
	if((w_uop.is_mem & (!w_uop.ea_upd | w_uop.ppc[`PPC_RESV])) | w_uop.is_bru)
	  begin
	     t_gpr_ffs      = r_bank_sel ? w_ffs_mem_even : w_ffs_mem_odd;
	     t_gpr_ffs_full = r_bank_sel ? w_mem_even_full : w_mem_odd_full;
	     t_gpr_pool     = {1'b1, ~r_bank_sel};
	  end
	else
	  begin
	     t_gpr_ffs      = r_bank_sel ? w_ffs_alu_even : w_ffs_alu_odd;
	     t_gpr_ffs_full = r_bank_sel ? w_alu_even_full : w_alu_odd_full;
	     t_gpr_pool     = {1'b0, ~r_bank_sel};
	  end
	if((w_uop2.is_mem & (!w_uop2.ea_upd | w_uop2.ppc[`PPC_RESV])) | w_uop2.is_bru)
	  begin
	     t_gpr_ffs2      = r_bank_sel ? w_ffs_mem_odd : w_ffs_mem_even;
	     t_gpr_ffs2_full = r_bank_sel ? w_mem_odd_full : w_mem_even_full;
	     t_gpr_pool2     = {1'b1, r_bank_sel};
	  end
	else
	  begin
	     t_gpr_ffs2      = r_bank_sel ? w_ffs_alu_odd : w_ffs_alu_even;
	     t_gpr_ffs2_full = r_bank_sel ? w_alu_odd_full : w_alu_even_full;
	     t_gpr_pool2     = {1'b0, r_bank_sel};
	  end
     end
   
   always_comb
     begin
	n_prf_entry = t_gpr_ffs[`LG_PRF_ENTRIES-1:0];
	n_prf_entry2 = t_gpr_ffs2[`LG_PRF_ENTRIES-1:0];
     end // always_comb

   /* integer frees at retire (r9999's scheme): a GPR writer frees the register it
    * displaces (old_pdst); one whose rd is arch 0 (a flag-only writer such as
    * cmp) frees its own pdst, which nothing maps. */
   wire w_ret0 = t_retire & t_rob_head.valid_dst;
   wire w_ret0_gpr = w_ret0 & (t_rob_head.ldst != 'd0);
   wire w_ret1 = t_retire & t_retire_two & t_rob_next_head.valid_dst;
   wire w_ret1_gpr = w_ret1 & (t_rob_next_head.ldst != 'd0);
   wire [`LG_PRF_ENTRIES-1:0] w_free0 = w_ret0_gpr ? t_rob_head.old_pdst : t_rob_head.pdst;
   wire [`LG_PRF_ENTRIES-1:0] w_free1 = w_ret1_gpr ? t_rob_next_head.old_pdst : t_rob_next_head.pdst;
   /* two free ports, as the retire RAT: port 0 is the head, port 1 the second
    * retiree.  Port 1 pushes after port 0. */
   wire w_fp0_set = w_ret0;
   wire [`LG_PRF_ENTRIES-1:0] w_fp0_set_idx = w_free0;
   wire w_fp1_set = w_ret1;
   wire [`LG_PRF_ENTRIES-1:0] w_fp1_set_idx = w_free1;

   /* the integer free list: four FIFOs of free physical register numbers
    * (free_fifo.sv), one per PRF quadrant.  p[LG_PRF_ENTRIES-1] selects the
    * ALU(0)/MEM(1) half, p[0] the parity; pool index {half, parity}.  Rename pops
    * at most one register per pool per cycle (slot 2 takes the other parity);
    * retire pushes the registers it frees and commits the ones it allocated;
    * recovery (t_rat_copy) returns the in-flight allocations by moving each
    * head back to its retire head. */
   localparam N_POOL = N_PRF_ENTRIES/4;
   localparam LG_N_POOL = `LG_PRF_ENTRIES-2;

   function automatic logic [1:0] gpr_pool(input logic [`LG_PRF_ENTRIES-1:0] p);
      begin
	 gpr_pool = {p[`LG_PRF_ENTRIES-1], p[0]};
      end
   endfunction // gpr_pool

   /* after reset each pool is filled two entries a cycle (N_POOL/2 cycles; the
    * pools read empty until then, which stalls rename).  Pool entry j is
    * physical register {half, j, parity}; the ALU pools skip j < N_INT_ARCH/2,
    * p0..p(N_INT_ARCH-1): p0 is pinned, the rest are the identity reset map. */
   logic 		     r_fl_init;
   logic [LG_N_POOL-2:0]     r_fl_idx;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fl_init <= 1'b1;
	     r_fl_idx <= 'd0;
	  end
	else if(r_fl_init)
	  begin
	     r_fl_idx <= r_fl_idx + 'd1;
	     r_fl_init <= (r_fl_idx != {(LG_N_POOL-1){1'b1}});
	  end
     end // always_ff@ (posedge clk)

   /* retire's frees, as two ports (port 0 first, see w_fp0_set) */
   wire w_push0_ok = w_fp0_set & (w_fp0_set_idx != 'd0);   /* p0 is pinned */
   wire w_push1_ok = w_fp1_set & (w_fp1_set_idx != 'd0);
   wire w_pop1 = t_alloc & w_uop.dst_valid;
   wire w_pop2 = t_alloc_two & w_uop2.dst_valid;
   wire w_fl_recover = t_rat_copy;

   logic [`LG_PRF_ENTRIES-1:0] w_fl_head[3:0];
   logic 		       w_fl_empty[3:0];
   logic [LG_N_POOL:0] 	       w_fl_count[3:0];

   generate
      for(genvar q = 0; q < 4; q = q + 1)
	begin : int_fl
	   localparam logic HALF = q[1];
	   localparam logic PAR = q[0];
	   localparam integer SKIP = HALF ? 0 : (N_INT_ARCH / 2);
	   wire [LG_N_POOL-1:0] w_k0 = {r_fl_idx, 1'b0};
	   wire [LG_N_POOL-1:0] w_k1 = {r_fl_idx, 1'b1};
	   wire [LG_N_POOL-1:0] w_j0 = w_k0 + LG_N_POOL'(SKIP);
	   wire [LG_N_POOL-1:0] w_j1 = w_k1 + LG_N_POOL'(SKIP);
	   wire w_init0 = r_fl_init & (32'(w_k0) < (N_POOL - SKIP));
	   wire w_init1 = r_fl_init & (32'(w_k1) < (N_POOL - SKIP));
	   wire w_c0 = w_push0_ok & (gpr_pool(w_fp0_set_idx) == q);
	   wire w_c1 = w_push1_ok & (gpr_pool(w_fp1_set_idx) == q);
	   wire w_pop = (w_pop1 & (t_gpr_pool == q)) | (w_pop2 & (t_gpr_pool2 == q));
	   wire [1:0] w_commit = {1'b0, w_ret0 & (gpr_pool(t_rob_head.pdst) == q)} +
				 {1'b0, w_ret1 & (gpr_pool(t_rob_next_head.pdst) == q)};
	   free_fifo #(.LG_Q(LG_N_POOL), .W(`LG_PRF_ENTRIES))
	   fl (.clk(clk),
	       .reset(reset),
	       .push0(r_fl_init ? w_init0 : w_c0),
	       .push0_val(r_fl_init ? {HALF, w_j0, PAR} : w_fp0_set_idx),
	       .push1(r_fl_init ? w_init1 : w_c1),
	       .push1_val(r_fl_init ? {HALF, w_j1, PAR} : w_fp1_set_idx),
	       .pop(w_pop),
	       .commit(w_commit),
	       .recover(w_fl_recover),
	       .head_val(w_fl_head[q]),
	       .empty(w_fl_empty[q]),
	       .count(w_fl_count[q])
	       );
	end
   endgenerate

   assign w_alu_even_full = w_fl_empty[0] | r_fl_init;
   assign w_alu_odd_full  = w_fl_empty[1] | r_fl_init;
   assign w_mem_even_full = w_fl_empty[2] | r_fl_init;
   assign w_mem_odd_full  = w_fl_empty[3] | r_fl_init;
   assign w_ffs_alu_even = {1'b0, w_fl_head[0]};
   assign w_ffs_alu_odd  = {1'b0, w_fl_head[1]};
   assign w_ffs_mem_even = {1'b0, w_fl_head[2]};
   assign w_ffs_mem_odd  = {1'b0, w_fl_head[3]};



   /* the icc versions: allocated at rename, the displaced one freed at retire */
   always_comb
     begin
	n_icc_prf_free = r_icc_prf_free;
	n_retire_icc_prf_free = r_retire_icc_prf_free;
	if(t_alloc & w_uop.flags_dst_valid)
	  begin
	     n_icc_prf_free[w_icc_entry] = 1'b0;
	  end
	if(t_alloc_two & w_uop2.flags_dst_valid)
	  begin
	     n_icc_prf_free[w_icc_entry2] = 1'b0;
	  end
	if(t_retire & t_rob_head.valid_flags_dst)
	  begin
	     n_icc_prf_free[t_rob_head.old_icc_pdst] = 1'b1;
	     n_retire_icc_prf_free[t_rob_head.icc_pdst] = 1'b0;
	     n_retire_icc_prf_free[t_rob_head.old_icc_pdst] = 1'b1;
	  end
	if(t_retire & t_retire_two & t_rob_next_head.valid_flags_dst)
	  begin
	     n_icc_prf_free[t_rob_next_head.old_icc_pdst] = 1'b1;
	     n_retire_icc_prf_free[t_rob_next_head.icc_pdst] = 1'b0;
	     n_retire_icc_prf_free[t_rob_next_head.old_icc_pdst] = 1'b1;
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* versions 0..8 hold the flag registers' reset values */
	     r_icc_prf_free <= {{(N_ICC_PRF_ENTRIES-N_FLAG_REGS){1'b1}}, {N_FLAG_REGS{1'b0}}};
	     r_retire_icc_prf_free <= {{(N_ICC_PRF_ENTRIES-N_FLAG_REGS){1'b1}}, {N_FLAG_REGS{1'b0}}};
	  end
	else
	  begin
	     r_icc_prf_free <= t_rat_copy ? r_retire_icc_prf_free : n_icc_prf_free;
	     r_retire_icc_prf_free <= n_retire_icc_prf_free;
	  end
     end // always_ff@ (posedge clk)

   /* XER's files: allocated at rename, the displaced entry freed at retire
    * (as the icc versions) */
   always_comb
     begin
	n_x_prf_free = r_x_prf_free;
	n_retire_x_prf_free = r_retire_x_prf_free;
	for(integer x = 0; x < 2; x = x + 1)
	  begin
	     if(t_alloc & w_uop.dst_valid & w_uop.xdst_valid[x])
	       begin
		  n_x_prf_free[x][w_x_entry[x]] = 1'b0;
	       end
	     if(t_alloc_two & w_uop2.dst_valid & w_uop2.xdst_valid[x])
	       begin
		  n_x_prf_free[x][w_x_entry2[x]] = 1'b0;
	       end
	     if(t_retire & t_rob_head.valid_dst & t_rob_head.xdst_valid[x])
	       begin
		  n_x_prf_free[x][t_rob_head.old_xpdst[x]] = 1'b1;
		  n_retire_x_prf_free[x][t_rob_head.xpdst[x]] = 1'b0;
		  n_retire_x_prf_free[x][t_rob_head.old_xpdst[x]] = 1'b1;
	       end
	     if(t_retire & t_retire_two & t_rob_next_head.valid_dst & t_rob_next_head.xdst_valid[x])
	       begin
		  n_x_prf_free[x][t_rob_next_head.old_xpdst[x]] = 1'b1;
		  n_retire_x_prf_free[x][t_rob_next_head.xpdst[x]] = 1'b0;
		  n_retire_x_prf_free[x][t_rob_next_head.old_xpdst[x]] = 1'b1;
	       end
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	for(integer x = 0; x < 2; x = x + 1)
	  begin
	     if(reset)
	       begin
		  r_x_prf_free[x] <= {{(N_XER_PRF_ENTRIES-1){1'b1}}, 1'b0};
		  r_retire_x_prf_free[x] <= {{(N_XER_PRF_ENTRIES-1){1'b1}}, 1'b0};
	       end
	     else
	       begin
		  r_x_prf_free[x] <= t_rat_copy ? r_retire_x_prf_free[x] : n_x_prf_free[x];
		  r_retire_x_prf_free[x] <= n_retire_x_prf_free[x];
	       end
	  end
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   /* debug only: physical-register ownership invariants (silicon deadlocked on a
    * register handed out twice: mfc0 k1 and a younger li k0 both got P1) */
   always_ff@(negedge clk)
     begin
	for(integer i = 0; i < N_ICC_PRF_ENTRIES; i = i + 1)
	  begin
	     if(!reset && t_retire && t_rob_head.valid_flags_dst && (t_rob_head.old_icc_pdst == i[`LG_ICC_PRF_ENTRIES-1:0]) && r_icc_prf_free[i])
	       $display("[DBLFREE] cyc=%0d icc%0d freed while already free, retiring pc=%x", r_cycle, i, t_rob_head.pc);
	  end
	for(integer i = 0; i < N_INT_ARCH; i = i + 1)
	  begin
	     if(!reset && t_alloc && w_uop.dst_valid && (r_retire_rat[i] == n_prf_entry) && (i != 0))
	       $display("[DBLALLOC] cyc=%0d p%0d allocated to pc=%x but retire RAT maps r%0d to it", r_cycle, n_prf_entry, w_uop.pc, i);
	     if(!reset && t_alloc_two && w_uop2.dst_valid && (r_retire_rat[i] == n_prf_entry2) && (i != 0))
	       $display("[DBLALLOC] cyc=%0d p%0d allocated (slot 2) to pc=%x but retire RAT maps r%0d to it", r_cycle, n_prf_entry2, w_uop2.pc, i);
	  end
     end
`endif

   assign psr_s = 1'b0;

`ifdef VERILATOR
   logic [31:0] r_stall_dbg, r_ser_dbg;
   always_ff@(posedge clk)
     begin
	r_ser_dbg <= (reset || (r_state != WAIT_FOR_SERIALIZE_AND_RESTART)) ? 32'd0 : (r_ser_dbg + 32'd1);
     end
   always_ff@(posedge clk)
     begin
	r_stall_dbg <= (reset || t_alloc || !t_rob_empty || t_dq_empty) ? 32'd0 : (r_stall_dbg + 32'd1);
     end
   always_ff@(negedge clk)
     begin
	if(!reset && (r_state == WAIT_FOR_SERIALIZE_AND_RESTART) && (r_ser_dbg == 32'd5000))
	  begin
	     $display("[SERSTALL] cyc %0d head pc %x op %0d complete %b st_pending %b memq_empty %b", r_cycle, t_rob_head.pc, t_rob_head.opcode,
		      t_rob_head_complete, w_lsu_st_pending, memq_empty);
	  end
	if(!reset && (r_stall_dbg == 32'd5000))
	  begin
	     $display("[STALL] cyc %0d state %0d: dq head pc %x op %0d ser %b ii %b | rob_full %b uq_full %b iprf %b fprf %b ds %b",
		      r_cycle, r_state, w_uop.pc, w_uop.op, w_uop.serializing_op, (w_uop.op == II), t_rob_full, t_uq_full,
		      t_enough_iprfs, t_enough_fprfs, r_ds_done);
	  end
     end
`endif

   /* the fault status/address are recorded at the fault, never for a wrong-path
    * access (the ISS records them at the access, which is the same instruction) */
   /* (a data bus error is recorded by the L1D at its response, l1d.sv buserr_*) */
   assign mmu_fault_valid = (r_state == ARCH_FAULT) & t_rob_head.mmu.fault;
   assign mmu_fault = t_rob_head.mmu;
   /* FAR: a data fault's VA (the ROB data), an instruction fault's pc (an II's
    * data is its trap type) */
   assign mmu_fault_va = t_rob_head.is_ii ? t_rob_head.pc[31:0] : t_rob_head.data[31:0];
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && (r_state == ARCH_FAULT))
	  begin
	     $display(">>>>>>>> at cycle %0d, fault at pc %x op %0d data %02x",
		      r_cycle, t_rob_head.pc, t_rob_head.opcode, t_rob_head.data[7:0]);
	     if(t_rob_head.is_fpe)
	       begin
		  $display(">>>>>>>> unimplemented FP case (denormal, or an enabled exception): halting");
	       end
	  end
     end
`endif
`ifdef VERILATOR
   /* debug only: free-list ownership.  With the ROB empty and the core ACTIVE
    * nothing is in flight, so every physical register but p0 is either free
    * (in one pool between head and tail) or mapped in the retire RAT --
    * exactly once.  A leak, a double free or a double allocation breaks it. */
   logic [N_PRF_ENTRIES-1:0] t_dbg_rat_mapped, t_dbg_rat_dup;
   always_comb
     begin
	t_dbg_rat_mapped = 'd0;
	t_dbg_rat_dup = 'd0;
	for(integer i = 0; i < N_INT_ARCH; i = i + 1)
	  begin
	     if(r_retire_rat[i] != 'd0)
	       begin
		  t_dbg_rat_dup[r_retire_rat[i]] = t_dbg_rat_dup[r_retire_rat[i]] | t_dbg_rat_mapped[r_retire_rat[i]];
		  t_dbg_rat_mapped[r_retire_rat[i]] = 1'b1;
	       end
	  end
     end // always_comb
   wire [N_PRF_ENTRIES-1:0] w_dbg_q0 = int_fl[0].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_q1 = int_fl[1].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_q2 = int_fl[2].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_q3 = int_fl[3].fl.w_dbg_free;
   wire [N_PRF_ENTRIES-1:0] w_dbg_free_any = w_dbg_q0 | w_dbg_q1 | w_dbg_q2 | w_dbg_q3;
   always_ff@(negedge clk)
     begin
	if(!reset && !r_fl_init && t_rob_empty && (r_state == ACTIVE))
	  begin
	     for(integer i = 0; i < N_PRF_ENTRIES; i = i + 1)
	       begin
		  if((i != 0) && !w_dbg_free_any[i] && !t_dbg_rat_mapped[i])
		    begin
		       $display("[FREEOWN] cyc=%0d p%0d leaked: neither free nor mapped", r_cycle, i);
		    end
		  if(w_dbg_free_any[i] && t_dbg_rat_mapped[i])
		    begin
		       $display("[FREEOWN] cyc=%0d p%0d both free and mapped", r_cycle, i);
		    end
		  if(t_dbg_rat_dup[i])
		    begin
		       $display("[FREEOWN] cyc=%0d p%0d mapped twice in the retire RAT", r_cycle, i);
		    end
		  if((i == 0) && w_dbg_free_any[0])
		    begin
		       $display("[FREEOWN] cyc=%0d p0 is in a free pool", r_cycle);
		    end
	       end
	  end
     end
`endif

   /* the OEA state's next values: the TB/DEC ticks, the serializing writes,
    * rfi, and exception entry (interpret.cc take_exc: SRR1 = the saved MSR
    * bits + the cause; the new MSR keeps ME, IP and ILE; LE = ILE) */
   wire [1:0] w_arch_retires = {1'b0, t_retire & !is_xflush(t_rob_head.opcode) & !t_rob_head.crack0} +
	      {1'b0, t_retire_two};
   wire [31:0] w_oea_wdata = t_rob_head.data[31:0];
   always_comb
     begin
	n_msr = r_msr;
	n_srr0 = r_srr0;
	n_srr1 = r_srr1;
	n_dar = r_dar;
	n_dsisr = r_dsisr;
	n_sdr1 = r_sdr1;
	n_sprg = r_sprg;
	n_sr = r_sr;
	n_bat = r_bat;
	n_oea_pmu = r_oea_pmu;
	n_hid0 = r_hid0;
	n_hid1 = r_hid1;
	n_pir = r_pir;
	n_ear = r_ear;
	n_iabr = r_iabr;
	n_dabr = r_dabr;
`ifdef PPC_750
	n_l2cr = r_l2cr;
	n_ictc = r_ictc;
	n_thrm1 = r_thrm1;
	n_thrm2 = r_thrm2;
	n_thrm3 = r_thrm3;
`endif
	n_dec_pending = r_dec_pending;
	/* the ticks: one per instruction retired, one per exception (or one per
	 * TB_DIV of them); with TB_CYCLES, one per TB_DIV cycles */
`ifdef TB_CYCLES
	t_tb_sum = r_tb_pre + 4'd1;
`else
	t_tb_sum = r_tb_pre + 4'(w_arch_retires) + 4'(t_take_exc);
`endif
	t_tb_tick = 1'b0;
	n_tb_pre = 4'd0;
	if(TB_DIV == 1)
	  begin
	     n_tb = r_tb + 64'(w_arch_retires) + 64'(t_take_exc);
	     n_dec = r_dec - 32'(w_arch_retires) - 32'(t_take_exc);
	  end
	else
	  begin
	     t_tb_tick = (t_tb_sum >= 4'(TB_DIV));
	     n_tb_pre = t_tb_tick ? (t_tb_sum - 4'(TB_DIV)) : t_tb_sum;
	     n_tb = r_tb + 64'(t_tb_tick);
	     n_dec = r_dec - 32'(t_tb_tick);
	  end
	if(!r_dec[31] && n_dec[31])
	  begin
	     n_dec_pending = 1'b1;
	  end
	/* mtdec, mttbl, mttbu: after the instruction's own tick */
	if(t_retire && (t_rob_head.opcode == P_MTOEA))
	  begin
	     if(r_ser_id == 12'd22)
	       begin
		  n_dec = w_oea_wdata;
	       end
	     else if(r_ser_id == 12'd284)
	       begin
		  n_tb[31:0] = w_oea_wdata;
	       end
	     else if(r_ser_id == 12'd285)
	       begin
		  n_tb[63:32] = w_oea_wdata;
	       end
	  end
	if(t_ser_done && (t_rob_head.opcode == P_MTOEA))
	  begin
	     if(r_ser_id == `OEA_ID_MSR)
	       begin
		  n_msr = w_oea_wdata & MSR_MTMSR_MASK;
	       end
	     else if(r_ser_id == `OEA_ID_SRIN)
	       begin
		  n_sr[t_rob_head.srcB_val[31:28]] = w_oea_wdata;
	       end
	     else if(r_ser_id[11:10] == 2'b10)
	       begin
		  n_sr[r_ser_id[3:0]] = w_oea_wdata;
	       end
	     else if((r_ser_id >= 12'd528) && (r_ser_id <= 12'd543))
	       begin
		  n_bat[r_ser_id[3:0]] = w_oea_wdata;
	       end
	     else if((r_ser_id >= 12'd952) && (r_ser_id <= 12'd959))
	       begin
		  n_oea_pmu[r_ser_id[2:0]] = w_oea_wdata;
	       end
	     else if((r_ser_id >= 12'd272) && (r_ser_id <= 12'd275))
	       begin
		  n_sprg[r_ser_id[1:0]] = w_oea_wdata;
	       end
	     else
	       begin
		  case(r_ser_id)
		    12'd18: n_dsisr = w_oea_wdata;
		    12'd19: n_dar = w_oea_wdata;
		    12'd25: n_sdr1 = w_oea_wdata;
		    12'd26: n_srr0 = w_oea_wdata;
		    12'd27: n_srr1 = w_oea_wdata;
		    12'd282: n_ear = w_oea_wdata;
		    12'd1008: n_hid0 = w_oea_wdata;
		    12'd1009: n_hid1 = w_oea_wdata;
		    12'd1010: n_iabr = w_oea_wdata;
		    12'd1013: n_dabr = w_oea_wdata;
		    12'd1023: n_pir = w_oea_wdata;
`ifdef PPC_750
		    12'd1017: n_l2cr = {w_oea_wdata[31:1], 1'b0};
		    12'd1019: n_ictc = w_oea_wdata;
		    12'd1020: n_thrm1 = {2'b00, w_oea_wdata[29:0]};
		    12'd1021: n_thrm2 = {2'b00, w_oea_wdata[29:0]};
		    12'd1022: n_thrm3 = w_oea_wdata;
`endif
		    default:
		      begin
			 /* DEC and TB at retirement; a PVR write is ignored */
		      end
		  endcase
	       end
	  end
	if(t_ser_done && (t_rob_head.opcode == P_RFI))
	  begin
	     n_msr = (r_msr & ~MSR_SRR1_MASK) | (r_srr1 & MSR_SRR1_MASK);
	  end
	if(t_take_exc)
	  begin
	     n_srr0 = w_exc_srr0;
	     n_srr1 = (r_msr & MSR_SRR1_MASK) | w_exc_cause;
	     n_msr = r_msr & ((32'd1 << MSR_ME) | (32'd1 << MSR_IP) | (32'd1 << MSR_ILE));
	     n_msr[0] = r_msr[MSR_ILE];
	     if(w_exc_dar_v)
	       begin
		  n_dar = t_rob_head.data[31:0];
		  n_dsisr = w_exc_dsisr;
	       end
	     if(t_rob_head.is_ii && (t_rob_head.data[7:0] == `EXC_DEC))
	       begin
		  n_dec_pending = 1'b0;
	       end
	  end
     end // always_comb

`ifdef VERILATOR
   /* checkpoint resume (top.cc ckpt_reg): the OEA registers (ids 0-51, oea_vec)
    * and XER's byte count (75) */
   import "DPI-C" function int have_checkpoint();
   import "DPI-C" function int ckpt_reg(input int id);
`endif
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* the --system hand-off state (iss_main.cc): MSR[ME], DEC far off; the
	      * Mac's hard reset in the Kansas SoC (kansas rtl/soc.vh) */
	     r_msr <= `PPC_RESET_MSR;
	     r_srr0 <= 32'd0;
	     r_srr1 <= 32'd0;
	     r_dar <= 32'd0;
	     r_dsisr <= 32'd0;
	     r_sdr1 <= 32'd0;
	     r_sprg <= '0;
	     r_sr <= '0;
	     r_bat <= '0;
	     r_oea_pmu <= '0;
	     r_hid0 <= 32'd0;
	     r_hid1 <= 32'd0;
	     r_pir <= 32'd0;
	     r_ear <= 32'd0;
	     r_iabr <= 32'd0;
	     r_dabr <= 32'd0;
`ifdef PPC_750
	     r_l2cr <= 32'd0;
	     r_ictc <= 32'd0;
	     r_thrm1 <= 32'd0;
	     r_thrm2 <= 32'd0;
	     r_thrm3 <= 32'd0;
`endif
	     r_tb <= 64'd0;
	     r_tb_pre <= 4'd0;
	     r_dec <= `PPC_RESET_DEC;
	     r_dec_pending <= 1'b0;
`ifdef VERILATOR
	     /* checkpoint resume (top.cc): the OEA registers in oea_vec's layout */
	     if(have_checkpoint() != 0)
	       begin
		  r_msr <= ckpt_reg(0);
		  r_srr0 <= ckpt_reg(1);
		  r_srr1 <= ckpt_reg(2);
		  r_dar <= ckpt_reg(3);
		  r_dsisr <= ckpt_reg(4);
		  r_sdr1 <= ckpt_reg(5);
		  r_dec <= ckpt_reg(6);
		  r_tb <= {32'(ckpt_reg(8)), 32'(ckpt_reg(7))};
		  for(integer i = 0; i < 4; i = i + 1)
		    begin
		       r_sprg[i] <= ckpt_reg(9 + i);
		    end
		  r_hid0 <= ckpt_reg(13);
		  r_hid1 <= ckpt_reg(14);
		  r_pir <= ckpt_reg(15);
		  r_ear <= ckpt_reg(16);
		  r_iabr <= ckpt_reg(17);
		  r_dabr <= ckpt_reg(18);
		  r_dec_pending <= (ckpt_reg(19) != 0);
		  for(integer i = 0; i < 16; i = i + 1)
		    begin
		       r_sr[i] <= ckpt_reg(20 + i);
		       r_bat[i] <= ckpt_reg(36 + i);
		    end
	       end
`endif
	  end
	else
	  begin
	     r_msr <= n_msr;
	     r_srr0 <= n_srr0;
	     r_srr1 <= n_srr1;
	     r_dar <= n_dar;
	     r_dsisr <= n_dsisr;
	     r_sdr1 <= n_sdr1;
	     r_sprg <= n_sprg;
	     r_sr <= n_sr;
	     r_bat <= n_bat;
	     r_oea_pmu <= n_oea_pmu;
	     r_hid0 <= n_hid0;
	     r_hid1 <= n_hid1;
	     r_pir <= n_pir;
	     r_ear <= n_ear;
	     r_iabr <= n_iabr;
	     r_dabr <= n_dabr;
`ifdef PPC_750
	     r_l2cr <= n_l2cr;
	     r_ictc <= n_ictc;
	     r_thrm1 <= n_thrm1;
	     r_thrm2 <= n_thrm2;
	     r_thrm3 <= n_thrm3;
`endif
	     r_tb <= n_tb;
	     r_tb_pre <= n_tb_pre;
	     r_dec <= n_dec;
	     r_dec_pending <= n_dec_pending;
	  end
     end // always_ff@ (posedge clk)

   /* the translation state out, and the TLB flush the cycle after an SR, BAT
    * or SDR1 write or a tlbie lands (the walker restarts a walk in flight) */
   logic r_oea_tlb_flush;
   always_ff@(posedge clk)
     begin
	r_oea_tlb_flush <= !reset && t_ser_done && (t_rob_head.opcode == P_MTOEA) &&
			   ((r_ser_id[11:10] == 2'b10) || (r_ser_id == `OEA_ID_TLBIE) || (r_ser_id == 12'd25) ||
			    ((r_ser_id >= 12'd528) && (r_ser_id <= 12'd543)));
     end
   assign oea_tlb_flush = r_oea_tlb_flush;
   assign oea_msr = r_msr;
   assign oea_sr = r_sr;
   assign oea_bat = r_bat;
   assign oea_sdr1 = r_sdr1;

`ifdef VERILATOR
   /* the checker (top.cc): the committed OEA state after each retire or
    * exception cycle (the layout of top.cc oea_vec), and each exception
    * taken (the faulting pc and the vector offset) */
   import "DPI-C" function void rtl_oea_state(input bit [32*60-1:0] v);
   import "DPI-C" function void rtl_exception(input int pc, input int vec);
   wire [32*60-1:0] w_oea_vec = {n_oea_pmu, n_bat, n_sr, 32'(n_dec_pending), n_dabr, n_iabr, n_ear, n_pir,
				 n_hid1, n_hid0, n_sprg, n_tb[63:32], n_tb[31:0], n_dec, n_sdr1, n_dsisr,
				 n_dar, n_srr1, n_srr0, n_msr};
   always_ff@(posedge clk)
     begin
	if(!reset && oea && (t_retire || t_take_exc))
	  begin
	     rtl_oea_state(w_oea_vec);
	  end
	if(!reset && t_take_exc)
	  begin
	     rtl_exception(int'(t_rob_head.pc[31:0]), int'(w_exc_vec));
	  end
     end
`endif

   decode_ppc dec0 (
		    .oea(oea),
		    .msr_pr(r_msr[MSR_PR]),
		    .msr_fp(r_msr[MSR_FP]),
		    .msr_le(r_msr[0]),
		    .irq(w_irq),
		    .irq_ext(w_ext_irq),
		    .xflush(r_xflush_pend),   /* somerset: no delay slots (and no loop through the crack) */
		    .xflush_op(w_xflush_op),
		    .iacc_exc(insn.tlb_miss | insn.bad_va),
		    .iacc_mmu(insn.mmu),
		    .iacc_err(1'b0),
		    .insn(insn.data),
		    .pc(insn.pc),
		    .insn_pred(insn.pred),
		    .bpu_idx(insn.bpu_idx),
		    .insn_pred_target(insn.pred_target),
`ifdef ENABLE_CYCLE_ACCOUNTING
		    .fetch_cycle(insn.fetch_cycle),
`endif
		    .uop(t_dec_uop),
		    .uop_b(t_dec_uop_b),
		    .crack(w_dec0_crack),
		    .multi(w_dec0_multi),
		    .seq_k(r_seq_k),
		    .xer_bc(r_xer_bc),
		    .str(w_dec0_str),
		    .str_last(w_dec0_str_last),
		    .str_drain(w_dec0_str_drain));

   decode_ppc dec1 (
		    .oea(oea),
		    .msr_pr(r_msr[MSR_PR]),
		    .msr_fp(r_msr[MSR_FP]),
		    .msr_le(r_msr[0]),
		    .irq(w_irq),
		    .irq_ext(w_ext_irq),
		    .xflush(r_xflush_pend),   /* somerset: no delay slots (and no loop through the crack) */
		    .xflush_op(w_xflush_op),
		    .iacc_exc(insn_two.tlb_miss | insn_two.bad_va),
		    .iacc_mmu(insn_two.mmu),
		    .iacc_err(1'b0),
		    .insn(insn_two.data),
		    .pc(insn_two.pc),
		    .insn_pred(insn_two.pred),
		    .bpu_idx(insn_two.bpu_idx),
		    .insn_pred_target(insn_two.pred_target),
`ifdef ENABLE_CYCLE_ACCOUNTING
		    .fetch_cycle(insn_two.fetch_cycle),
`endif
		    .uop(t_dec_uop2),
		    .uop_b(t_dec_uop2_b),
		    .crack(w_dec1_crack),
		    .multi(w_dec1_multi),
		    .seq_k(6'd0),
		    .xer_bc(7'd0),
		    .str(),
		    .str_last(),
		    .str_drain());


   
   logic t_push_1, t_push_2;
   
   always_comb
     begin
	t_any_complete = t_complete_valid_1 | t_complete_valid_2 | t_complete_valid_3 | core_mem_rsp_valid;
	t_push_1 = t_alloc && !t_fold_uop;
	t_push_2 = t_alloc_two && !t_fold_uop2;
     end

   
   
   logic [319:0] w_dbg_exec_snap;

   exec e (
	   .dbg_exec_snap(w_dbg_exec_snap),
	   .clk(clk), 
	   .reset(reset),
	   .core_fpf0_we(core_fpf0_we),
	   .core_fpf0(core_fpf0),
	   .core_fpf1_we(core_fpf1_we),
	   .core_fpf1(core_fpf1),

	   .divide_ready(t_divide_ready),
`ifdef VERILATOR
	   .clear_cnt(r_clear_cnt),
`endif
	   .ds_done(r_ds_done),
	   .flag_rrat(w_flag_rrat),
	   .xso_rrat(w_xso_rrat),
	   .oea(oea),
	   .oea_rdata(w_oea_rdata),
	   .sr_file(r_sr),
	   .restart_complete(t_restart_complete),
	   .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	   .head_of_rob_ptr(head_of_rob_ptr),
	   .nonspec_rob_ptr_valid(nonspec_rob_ptr_valid),
	   .nonspec_rob_ptr(nonspec_rob_ptr),
	   .mq_wait(mq_wait),
	   .uq_wait(uq_wait),
	   .fp_uq_wait(fp_uq_wait),
	   .br_uq_wait(br_uq_wait),
	   .dbg_memop_idx(dbg_trace_index[`LG_ROB_ENTRIES-1:0]),
	   .dbg_memop_pc(w_dbg_memop_pc),
	   .uq_full(t_uq_full),
	   .uq_next_full(t_uq_next_full),
	   .uq_uop(t_push_1 ? t_alloc_uop : t_alloc_uop2),
	   .uq_uop_two(t_alloc_uop2),	   
	   .uq_push(t_push_1 || (!t_push_1 && t_push_2)),
	   .uq_push_two(t_push_2 && t_push_1),
	   	   
	   .complete_bundle_1(t_complete_bundle_1),
	   .complete_valid_1(t_complete_valid_1),
	   .ea_complete_valid(t_ea_complete_valid),
	   .ea_complete_ptr(t_ea_complete_ptr),
	   .complete_bundle_2(t_complete_bundle_2),
	   .complete_valid_2(t_complete_valid_2),
	   .complete_bundle_3(t_complete_bundle_3),
	   .complete_valid_3(t_complete_valid_3),

	   .mem_req(t_mem_req),
	   .mem_req_valid(t_mem_req_valid),
	   .mem_req_ack(core_mem_req_ack),
	   .core_store_data_ptr_valid(t_core_store_data_ptr_valid),
	   .core_store_data_ptr(t_core_store_data_ptr),
	   .mem_rsp_dst_ptr_in(core_mem_rsp.dst_ptr),
	   .mem_rsp_dst_valid_in(core_mem_rsp.dst_valid),
	   .mem_rsp_fp_dst_in(core_mem_rsp.fp_dst),
	   .mem_rsp_fp_sgl(core_mem_rsp.fp_sgl),
	   .mem_rsp_fp_hi(core_mem_rsp.fp_hi),
	   .mem_rsp_fp_pres(core_mem_rsp.fp_pres),
	   .mem_rsp_load_data(core_mem_rsp.data),
	   .mem_rsp_rob_ptr(core_mem_rsp.rob_ptr),
	   .mem_rsp_faulted(core_mem_rsp.bad_addr | core_mem_rsp.bus_err | core_mem_rsp.mmu.fault),
	   .mem_rsp_valid(core_mem_rsp_valid_in),
	   .mem_rsp_lsu_hold(core_mem_rsp.lsu_hold),
	   .mem_rsp_lsu_idx(core_mem_rsp.lsu_idx),
	   .mem_rsp_partial(core_mem_rsp.partial),
	   .mem_blk_valid(core_mem_blk_valid),
	   .mem_blk_code(core_mem_rsp.blk),
	   .mem_blk_st(core_mem_rsp.blk_st),
	   .mem_wake_valid(core_mem_wake_valid),
	   .mem_tlb_busy(tlb_busy),
	   .lsu_st_pending(w_lsu_st_pending),
	   .mem_st_done_valid(core_mem_st_done_valid),
	   .mem_st_done_idx(core_mem_st_done_idx),
	   .lsu_sb(lsu_sb),
	   .restart_color(restart_color),
	   .mem_color_pending(w_exec_color_pending),
	   .retired_rob_ptr_valid(retired_rob_ptr_valid),
	   .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	   .retired_rob_ptr(retired_rob_ptr),
	   .retired_rob_ptr_two(retired_rob_ptr_two)
	   );


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_dq_head_ptr <= 'd0;
	     r_dq_next_head_ptr <= 'd1;
	     r_dq_next_tail_ptr <= 'd1;
	     r_dq_tail_ptr <= 'd0;
	     r_dq_cnt <= 'd0;
	     r_seq_k <= 6'd0;
	  end
	else
	  begin
	     r_seq_k <= t_clr_rob ? 6'd0 : n_seq_k;
	     r_dq_head_ptr <= t_clr_rob ? 'd0 :n_dq_head_ptr;
	     r_dq_tail_ptr <= t_clr_rob ? 'd0 :n_dq_tail_ptr;	     
	     r_dq_next_head_ptr <= t_clr_rob ? 'd1 : n_dq_next_head_ptr;
	     r_dq_next_tail_ptr <= t_clr_rob ? 'd1 : n_dq_next_tail_ptr;
	     r_dq_cnt <= t_clr_rob ? 'd0 : n_dq_cnt;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_push_dq_one)
	  begin
	     r_dq[r_dq_tail_ptr[`LG_DQ_ENTRIES-1:0]] <= t_dq_push_uop;
	  end
	if(t_push_dq_two)
	  begin
	     r_dq[r_dq_next_tail_ptr[`LG_DQ_ENTRIES-1:0]] <= t_dq_push_uop2;
	  end
     end

   always_ff@(negedge clk)
     begin
	//if(t_push_dq_one)
	//$display("decoded %x to uop %d", t_dec_uop.pc, t_dec_uop.op);
	//if(t_push_dq_two)
	//$display("decoded %x to uop %d", t_dec_uop2.pc, t_dec_uop2.op);

    	if(insn_ack && insn_ack_two && 1'b0)
    	  begin
    	     $display("ack two insns in cycle %d, valid %b, %b, pc %x %x",
    		      r_cycle, insn_valid, insn_valid_two,
   		      insn.pc, insn_two.pc);
    	  end
    	else if(insn_ack && !insn_ack_two && 1'b0)
    	  begin
    	     $display("ack one insn in cycle %d, valid %b, pc %x ",
    		      r_cycle, insn_valid,
    		      insn.pc);
    	  end
     end
   
   /* stwcx. without the reservation: no store, only its int half (CR0 EQ = 0) */
   function automatic uop_t dq_head_uop(input uop_t u, input logic resv);
      dq_head_uop = u;
      if(u.ppc[`PPC_RESV] & u.ea_upd & !resv)
	begin
	   dq_head_uop.op = P_STWCX;
	   dq_head_uop.is_mem = 1'b0;
	   dq_head_uop.is_store = 1'b0;
	   dq_head_uop.ea_upd = 1'b0;
	end
   endfunction // dq_head_uop

   /* the decode-queue head uops read only flops, so they are wires, not part of
    * the always_comb below: that block reads t_alloc / t_clr_dq, the alloc block
    * reads the head uop, and a default-then-overwrite in either one woke the
    * other forever at one timestamp in XSIM (a combinational ping-pong Verilator
    * never reports) */
   assign w_uop = dq_head_uop(r_dq[r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]], r_resv);
   assign w_uop2 = r_dq[r_dq_next_head_ptr[`LG_DQ_ENTRIES-1:0]];

   always_comb
     begin
	t_push_dq_one = 1'b0;
	t_push_dq_two = 1'b0;
	n_dq_tail_ptr = r_dq_tail_ptr;
	n_dq_head_ptr = r_dq_head_ptr;
	n_dq_next_head_ptr = r_dq_next_head_ptr;
	n_dq_next_tail_ptr = r_dq_next_tail_ptr;
	
	t_dq_empty = (r_dq_tail_ptr == r_dq_head_ptr);
	t_dq_next_empty = (r_dq_tail_ptr == r_dq_next_head_ptr);
	
	t_dq_full = (r_dq_tail_ptr[`LG_DQ_ENTRIES-1:0] == r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]) && (r_dq_tail_ptr != r_dq_head_ptr);

	t_dq_next_full = (r_dq_next_tail_ptr[`LG_DQ_ENTRIES-1:0] == r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]) && (r_dq_next_tail_ptr != r_dq_head_ptr);
	
	n_dq_cnt = r_dq_cnt;
		
	t_dq_push_uop = t_dec_uop;
	t_dq_push_uop2 = w_dec0_crack ? t_dec_uop_b : t_dec_uop2;
	n_seq_k = r_seq_k;
	/* lmw/stmw: the access for rD + k at d + 4k; all but r31's leave the
	 * instruction unretired (crack0).  dcbz: zero (srcB) at word k */
	if(w_dec0_multi && !w_dec0_str)
	  begin
	     t_dq_push_uop.dst = t_dec_uop.dst + {{(`LG_PRF_ENTRIES-5){1'b0}}, r_seq_k[4:0]};
	     t_dq_push_uop.srcB = t_dec_uop.ppc[`PPC_DCBZ] ? t_dec_uop.srcB :
				  (t_dec_uop.srcB + {{(`LG_PRF_ENTRIES-5){1'b0}}, r_seq_k[4:0]});
	     t_dq_push_uop.imm = t_dec_uop.imm + {9'd0, r_seq_k[4:0], 2'b00};
	  end
	if(w_dec0_multi)
	  begin
	     t_dq_push_uop.crack0 = !w_seq_last;
	  end
	if(t_clr_dq)
	  begin
	     n_dq_tail_ptr = 'd0;
	     n_dq_head_ptr = 'd0;
	     n_dq_next_head_ptr = 'd1;
	     n_dq_next_tail_ptr = 'd1;
	     n_dq_cnt = 'd0;
	     n_seq_k = 6'd0;
	  end
	else
	  begin
	     if(insn_valid && w_dec0_multi)
	       begin
		  /* the lmw/stmw sequencer: one access per cycle.  Held (a full queue,
		   * a serializing op, lswx/stswx draining), it pushes nothing: the
		   * branches below would push the step without acking it */
		  if(!t_dq_full && !r_oldest_first_pending && !w_str_hold)
		    begin
		       t_push_dq_one = 1'b1;
		       n_dq_tail_ptr = r_dq_tail_ptr + 'd1;
		       n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd1;
		       n_dq_cnt = n_dq_cnt + 'd1;
		       n_seq_k = w_seq_last ? 6'd0 : (r_seq_k + 6'd1);
		    end
	       end
	     else if(insn_valid && w_dec0_crack && !t_dq_full && !t_dq_next_full && !r_oldest_first_pending)
	       begin
		  /* one cracked instruction: its two uops */
		  t_push_dq_one = 1'b1;
		  t_push_dq_two = 1'b1;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd2;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd2;
		  n_dq_cnt = n_dq_cnt + 'd2;
	       end
	     else if(insn_valid && !w_dec0_crack && !t_dq_full &&
		     !(!t_dq_next_full && insn_valid_two && !w_dec1_crack && !w_dec1_multi) &&
		     !r_oldest_first_pending)
	       begin
		  //push one instruction (a cracked second one waits)
		  t_push_dq_one = 1'b1;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd1;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd1;
		  n_dq_cnt = n_dq_cnt + 'd1;
	       end
	     else if(insn_valid && !w_dec0_crack && !t_dq_full && !t_dq_next_full && insn_valid_two && !w_dec1_crack &&
		     !w_dec1_multi && !r_oldest_first_pending)
	       begin
		  //push two instructions
		  t_push_dq_one = 1'b1;
		  t_push_dq_two = 1'b1;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd2;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd2;
		  n_dq_cnt = n_dq_cnt + 'd2;
	       end

	     if(t_alloc && !t_alloc_two)
	       begin
		  n_dq_head_ptr = r_dq_head_ptr + 'd1;
		  n_dq_next_head_ptr = r_dq_next_head_ptr + 'd1;
		  n_dq_cnt = n_dq_cnt - 'd1;
	       end
	     else if(t_alloc && t_alloc_two)
	       begin
		  n_dq_head_ptr = r_dq_head_ptr + 'd2;
		  n_dq_next_head_ptr = r_dq_next_head_ptr + 'd2;
		  n_dq_cnt = n_dq_cnt - 'd2;
	       end
	  end
     end // always_comb
   

   assign t_next_head_br = t_retire_two & t_rob_next_head.is_br;

`ifdef PIPETRACE
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(t_alloc)
	       begin
		  pt_alloc({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]});
	       end
	     if(t_alloc & t_alloc_two)
	       begin
		  pt_alloc({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]});
	       end
	  end
     end // always_ff@ (negedge clk)
`endif

   /* top-down slot classification, shared by the TOPDOWN DPI and the HW_TOPDOWN
    * counters (reason codes in the TOPDOWN comment below) */
   wire [1:0] w_td_avail = t_dq_empty ? 2'd0 : (t_dq_next_empty ? 2'd1 : 2'd2);
   logic [2:0] t_td_be0, t_td_be1;
   always_comb
     begin
	t_td_be0 = 3'd0;
	t_td_be1 = 3'd0;
	if((w_td_avail != 2'd0) & !t_alloc)
	  begin
	     t_td_be0 = t_rob_full ? 3'd1 :
			t_uq_full ? 3'd2 :
			!(t_enough_iprfs & t_enough_fprfs) ? 3'd3 :
			r_oldest_first_pending ? 3'd4 :
			r_pending_fault ? 3'd5 : 3'd6;
	  end
	if((w_td_avail == 2'd2) & t_alloc & !t_alloc_two)
	  begin
	     t_td_be1 = t_rob_next_full ? 3'd1 :
			t_uq_next_full ? 3'd2 :
			!(t_enough_next_iprfs & t_enough_next_fprfs) ? 3'd3 :
			((w_uop.is_br & w_uop2.is_br) | w_uop.oldest_first | w_uop2.oldest_first | w_uop2.serializing_op) ? 3'd7 : 3'd6;
	  end
     end // always_comb
`ifdef TOPDOWN
   /* TOP-DOWN accounting (Verilator-only; +define+TOPDOWN, top.cc --topdown).  The
    * allocation stage is the dispatch point: 2 slots per cycle.  Each cycle report
    * the state, how many uops the decode queue OFFERS (0/1/2), how many allocated
    * and retired, and WHY an offered slot did not allocate:
    *   1 ROB full  2 uop queue full  3 PRF/FP free list short
    *   4 oldest-first pending  5 pending fault  6 other  7 pairing rule (slot 1 only:
    *   two branches, oldest-first or serializing second uop)
    * top.cc turns that into retiring / bad speculation / frontend / backend. */
   import "DPI-C" function void topdown_cycle(input int st, input int avail, input int nalloc,
					      input int nret, input int be0, input int be1);
   /* per-uop stage stamps: allocation here, scheduler entry / issue in exec.sv,
    * joined in top.cc by rob index at retirement */
   import "DPI-C" function void topdown_uop(input int ev, input int rob_ptr);
   import "DPI-C" function void topdown_retire_uop(input int rob_ptr, input longint alloc_c,
						   input longint complete_c, input longint retire_c,
						   input int is_br, input int is_store);
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(t_alloc)
	       begin
		  topdown_uop(0, {{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]});
	       end
	     if(t_alloc & t_alloc_two)
	       begin
		  topdown_uop(0, {{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]});
	       end
	     if(t_retire)
	       begin
		  topdown_retire_uop({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]},
				     t_rob_head.alloc_cycle, t_rob_head.complete_cycle, r_cycle,
				     {31'd0, t_rob_head.is_br}, {31'd0, t_rob_head.is_store});
	       end
	     if(t_retire & t_retire_two)
	       begin
		  topdown_retire_uop({{(32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]},
				     t_rob_next_head.alloc_cycle, t_rob_next_head.complete_cycle, r_cycle,
				     {31'd0, t_rob_next_head.is_br}, {31'd0, t_rob_next_head.is_store});
	       end
	  end
     end // always_ff
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     topdown_cycle({27'd0, r_state}, {30'd0, w_td_avail},
			   t_alloc ? (t_alloc_two ? 32'd2 : 32'd1) : 32'd0,
			   t_retire ? (t_retire_two ? 32'd2 : 32'd1) : 32'd0,
			   {29'd0, t_td_be0}, {29'd0, t_td_be1});
	  end
     end // always_ff
`endif

`ifdef HW_TOPDOWN
   /* HW_TOPDOWN: the TOPDOWN accounting above as synthesizable counters, so the
    * board can measure it (Kodiak reads them over AXI).  pmu_sel picks one,
    * pmu_value is that counter one cycle later (core_l1d_l1i adds a stage).
    * The events are flopped first (r_td_*) so each 48-bit adder sees only
    * flops, not the allocation logic.
    *   0 cycles                     1 uops retired        2 uops allocated
    *   3 frontend-latency slots (ACTIVE, nothing offered: 2 per cycle)
    *   4 frontend-bandwidth slots (ACTIVE, one offered: 1 per cycle)
    *   5..11 offered-but-not-allocated slots by reason 1..7 (ROB full, uop queue
    *         full, free list short, oldest-first pending, pending fault, other,
    *         pairing rule)
    *   12 cycles outside ACTIVE (restart, drain, traps, serialization)
    *   13..15 read 0 */
   localparam N_PMU = 13;
   logic [47:0] r_pmu[N_PMU-1:0];
   logic [1:0] 	r_td_avail, r_td_nalloc, r_td_nret;
   logic [2:0] 	r_td_be0, r_td_be1;
   logic 	r_td_active;
   logic [1:0] 	t_pmu_inc[N_PMU-1:0];
   logic [47:0] r_pmu_value;
   assign pmu_value = r_pmu_value;
   always_ff@(posedge clk)
     begin
	r_td_active <= (r_state == ACTIVE);
	r_td_avail <= w_td_avail;
	r_td_nalloc <= t_alloc ? (t_alloc_two ? 2'd2 : 2'd1) : 2'd0;
	r_td_nret <= t_retire ? (t_retire_two ? 2'd2 : 2'd1) : 2'd0;
	r_td_be0 <= t_td_be0;
	r_td_be1 <= t_td_be1;
     end // always_ff
   always_comb
     begin
	t_pmu_inc[0] = 2'd1;
	t_pmu_inc[1] = r_td_nret;
	t_pmu_inc[2] = r_td_nalloc;
	t_pmu_inc[3] = (r_td_active & (r_td_avail == 2'd0)) ? 2'd2 : 2'd0;
	t_pmu_inc[4] = (r_td_active & (r_td_avail == 2'd1)) ? 2'd1 : 2'd0;
	for(integer k = 1; k < 8; k = k + 1)
	  begin
	     /* be0 is set only when nothing allocated, be1 only when one did: at
	      * most one of them names a reason in a cycle */
	     t_pmu_inc[4 + k] = !r_td_active ? 2'd0 :
				(r_td_be0 == k[2:0]) ? r_td_avail :
				(r_td_be1 == k[2:0]) ? 2'd1 : 2'd0;
	  end
	t_pmu_inc[12] = r_td_active ? 2'd0 : 2'd1;
     end // always_comb
   always_ff@(posedge clk)
     begin
	for(integer k = 0; k < N_PMU; k = k + 1)
	  begin
	     r_pmu[k] <= reset ? 48'd0 : (r_pmu[k] + {46'd0, t_pmu_inc[k]});
	  end
	r_pmu_value <= (pmu_sel < N_PMU) ? r_pmu[pmu_sel] : 48'd0;
     end // always_ff
`else
   assign pmu_value = 48'd0;
`endif

`ifdef FORMAL
   // cover: can the BMC reach a committed Reserved Instruction (the P-mode-hazard gate)?
   always_ff@(posedge clk)
     if(!reset)
       cover((r_state == ARCH_FAULT) && t_rob_head.is_ii);
`endif




`ifdef FORMAL_ROBWR_MON
   /* ------------------------------------------------------------------------
    * ROB write-integrity monitor (2026-09-05).  Three field-writers exist
    * (bundle_1, bundle_2, core_mem_rsp) across two always_ff blocks with
    * independent pointer fanouts.  Prove, in RTL, that
    *   [0] the two exec bundles never target the same slot in one cycle,
    *   [1] bundle_1 never writes a slot already marked complete,
    *   [2] bundle_2 never writes a slot already marked complete,
    *   [3] a mem response never completes an already-complete slot,
    *   [4] a mem response never collides with an exec bundle on one slot.
    * If these PROVE, a ring row with foreign fields (wr_echo mismatch) can only
    * be a physical mis-latch, never a logical double/misdirected write.
    * ENV: core_mem_rsp is a free input at -top core; a scoreboard tracks
    * outstanding request rob_ptrs and r_fml_env_ok goes 0 forever on any
    * response to a non-outstanding slot -- all bads are gated by it, so the
    * proof quantifies only over protocol-legal environments.
    * ---------------------------------------------------------------------- */
`ifdef FORMAL_ROBWR_PORTS
   output logic [4:0] fml_robwr_badv;
   output logic [2:0] fml_robwr_act;
`endif
   logic [N_ROB_ENTRIES-1:0] r_fml_out;
   logic r_fml_env_ok;
   logic [4:0] r_fml_badv;
   logic [2:0] r_fml_act;
   wire [`LG_ROB_ENTRIES-1:0] w_fml_p1 = t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0];
   wire [`LG_ROB_ENTRIES-1:0] w_fml_p2 = t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0];
   wire [`LG_ROB_ENTRIES-1:0] w_fml_pm = core_mem_rsp.rob_ptr[`LG_ROB_ENTRIES-1:0];
   wire w_fml_rsp_legal = core_mem_rsp_valid & r_fml_out[w_fml_pm];
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fml_out <= 'd0;
	     r_fml_env_ok <= 1'b1;
	     r_fml_badv <= 5'd0;
	     r_fml_act <= 3'd0;
	  end
	else
	  begin
	     if(t_clr_rob)
	       begin
		  r_fml_out <= 'd0;
	       end
	     else
	       begin
		  if(core_mem_req_valid & core_mem_req_ack)
		    begin
		       r_fml_out[core_mem_req.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;
		    end
		  if(core_mem_rsp_valid)
		    begin
		       r_fml_out[w_fml_pm] <= 1'b0;
		    end
	       end
	     if(core_mem_rsp_valid & !r_fml_out[w_fml_pm])
	       begin
		  r_fml_env_ok <= 1'b0;
	       end
	     /* a response is only protocol-legal THIS cycle if it targets an
	      * outstanding request; the sticky env_ok covers history, the
	      * combinational term covers the violating cycle itself. */
	     if(r_fml_env_ok)
	       begin
		  r_fml_badv[0] <= r_fml_badv[0] | (t_complete_valid_1 & t_complete_valid_2 & (w_fml_p1 == w_fml_p2));
		  r_fml_badv[1] <= r_fml_badv[1] | (t_complete_valid_1 & r_rob_complete[w_fml_p1]);
		  r_fml_badv[2] <= r_fml_badv[2] | (t_complete_valid_2 & r_rob_complete[w_fml_p2]);
		  r_fml_badv[3] <= r_fml_badv[3] | (w_fml_rsp_legal & r_rob_complete[w_fml_pm]);
		  r_fml_badv[4] <= r_fml_badv[4] | (w_fml_rsp_legal &
						    ((t_complete_valid_1 & (w_fml_p1 == w_fml_pm)) |
						     (t_complete_valid_2 & (w_fml_p2 == w_fml_pm))));
	       end
	     r_fml_act[0] <= r_fml_act[0] | t_complete_valid_1;
	     r_fml_act[1] <= r_fml_act[1] | t_complete_valid_2;
	     r_fml_act[2] <= r_fml_act[2] | (core_mem_rsp_valid & r_fml_env_ok & r_fml_out[w_fml_pm]);
	  end
     end // always_ff
`ifdef FORMAL_ROBWR_PORTS
   assign fml_robwr_badv = r_fml_badv;
   assign fml_robwr_act = r_fml_act;
`endif
`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(|r_fml_badv)
	  begin
	     $display("[ROBWR-BAD] cyc=%0d badv=%b", r_cycle, r_fml_badv);
	     $stop();
	  end
     end
`endif
`endif //  FORMAL_ROBWR_MON

endmodule
