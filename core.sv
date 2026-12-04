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
import "DPI-C" function int check_insn_bytes(input longint pc, input int data);
/* the co-sim checker's copy of the FP retire RAT (top.cc: the FP register compare) */
import "DPI-C" function void fp_rrat_wr(input int arch, input int preg);


`endif

module core(clk,
`ifdef FORMAL_ROBWR_PORTS
	    fml_robwr_badv,
	    fml_robwr_act,
`endif
`ifdef FORMAL_RETIRE_PORTS
	    fml_ret_bad,
	    fml_ret_act,
	    fml_ret_badv,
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
	    head_of_rob_has_delay_slot,
	    next_head_of_rob_ptr,
	    head_of_rob_ds_committable,
	    resume,
	    memq_empty,
	    drain_ds_complete,
	    dead_rob_mask,
	    resume_pc,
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
	    restart_npc,
	    restart_npc_valid,
	    restart_src_pc,
	    restart_src_is_indirect,
	    restart_valid,
	    restart_ack,
	    core_mem_req_ack,
	    core_mem_req,
	    core_mem_req_valid,

	    
	    core_mem_rsp,
	    core_mem_rsp_valid,
	    core_mem_blk_valid,
	    core_mem_wake_valid,
	    core_mem_st_done_valid,
	    core_mem_st_done_idx,
	    snp_done,
	    snp_line,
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
	    retire_y_valid,
	    retire_y_data,
	    retire_fp_reg_ptr,
	    retire_fp_reg_data,
	    retire_fp_reg_valid,
	    retire_fp_reg_two_ptr,
	    retire_fp_reg_two_data,
	    retire_fp_reg_two_valid,
	    retire_fcr_reg_ptr,
	    retire_fcr_reg_data,
	    retire_fcr_reg_valid,
	    retire_fcr_reg_two_ptr,
	    retire_fcr_reg_two_data,
	    retire_fcr_reg_two_valid,
	    retire_valid,
	    retire_two_valid,
	    retire_delay_slot,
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
	    irl,
	    trap_taken,
	    trap_taken_tt,
	    trap_taken_pc,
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
	    mmu_ctrl_nf,
	    mmu_fault_valid,
	    mmu_fault,
	    mmu_fault_va,
	    tlb_busy,
	    psr_s);

   input logic clk;
   input logic reset;
    
   
   output logic head_of_rob_ptr_valid;
   output logic [`LG_ROB_ENTRIES-1:0] head_of_rob_ptr;
   output logic			      head_of_rob_has_delay_slot;
   output logic [`LG_ROB_ENTRIES-1:0] next_head_of_rob_ptr;
   output logic			      head_of_rob_ds_committable;
   input logic resume;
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
   /* SPARC jmpl;rett: the restart is into a delay slot -- after the one
    * instruction at restart_pc, fetch continues at restart_npc (the rett target) */
   output logic [(`M_WIDTH-1):0] restart_npc;
   output logic 		 restart_npc_valid;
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
   input logic 	 core_mem_rsp_valid;
   input logic 	 core_mem_blk_valid;   /* LSU block code (core_mem_rsp.blk/lsu_idx) */
   input logic 	 core_mem_wake_valid;  /* LSU wakeup (core_mem_rsp.lsu_idx) */
   input logic 	 core_mem_st_done_valid;   /* LSU plain store written */
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] core_mem_st_done_idx;
   input logic	 snp_done;                 /* a DMA snoop has completed (l2.sv snoop_done) */
   input logic [7:0] snp_line;             /* its line's PA[11:4] */
   output 	 lsu_sb_t lsu_sb;          /* LSU -> l1d store-buffer view */
   output logic	 restart_color;            /* current restart color (to the l1d) */
   input logic [1:0] mem_color_busy;       /* l1d: a memory op of color c is still in flight */
   input logic       mem_quiet;            /* l1d: nothing accepted is still in flight */

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_ptr;   /* flat windowed arch index */
   output logic [`M_WIDTH-1:0]		  retire_reg_data;
   output logic 			  retire_reg_valid;

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_two_ptr;
   output logic [`M_WIDTH-1:0]		  retire_reg_two_data;
   output logic 			  retire_reg_two_valid;
   /* SPARC Y (the HILO rename), for the co-sim: ROB data[63:32] of a Y writer */
   output logic 			  retire_y_valid;
   output logic [31:0]			  retire_y_data;
   /* FP and FCR architectural writes, for the co-sim.  retire_reg_valid tests
    * only valid_dst, so an FP register write was invisible to the checker --
    * every FP value bug stayed silent until it leaked through an mfc1/swc1.
    * rob_entry_t.data already carries the FP result (complete_bundle_2 writes
    * it), and for a compare data[7:0] is the condition-code vector. */
   output logic [4:0] 		  retire_fp_reg_ptr;
   output logic [`FP_WIDTH-1:0] 	  retire_fp_reg_data;
   output logic 		  retire_fp_reg_valid;
   output logic [4:0] 		  retire_fp_reg_two_ptr;
   output logic [`FP_WIDTH-1:0] 	  retire_fp_reg_two_data;
   output logic 		  retire_fp_reg_two_valid;
   output logic [4:0] 		  retire_fcr_reg_ptr;
   output logic [`M_WIDTH-1:0] 	  retire_fcr_reg_data;
   output logic 		  retire_fcr_reg_valid;
   output logic [4:0] 		  retire_fcr_reg_two_ptr;
   output logic [`M_WIDTH-1:0] 	  retire_fcr_reg_two_data;
   output logic 		  retire_fcr_reg_two_valid;
   
   output logic 			  retire_valid;
   output logic 			  retire_two_valid;
   
   output logic 			  retire_delay_slot;
   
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
   /* the external interrupt request level (sun4m interrupt controller), 0 = none */
   input logic [3:0] 			  irl;
   /* a trap was taken this cycle (tt, the trapped pc): the harness steps the
    * checker into an interrupt with it */
   output logic 			  trap_taken;
   output logic [7:0] 			  trap_taken_tt;
   output logic [31:0] 			  trap_taken_pc;
   output logic 			  got_ud;
   output logic 			  got_bad_addr;
   output logic [`LG_ROB_ENTRIES:0] 	  inflight;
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
   /* MCR.NF (mmu.sv): a data-access fault is recorded but not trapped -- the
    * faulting instruction is skipped (w_nf_skip) */
   input logic 				  mmu_ctrl_nf;
   /* a trap on an SRMMU fault: the walker records it in its fault status and
    * address registers */
   output logic 			  mmu_fault_valid;
   output mmu_fault_t 			  mmu_fault;
   output logic [31:0] 			  mmu_fault_va;
   /* a dtlb walk is pending: BLK_TLB loads/stores wait it out in the LSU */
   input logic 				  tlb_busy;
   /* PSR.S, committed: the L1I's ASI (0x8/0x9) for the itlb's permission check
    * (it changes only at a trap or a serializing rett/wrpsr, both restart fetch) */
   output logic 			  psr_s;

   /* the trapping instruction's pc (error-mode halt reports it as epc) */
   logic [`M_WIDTH-1:0]			  r_epc, n_epc;

   localparam N_PRF_ENTRIES = (1<<`LG_PRF_ENTRIES);
   localparam N_FP_PRF_ENTRIES = (1<<`LG_FP_PRF_ENTRIES);   /* machine.vh: a bank holds 16 arch pairs + the ROB */
   localparam N_INT_ARCH = `N_INT_ARCH_REGS;

   /* the physical register holding arch register a at reset.  The PRF is two
    * clusters (prf_pool_split: ALU = the low half, MEM = the high half) and a
    * writer allocates from its own, so the arch registers are split between
    * them: identity-mapping all 136 would fill the ALU cluster and starve it. */
   /* the flat arch register index (0..N_INT_ARCH-1) rides in PRF-width uop fields;
    * narrow it to index the integer RATs */
   localparam LG_N_INT_ARCH = $clog2(`N_INT_ARCH_REGS);
   function automatic logic [LG_N_INT_ARCH-1:0] arch_idx(input logic [`LG_PRF_ENTRIES-1:0] a);
      begin
	 arch_idx = a[LG_N_INT_ARCH-1:0];
      end
   endfunction // arch_idx

   function automatic logic [`LG_PRF_ENTRIES-1:0] reset_preg(input integer a);
      begin
	 integer t;
	 /* only the globals hold physical registers at reset: every window group
	  * starts absent (exec.sv's backing RF holds it) and is filled on first use */
	 t = (a < 8) ? a : 0;
	 reset_preg = t[`LG_PRF_ENTRIES-1:0];
      end
   endfunction // reset_preg

   /* is physical register p a reset mapping (other than the pinned p0)? */
   function automatic logic reset_mapped(input integer p);
      begin
	 reset_mapped = (p >= 1) && (p < 8);
      end
   endfunction // reset_mapped

   /* ---- window residency (machine.vh WIN_RESIDENT_GROUPS) ----
    * group g = flat arch registers 8 + 16g .. 8 + 16g + 15 */
   function automatic logic [7:0] wm_grp(input logic [`LG_PRF_ENTRIES-1:0] f);
      logic [`LG_PRF_ENTRIES-1:0] t;
      begin
	 t = f - 'd8;
	 wm_grp = (f < 'd8) ? 8'd0 : (8'd1 << t[6:4]);
      end
   endfunction // wm_grp
   /* the groups an instruction's integer registers fall in */
   function automatic logic [7:0] wm_need(input uop_t u);
      logic [7:0] n;
      begin
	 n = 8'd0;
	 if(u.srcA_valid)
	   begin
	      n = n | wm_grp(u.srcA);
	   end
	 if(u.srcB_valid)
	   begin
	      n = n | wm_grp(u.srcB);
	   end
	 if(u.srcC_valid && !u.flags_src_valid)
	   begin
	      n = n | wm_grp(u.srcC);
	   end
	 if(u.srcD_valid)
	   begin
	      n = n | wm_grp(u.srcD);
	   end
	 if(u.dst_valid)
	   begin
	      n = n | wm_grp(u.dst);
	   end
	 if(u.dst2_valid)
	   begin
	      n = n | wm_grp(u.dst2);
	   end
	 wm_need = n;
      end
   endfunction // wm_need
   /* at the dq push: an instruction naming an absent group becomes a WMISS */
   function automatic uop_t wm_xform(input uop_t u, input logic [7:0] res);
      uop_t w;
      logic [7:0] need;
      begin
	 need = wm_need(u);
	 if((need & ~res) != 8'd0)
	   begin
	      w = '0;
	      w.op = WMISS;
	      w.pc = u.pc;
	      w.imm = {7'd0, (u.op == TRAP_L1) | (u.op == TRAP_L2), need};
	      wm_xform = w;
	   end
	 else
	   begin
	      wm_xform = u;
	   end
      end
   endfunction // wm_xform
   function automatic logic [3:0] wm_popcnt(input logic [7:0] m);
      begin
	 wm_popcnt = 4'(m[0]) + 4'(m[1]) + 4'(m[2]) + 4'(m[3]) +
		     4'(m[4]) + 4'(m[5]) + 4'(m[6]) + 4'(m[7]);
      end
   endfunction // wm_popcnt
   function automatic logic [2:0] wm_lowest(input logic [7:0] m);
      logic [2:0] g;
      begin
	 g = 3'd0;
	 for(integer i = 7; i >= 0; i = i - 1)
	   begin
	      if(m[i])
		begin
		   g = 3'(i);
		end
	   end
	 wm_lowest = g;
      end
   endfunction // wm_lowest
   /* the eviction victim: the candidate group farthest (circularly) from c */
   function automatic logic [2:0] wm_victim(input logic [7:0] cand, input logic [2:0] c);
      logic [2:0] g, d0, d1, d, best_d;
      begin
	 g = 3'd0;
	 best_d = 3'd0;
	 for(integer i = 0; i < 8; i = i + 1)
	   begin
	      d0 = 3'(i) - c;
	      d1 = c - 3'(i);
	      d = (d0 < d1) ? d0 : d1;
	      if(cand[i] && (d >= best_d))
		begin
		   g = 3'(i);
		   best_d = d;
		end
	   end
	 wm_victim = g;
      end
   endfunction // wm_victim
   /* N_ROB_ENTRIES = pointer index space (masks/ports indexed by rob_ptr stay 2^LG);
    * ROB_ENTRIES = real capacity (storage arrays, pointer wrap) */
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);
   localparam ROB_ENTRIES = `ROB_ENTRIES;
   localparam ROB_POW2 = (ROB_ENTRIES == N_ROB_ENTRIES);
   localparam N_UQ_ENTRIES = (1<<`LG_UQ_ENTRIES);
   localparam N_HILO_ENTRIES = (1<<`LG_HILO_PRF_ENTRIES);
   localparam N_FCR_ENTRIES = (1<<`LG_FCR_PRF_ENTRIES);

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
      r.is_irq = e.is_irq;
      r.is_store = e.is_store;
      r.valid_dst = e.valid_dst;
      r.valid_hilo_dst = e.valid_hilo_dst;
      r.valid_fp_dst = e.valid_fp_dst;
      r.valid_fcr_dst = e.valid_fcr_dst;
      r.has_delay_slot = e.has_delay_slot;
      r.has_nullifying_delay_slot = e.has_nullifying_delay_slot;
      r.annul_skip = e.annul_skip;
      r.in_delay_slot = e.in_delay_slot;
      r.dcti = e.dcti;
      r.valid_flags_dst = e.valid_flags_dst;
      r.icc_pdst = e.icc_pdst;
      r.old_icc_pdst = e.old_icc_pdst;
      r.valid_dst2 = e.valid_dst2;
      r.pdst2 = e.pdst2;
      r.old_pdst2 = e.old_pdst2;
      r.hilo_pdst = e.hilo_pdst;
      r.old_hilo_pdst = e.old_hilo_pdst;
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
      r.is_wmiss = e.is_wmiss;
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
      /* a DCTI couple's second CTI retires as a mispredict, always: the front
       * end does not follow a couple (after the CTI's slot it falls through),
       * so a restart from the CTI's own outcome is the only safe way on */
      r.faulted = c.faulted | m.dcti;
      r.is_ii = c.is_ii;
      r.is_wmiss = c.is_wmiss;
      r.is_fpe = c.is_fpe;
      r.fp_set_flags = c.fp_set_flags;
      r.overflow = c.overflow;
      r.trap = c.trap;
      r.is_bad_addr = c.is_bad_addr;
      r.mmu = c.mmu;
      r.is_bus_err = c.is_bus_err;
      r.is_ret = m.is_ret;
      r.is_call = m.is_call;
      r.is_irq = m.is_irq;
      r.is_store = m.is_store;
      r.valid_dst = m.valid_dst;
      r.valid_hilo_dst = m.valid_hilo_dst;
      r.valid_fp_dst = m.valid_fp_dst;
      r.valid_fcr_dst = m.valid_fcr_dst;
      r.has_delay_slot = m.has_delay_slot;
      r.has_nullifying_delay_slot = m.has_nullifying_delay_slot;
      r.annul_skip = m.annul_skip;
      r.in_delay_slot = m.in_delay_slot;
      r.dcti = m.dcti;
      r.valid_flags_dst = m.valid_flags_dst;
      r.icc_pdst = m.icc_pdst;
      r.old_icc_pdst = m.old_icc_pdst;
      r.valid_dst2 = m.valid_dst2;
      r.pdst2 = m.pdst2;
      r.old_pdst2 = m.old_pdst2;
      r.hilo_pdst = m.hilo_pdst;
      r.old_hilo_pdst = m.old_hilo_pdst;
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
   /* FP IEEE flags side-band (1W at FP completion / 2R at retire), mirroring
    * r_addrs: {denorm(E), V,Z,O,U,I} of each completed FP op, indexed by ROB ptr.
    * Read at retire to update FCSR.Cause/Flags (gated by the fp_set_flags bit). */
   logic [5:0] 		 r_fp_flags[ROB_ENTRIES-1:0];

   
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_complete;
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_sd_complete;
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
    * Retire reads the mark one cycle ahead (r_rp_head, r_rp_next). */
   logic [N_ROB_ENTRIES-1:0] 		  r_ld_v, r_ld_done, r_snp_replay;
   logic [N_ROB_ENTRIES-1:0] 		  t_snp_mark, t_snp_rp;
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
/* debug knob RESTART_MIN_CYC=N: never leave DRAIN/EXCEPTION_DRAIN in fewer than N
 * cycles (tests for completions that trail a flush by a few pipeline stages) */
`ifdef RESTART_MIN_CYC
   logic [7:0] r_drain_age;
   always_ff@(posedge clk)
     begin
	r_drain_age <= (reset || !((r_state == DRAIN) || (r_state == EXCEPTION_DRAIN))) ? 8'd0 :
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
	r_dbg_drain_cyc <= (reset || !((r_state == DRAIN) || (r_state == EXCEPTION_DRAIN))) ? 32'd0 : (r_dbg_drain_cyc + 32'd1);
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

   logic r_bank_sel;
   
   
      
   logic [N_HILO_ENTRIES-1:0] n_hilo_prf_free,r_hilo_prf_free;
   logic [N_HILO_ENTRIES-1:0] n_retire_hilo_prf_free, r_retire_hilo_prf_free;
   logic [`LG_HILO_PRF_ENTRIES-1:0] n_hilo_prf_entry;
   logic [`LG_HILO_PRF_ENTRIES:0]   t_hilo_prf_idx;
   
   logic [`LG_PRF_ENTRIES-1:0]  n_prf_entry, n_prf_entry2;

   //rob
   logic [`LG_ROB_ENTRIES:0] r_rob_head_ptr, n_rob_head_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_next_head_ptr, n_rob_next_head_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_tail_ptr, n_rob_tail_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_next_tail_ptr, n_rob_next_tail_ptr;
   logic 		     t_rob_empty, t_rob_full, t_rob_next_full, t_rob_next_empty;
   
      
         
   /* indexed by the flat windowed arch index (decode_sparc.sv widx) */
   logic [`LG_PRF_ENTRIES-1:0] r_alloc_rat[`N_INT_ARCH_REGS-1:0];
   logic [`LG_PRF_ENTRIES-1:0] n_alloc_rat[`N_INT_ARCH_REGS-1:0];
   /* two write ports on each integer RAT.  Alloc: port 1 is an ldd's rd+1 or
    * slot 2's rd (an ldd allocates alone).  Retire: port 0 is the head's rd or
    * a WMISS_SEQ spill/fill (no retire in WMISS_SEQ), port 1 is an ldd's rd+1
    * or the second retiree's rd (an ldd retires alone). */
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
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_icc_alloc_rat, n_icc_alloc_rat;
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_icc_retire_rat, n_icc_retire_rat;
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
   /* committed reference counts: how many committed mappings (GPR RAT entries
    * plus the flags RAT) hold each integer physical register.  Changed only at
    * retire; a register is freed when its count reaches 0.  p0 (%g0, also the
    * reset flags register) is pinned and never counted. */
   
   logic [`LG_HILO_PRF_ENTRIES-1:0] r_hilo_alloc_rat;
   logic [`LG_HILO_PRF_ENTRIES-1:0] n_hilo_alloc_rat;
   logic [`LG_HILO_PRF_ENTRIES-1:0] r_hilo_retire_rat;
   logic [`LG_HILO_PRF_ENTRIES-1:0] n_hilo_retire_rat;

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

   /* ---- FCR rename domain (FP condition-code byte): scalar, mirrors HI/LO. ----
    * One arch FCR; a compare RMWs it (read old via fcr_src, write new via fcr_dst).
    * The FCR phys-reg ptr is carried in the uop hilo_src/hilo_dst fields and in the
    * rob pdst/old_pdst fields (truncated to LG_FCR_PRF_ENTRIES), exactly like HI/LO. */
   logic [N_FCR_ENTRIES-1:0]        n_fcr_prf_free, r_fcr_prf_free;
   logic [N_FCR_ENTRIES-1:0]        n_retire_fcr_prf_free, r_retire_fcr_prf_free;
   logic [`LG_FCR_PRF_ENTRIES-1:0]  r_fcr_alloc_rat, n_fcr_alloc_rat;
   logic [`LG_FCR_PRF_ENTRIES-1:0]  r_fcr_retire_rat, n_fcr_retire_rat;
   logic [`LG_FCR_PRF_ENTRIES-1:0]  n_fcr_prf_entry;
   logic [`LG_FCR_PRF_ENTRIES:0]    t_fcr_ffs;
   logic 			   t_enough_fcrprfs, t_enough_next_fcrprfs;
   logic 			   t_free_fcr;
   logic [`LG_FCR_PRF_ENTRIES-1:0]  t_free_fcr_ptr;

   /* FCSR (FCR31) Cause/Flags update -> exec (internal), driven at retire/fault */
   logic			   core_fcsr_we;
   logic [5:0]			   core_fcsr_cause6;
   logic [4:0]			   core_fcsr_flags5;

   logic [N_ROB_ENTRIES-1:0] 	    uq_wait, mq_wait, fp_uq_wait;
   /* DEBUG: ROB-indexed mem-op PC readback from exec (dbg_trace_index[14]=1 mode). */
   wire [31:0] 			    w_dbg_memop_pc;
   

   
   
   wire 		     t_next_head_br;   /* the second retiring slot is a branch */
   logic 		     t_alloc, t_alloc_two, t_retire, t_retire_two,
			     t_rat_copy, t_clr_rob;

   logic 		     t_possible_to_alloc;
   
   
   logic 		     t_fold_uop, t_fold_uop2;
   
   logic 		     n_in_delay_slot, r_in_delay_slot;
   
   logic 		     t_clr_dq;
   logic [`M_WIDTH-1:0]   r_last_branch_target;  /* resolved target of last retired branch (Case 2) */
   logic 		     t_enough_iprfs, t_enough_hlprfs;
   logic 		     t_enough_next_iprfs, t_enough_next_hlprfs;
   

   
   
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
   logic 		     n_has_delay_slot, r_has_delay_slot;
   logic 		     n_has_nullifying_delay_slot,r_has_nullifying_delay_slot;
   logic 		     n_take_br, r_take_br;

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
`ifdef VERILATOR
   /* an injected ext_flush uop must never land in a delay slot: it replaces the
    * instruction, and a replaced delay slot is silently lost (the restart only
    * re-runs .pc, and a delay slot re-run out of context is wrong). */
   always_ff@(negedge clk)
     begin
	if(t_alloc & is_xflush(t_alloc_uop.op) & r_in_delay_slot)
	  begin
	     $display("XFLUSH IN DELAY SLOT: pc %x at cycle %d", t_alloc_uop.pc, r_cycle);
	     $stop();
	  end
     end
`endif
   
   logic [31:0] 	     r_arch_a0;

   
   
   
   complete_t t_complete_bundle_1;
   logic 		     t_complete_valid_1;
   /* 2nd completion port: FP pipe (fpu) completes here, in parallel with port 1.
    * Ports 1 and 2 always carry distinct rob_ptrs (an insn completes on exactly
    * one port), so the banked rob writes below never collide. */
   complete_t t_complete_bundle_2;
   logic 		     t_complete_valid_2;
   
   logic 		     t_any_complete;
   

   
   
   logic 			   t_free_hilo;
   logic [`LG_HILO_PRF_ENTRIES-1:0] t_free_hilo_ptr;
   

   logic [`LG_HILO_PRF_ENTRIES:0]   t_hilo_ffs;

   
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
   logic 		     r_ds_done, n_ds_done;
   
   logic 		     t_can_retire_rob_head;
   logic 		     t_faulted_head_and_serializing_delay;
   logic 		     t_arch_fault;
   
   typedef enum logic [4:0] {
			     FLUSH_FOR_HALT = 'd0, //0			     
			     HALT = 'd1, //1
			     ACTIVE = 'd2 , //2
			     DRAIN = 'd3, //3
			     RAT = 'd4, //4
			     DELAY_SLOT = 'd5, //5
			     ALLOC_FOR_SERIALIZE = 'd6, //6
			     HALT_WAIT_FOR_RESTART = 'd7, //11
			     WAIT_FOR_SERIALIZE_AND_RESTART = 'd8, //12
			     ARCH_FAULT = 'd9,
			     WRITE_EPC = 'd10,
			     EXCEPTION_DRAIN = 'd11,
			     SERIALIZE_IN_FAULTED_DELAY_SLOT = 'd12,
			     WAIT_FOR_SERIALIZE_IN_FAULTED_DELAY_SLOT = 'd13,
			     CACHE_FLUSH = 'd14, // serializing CACHE op: nuke L1I/L1D/L2, then restart
			     DEAD = 'd15,
			     WMISS_SEQ = 'd16,  // a window miss: spill/fill groups (exec.sv backing RF), then restart
			     FAULTED_DS_FLUSH = 'd17   // a flush in a mispredicted branch's slot: its L1I line, then ACTIVE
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

   logic	n_step_last, r_step_last, t_step_edge;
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
   /* In DRAIN the delay slot of the retired mispredicted branch is the head and must
    * be allowed to issue -- unless it is the NULLIFIED slot of a not-taken
    * branch-likely: an oldest_first op there (mtc0 EntryLo/Index, tlbwr, an uncached
    * access) would otherwise execute its side effect and then be discarded. */
   /* WAIT_FOR_SERIALIZE_AND_RESTART: the serializing op is alone in the ROB (an
    * SRMMU register access, performed by the l1d at the head) */
   assign head_of_rob_ptr_valid = (r_state == ACTIVE) | (r_state == WAIT_FOR_SERIALIZE_AND_RESTART) |
				  ( (r_state==DRAIN) && !r_ds_done &&
				    !(r_has_nullifying_delay_slot && !r_take_br) );
   assign head_of_rob_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
   assign head_of_rob_has_delay_slot = t_rob_head.has_delay_slot | t_rob_head.has_nullifying_delay_slot;
   /* Fix A (uncached-delay-slot deadlock): a REGULAR (non-nullifying) delay slot
    * of a COMPLETE, FAULTED (mispredicted) branch at the ROB head is guaranteed to
    * commit -- the branch has no execute-stage exception and nothing older can
    * squash it, so the delay slot is non-speculative even though the branch has not
    * retired yet.  l1d uses this to let a delay-slot UNCACHED op (e.g. the ip22
    * eeprom store behind a mispredicted `jr ra`) issue to the device; otherwise the
    * branch's retire gate (waits for delay-slot complete) and the uncached issue
    * gate (waits for at-head/drain) deadlock.  next_head_of_rob_ptr IS the delay
    * slot (the ROB entry right after the head). */
   assign next_head_of_rob_ptr = r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0];
   /* SPARC: an annulling branch's slot (has_nullifying_delay_slot) executes,
    * and so commits, exactly when the branch is taken.  Solaris's
    * vik_window_underflow has an SRMMU probe in a be,a slot: without the taken
    * case the probe (issued only when non-speculative) and the faulted-delay-slot
    * funnel waiting for it deadlocked. */
   assign head_of_rob_ds_committable = w_rob_head_complete
					 & t_rob_head.faulted
					 & t_rob_head.has_delay_slot
					 & (~t_rob_head.has_nullifying_delay_slot | t_rob_head.take_br);

				      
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
    * [4] has_delay_slot  [5] has_nullifying_delay_slot
    * [6] next_head_complete  [7] decode-queue empty */
   assign dbg_head_status = { 24'd0,
			      t_dq_empty,
			      w_rob_next_head_complete,
			      t_rob_head.has_nullifying_delay_slot,
			      t_rob_head.has_delay_slot,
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
	  $display("[flt-retire] cyc=%d pc=%x head=%d has_ds=%b nds=%b", r_cycle, t_rob_head.pc, r_rob_head_ptr, t_rob_head.has_delay_slot, n_ds_done);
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
    * (target_pc), a faulted delay slot restarting through a stale
    * r_last_branch_target, and an ERET into a corrupted EPC (resume_pc).  The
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
   localparam [2:0] RT_ST_SER   = 3'd5;  /* serializing op in a faulted delay slot */
   localparam [2:0] RT_ST_DS    = 3'd6;  /* faulted head waiting on its delay slot */
   localparam [2:0] RT_ST_OTHER = 3'd7;  /* head complete but retire still gated */
   logic [2:0] r_rt_stall, n_rt_stall;
   wire [2:0]  w_rt_stall_cls = (r_state != ACTIVE)                     ? RT_ST_FLUSH :
			        t_rob_empty                             ? RT_ST_EMPTY :
			        w_rt_stall                              ? RT_ST_BP    :
			        t_faulted_head_and_serializing_delay    ? RT_ST_SER   :
			        (~t_rob_head_complete)                  ? RT_ST_EXEC  :
			        (t_rob_head.faulted & t_rob_head.has_delay_slot) ? RT_ST_DS :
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
				     t_rob_head.in_delay_slot,
				     t_rob_head.faulted};

   wire [31:0] 	       w_rt_flags2 = {25'd0,
				      t_rob_next_head.is_store,
				      t_rob_next_head.valid_dst,
				      t_rob_next_head.take_br,
				      t_rob_next_head.is_br,
				      t_rob_next_head.is_indirect,
				      t_rob_next_head.in_delay_slot,
				      t_rob_next_head.faulted};

   wire [215:0]        w_rt_rec_head = { r_rt_stall,
					 t_rob_head.hi_nzB,
					 t_rob_head.hi_nzA,
					 r_rob_head_ptr[`LG_ROB_ENTRIES-1:0],
					 t_rob_head.wr_echo,
					 t_rob_head.srcB_val,
					 t_rob_head.fwd_selB,
					 t_rob_head.post_restart,
					 t_rob_head.has_nullifying_delay_slot,
					 t_rob_head.has_delay_slot,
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
					 t_rob_next_head.has_nullifying_delay_slot,
					 t_rob_next_head.has_delay_slot,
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
		  $display("[WILD-RESTART] cyc=%d restart_pc=%x (head pc=%x op=%d in_ds=%b)",
			   r_cycle, n_restart_pc, t_rob_head.pc, t_rob_head.opcode,
			   t_rob_head.in_delay_slot);
	       end
	     if(w_null_pc_head)
	       begin
		  $display("[NULL-PC] cyc=%d commit of an entry FETCHED from 0 (faulted=%b in_ds=%b)",
			   r_cycle, t_rob_head.faulted, t_rob_head.in_delay_slot);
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

   
   uop_t t_uop, t_dec_uop, t_alloc_uop;
   uop_t t_uop2, t_dec_uop2, t_alloc_uop2;

   /* integer RAT read ports: 4 rename reads, 2 displaced-mapping reads.  A uop
    * that reads more than srcA/srcB from the GPRs (srcC: a reg+reg address
    * index; srcD: std's rd+1) allocates alone (t_enough_next_iprfs), so it
    * borrows slot 2's two rename ports; an ldd (alone too) borrows slot 2's
    * displaced-mapping port for rd+1. */
   wire w_uop_cd  = (t_uop.srcC_valid & !t_uop.flags_src_valid) | t_uop.srcD_valid;
   wire w_uop2_cd = (t_uop2.srcC_valid & !t_uop2.flags_src_valid) | t_uop2.srcD_valid;
   wire [LG_N_INT_ARCH-1:0] w_rat_rp2 = w_uop_cd ? arch_idx(t_uop.srcC) : arch_idx(t_uop2.srcA);
   wire [LG_N_INT_ARCH-1:0] w_rat_rp3 = w_uop_cd ? arch_idx(t_uop.srcD) : arch_idx(t_uop2.srcB);
   wire [LG_N_INT_ARCH-1:0] w_rat_op1 = t_uop.dst2_valid ? arch_idx(t_uop.dst2) : arch_idx(t_uop2.dst);
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd0 = r_alloc_rat[arch_idx(t_uop.srcA)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd1 = r_alloc_rat[arch_idx(t_uop.srcB)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd2 = r_alloc_rat[w_rat_rp2];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_rd3 = r_alloc_rat[w_rat_rp3];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_old0 = r_alloc_rat[arch_idx(t_uop.dst)];
   wire [`LG_PRF_ENTRIES-1:0] w_rat_old1 = r_alloc_rat[w_rat_op1];
   uop_t t_dq_push_uop, t_dq_push_uop2;   /* what the decode queue takes: decoded, or a trap's pair */
      
   assign insn_ack = !t_dq_full && insn_valid && (r_state == ACTIVE) && !r_oldest_first_pending && !r_trap_inj && !w_dec_hold;
   assign insn_ack_two = !t_dq_full &&
			 insn_valid &&
			 !t_dq_next_full &&
			 insn_valid_two && (r_state == ACTIVE) && !r_oldest_first_pending && !r_trap_inj && !w_dec_hold;
   
   assign restart_pc = r_restart_pc;
   assign restart_npc = r_restart_npc;
   assign restart_npc_valid = r_restart_npc_valid;
   logic [(`M_WIDTH-1):0] r_restart_npc, n_restart_npc;
   logic r_restart_npc_valid, n_restart_npc_valid;
   always_ff@(posedge clk)
     begin
	r_restart_npc_valid <= reset ? 1'b0 : n_restart_npc_valid;
	r_restart_npc <= n_restart_npc;
     end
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
   
   
   logic [63:0] r_cycle;
   logic [31:0] r_serialize_cycle;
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
	     r_in_delay_slot <= 1'b0;
	     r_restart_valid <= 1'b0;
	     r_has_delay_slot <= 1'b0;
	     r_has_nullifying_delay_slot <= 1'b0;
	     r_take_br <= 1'b0;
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
	     r_in_delay_slot <= n_in_delay_slot;
	     r_restart_valid <= n_restart_valid;
	     r_has_delay_slot <= n_has_delay_slot;
	     r_has_nullifying_delay_slot <= n_has_nullifying_delay_slot;
	     r_take_br <= n_take_br;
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
   	     retire_y_valid <= 1'b0;
   	     retire_y_data <= 'd0;
   	     retire_fp_reg_ptr <= 'd0;
   	     retire_fp_reg_data <= 'd0;
   	     retire_fp_reg_valid <= 1'b0;
   	     retire_fp_reg_two_ptr <= 'd0;
   	     retire_fp_reg_two_data <= 'd0;
   	     retire_fp_reg_two_valid <= 1'b0;
   	     retire_fcr_reg_ptr <= 'd0;
   	     retire_fcr_reg_data <= 'd0;
   	     retire_fcr_reg_valid <= 1'b0;
   	     retire_fcr_reg_two_ptr <= 'd0;
   	     retire_fcr_reg_two_data <= 'd0;
   	     retire_fcr_reg_two_valid <= 1'b0;
   	     retire_valid <= 1'b0;
	     retire_two_valid <= 1'b0;
	     
   	     retire_pc <= 'd0;
	     retire_two_pc <= 'd0;
	     retire_op <= 'd0;
	     retire_two_op <= 'd0;
	     
	     retire_delay_slot <= 1'b0;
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
   	     /* a write to %g0 (cmp, ldd %g0) is not architectural; an ldd's rd+1
   	      * (the low word) reports through the second port, as it retires alone */
   	     retire_reg_data <= t_rob_head.valid_dst2 ? t_rob_head.data[63:32] : t_rob_head.data[`M_WIDTH-1:0];
   	     retire_reg_valid <= t_rob_head.valid_dst && (t_rob_head.ldst != 'd0) && t_retire;
   	     retire_reg_two_ptr <= t_rob_head.valid_dst2 ? (t_rob_head.ldst + 'd1) : t_rob_next_head.ldst;
   	     retire_reg_two_data <= t_rob_head.valid_dst2 ? t_rob_head.data[31:0] : t_rob_next_head.data[`M_WIDTH-1:0];
   	     retire_reg_two_valid <= t_rob_head.valid_dst2 ? (t_rob_head.valid_dst && t_retire) :
   				     (t_rob_next_head.valid_dst && (t_rob_next_head.ldst != 'd0) && t_retire_two);
   	     retire_y_valid <= t_rob_head.valid_hilo_dst && t_retire;
   	     retire_y_data <= t_rob_head.data[63:32];
   	     retire_fp_reg_ptr <= t_rob_head.ldst[4:0];
   	     retire_fp_reg_data <= t_rob_head.data;
   	     retire_fp_reg_valid <= t_rob_head.valid_fp_dst && t_retire;
   	     retire_fp_reg_two_ptr <= t_rob_next_head.ldst[4:0];
   	     retire_fp_reg_two_data <= t_rob_next_head.data;
   	     retire_fp_reg_two_valid <= t_rob_next_head.valid_fp_dst && t_retire_two;
   	     retire_fcr_reg_ptr <= t_rob_head.ldst[4:0];
   	     retire_fcr_reg_data <= t_rob_head.data[`M_WIDTH-1:0];
   	     retire_fcr_reg_valid <= t_rob_head.valid_fcr_dst && t_retire;
   	     retire_fcr_reg_two_ptr <= t_rob_next_head.ldst[4:0];
   	     retire_fcr_reg_two_data <= t_rob_next_head.data[`M_WIDTH-1:0];
   	     retire_fcr_reg_two_valid <= t_rob_next_head.valid_fcr_dst && t_retire_two;
	     
   	     /* an injected ext_flush uop (XFLUSH/XPG_*) leaves the ROB like any CACHE op
   	      * but is NOT an architectural instruction -- it replaced the insn at .pc,
   	      * which the restart re-executes -- so it must not count as retired (an IRQ
   	      * uop never retires either: it commits through the fault path). */
   	     /* TRAP_L1 is not an architectural instruction; TRAP_L2 retires as the
   	      * trapped one (its pc), so the checker steps the ISS through the trap
   	      * once, after both %l1 and %l2 are written */
   	     retire_valid <= t_retire & !is_xflush(t_rob_head.opcode) & (t_rob_head.opcode != TRAP_L1);
	     retire_two_valid <= t_retire_two;
   	     retire_pc <= t_rob_head.pc;
	     retire_two_pc <= t_rob_next_head.pc;
`ifdef VERILATOR
	     retire_insn <= r_rob_raw_insn[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	     retire_two_insn <= r_rob_raw_insn[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
`endif
	     retire_delay_slot <= t_rob_head.in_delay_slot && t_retire;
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
   wire w_rob_empty = (r_rob_head_ptr == r_rob_tail_ptr);

   wire w_rob_head_complete = r_rob_sd_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] &
	r_rob_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
   
   wire	w_rob_next_head_complete = r_rob_sd_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
	r_rob_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
   
								      
   wire	w_can_retire = w_rob_empty ? 1'b0 : w_rob_head_complete;
   
								      
   always_comb
     begin
	
	t_restart_complete = 1'b0;
	

	n_machine_clr = r_machine_clr;
	t_alloc = 1'b0;
	t_alloc_two = 1'b0;
	t_possible_to_alloc = 1'b0;
	n_oldest_first_pending = r_oldest_first_pending;
	
	n_in_delay_slot = r_in_delay_slot;
	t_retire = 1'b0;
	t_retire_two = 1'b0;
	core_fcsr_we = 1'b0;
	core_fcsr_cause6 = 6'd0;
	core_fcsr_flags5 = 5'd0;
	t_rat_copy = 1'b0;
	t_clr_rob = 1'b0;
	t_clr_dq = 1'b0;
	n_state = r_state;
	n_restart_cycles = r_restart_cycles + 'd1;
	n_restart_pc = r_restart_pc;
	n_restart_src_pc = r_restart_src_pc;
	n_restart_src_is_indirect = r_restart_src_is_indirect;
	n_restart_npc = r_restart_npc;
	n_restart_npc_valid = r_restart_npc_valid;
	n_restart_why = r_restart_why;
	n_restart_head_ptr = r_restart_head_ptr;
	n_restart_valid = 1'b0;
	n_has_delay_slot = r_has_delay_slot;
	n_has_nullifying_delay_slot = r_has_nullifying_delay_slot;
	n_take_br = r_take_br;	
	t_bump_rob_head = 1'b0;

	n_pending_fault = r_pending_fault;
	n_epc = r_epc;
	
	
	/* ldd's second destination takes the second slot's allocator */
	t_enough_iprfs = !((t_uop.dst_valid) && t_gpr_ffs_full) && !(t_uop.dst2_valid && t_gpr_ffs2_full) &&
			 !(t_uop.flags_dst_valid && (r_icc_prf_free == 'd0));
	t_enough_hlprfs = !((t_uop.hilo_dst_valid) && (r_hilo_prf_free == 'd0));
	t_enough_fprfs = !((t_uop.fp_dst_valid) && (t_uop.is_mem ? t_fp_b1_full : t_fp_b0_full));
	t_enough_fcrprfs = !((t_uop.fcr_dst_valid) && (r_fcr_prf_free == 'd0));


	/* an ldd allocates alone: in slot 0 its rd+1 uses slot 1's allocator, and in
	 * slot 1 it would need a third */
	t_enough_next_iprfs = !((t_uop2.dst_valid) && t_gpr_ffs2_full) && !t_uop.dst2_valid && !t_uop2.dst2_valid &&
			      /* srcC / srcD GPR readers allocate alone (they borrow slot 2's RAT ports) */
			      !w_uop_cd && !w_uop2_cd &&
			      /* a second icc writer needs a second free version */
			      !(t_uop2.flags_dst_valid && ((r_icc_prf_free == 'd0) ||
							   (t_uop.flags_dst_valid && !w_icc_two_free)));
	t_enough_next_hlprfs = !((t_uop2.hilo_dst_valid) /*&& (r_hilo_prf_free == 'd0)*/);
	/* one FP dst alloc per cycle: slot 1 FP-dst needs a free FP reg AND slot 0 not also FP-dst */
	t_enough_next_fprfs = !((t_uop2.fp_dst_valid) && ((t_uop2.is_mem ? t_fp_b1_full : t_fp_b0_full) || t_uop.fp_dst_valid));
	/* one FCR dst alloc per cycle: slot 1 FCR-dst serialized to slot 0 next cycle */
	t_enough_next_fcrprfs = !(t_uop2.fcr_dst_valid);



	
	t_fold_uop = (t_uop.op == NOP |
		      t_uop.op == IRQ |
		      t_uop.op == II |
		      t_uop.op == WMISS);

	t_fold_uop2 = (t_uop2.op == NOP |
		      t_uop2.op == IRQ |
		      t_uop2.op == II |
		      t_uop2.op == WMISS);
	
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
	t_faulted_head_and_serializing_delay = 1'b0;
	
	if(w_can_retire)
	  begin
	     /* A faulted (mispredicted) branch with a REGULAR delay slot must wait for
	      * the delay slot to COMPLETE before retiring -- else the branch retires and
	      * issues its fall-through restart while the delay slot is still in flight, so
	      * if the delay slot then faults (e.g. store TLB miss) the fall-through has
	      * already been fetched/retired and corrupts a live reg (go SIGSEGV, bug #3).
	      * Nullifying (branch-likely) delay slot only needs to be present. */
	     t_can_retire_rob_head = ( t_rob_head.faulted ?
				       ( t_rob_head.has_nullifying_delay_slot ? !w_rob_next_empty :
					 t_rob_head.has_delay_slot            ? (!w_rob_next_empty & w_rob_next_head_complete) :
					 1'b1 )
				       : 1'b1 ) & w_step_ok & !w_rt_stall;
	     t_faulted_head_and_serializing_delay = (t_rob_head.has_delay_slot || t_rob_head.has_nullifying_delay_slot) && t_rob_head.faulted && !t_dq_empty 
						    && t_rob_next_empty && t_uop.serializing_op;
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
			t_rob_head.is_wmiss |
			t_rob_head.is_fpe |
			t_rob_head.is_bad_addr |
			t_rob_head.mmu.fault |
			t_rob_head.is_bus_err |
			t_rob_head.overflow | 
			t_rob_head.trap | 
			t_rob_head.is_irq);
	
	
	unique case (r_state)
	  ACTIVE:
	    begin
	       if(t_faulted_head_and_serializing_delay)
		 begin
		    n_state = SERIALIZE_IN_FAULTED_DELAY_SLOT;
		 end
	       else if(t_can_retire_rob_head)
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
			      n_ds_done = !t_rob_head.has_delay_slot;
			      n_state = DRAIN;
			      n_restart_cycles = 'd1;
			      n_restart_valid = 1'b1;
			      n_restart_npc_valid = 1'b0;
			      n_restart_why = RST_WHY_MISPREDICT;
			      n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
			      t_bump_rob_head = 1'b1;			      
			   end // else: !if(t_rob_head.is_ii)
			 n_machine_clr = 1'b1;
			 /* a delay slot's own nPC is its branch's resolved next pc
			  * (r_last_branch_target: that branch retired just before).  A CTI
			  * in a delay slot (a DCTI couple, w_head_dcti) is a branch with
			  * that nPC: taken, it goes on at its target after its slot (the
			  * next ROB entry, T1 = that nPC); not taken, at T1 + 4 -- its own
			  * pc + 8 means nothing here */
			 n_restart_pc = !t_rob_head.in_delay_slot ? t_rob_head.target_pc :
					!w_head_dcti ? r_last_branch_target :
					t_rob_head.take_br ? t_rob_head.target_pc : (r_last_branch_target + 'd4);
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_src_is_indirect = t_rob_head.is_indirect && !t_rob_head.is_ret;
			 if(!t_arch_fault & t_rob_head.annul_skip & t_rob_head.take_br)
			   begin
			      /* a b<cond>,a predicted not taken whose slot fetch skipped,
			       * taken after all: the slot, then the target (as a restart
			       * into a delay slot: PC = pc + 4, nPC = the target) */
			      n_restart_pc = t_rob_head.pc + 'd4;
			      n_restart_npc = t_rob_head.target_pc;
			      n_restart_npc_valid = 1'b1;
			   end
			 
			 n_has_delay_slot = t_rob_head.has_delay_slot;
			 n_has_nullifying_delay_slot = t_rob_head.has_nullifying_delay_slot;
			 n_take_br = t_rob_head.take_br;
		      end // if (t_rob_head.faulted)
		    else if(r_rp_head)
		      begin
			 /* a DMA snoop hit this load's line after it took its data and
			  * before an older load did (r_snp_replay): do not retire it, run
			  * it again (a delay-slot load: then its branch's way, nPC) */
			 n_ds_done = 1'b1;
			 n_state = DRAIN;
			 n_machine_clr = 1'b1;
			 n_restart_cycles = 'd1;
			 n_restart_valid = 1'b1;
			 n_restart_pc = t_rob_head.pc;
			 n_restart_npc = r_last_branch_target;
			 n_restart_npc_valid = t_rob_head.in_delay_slot;
			 n_restart_why = RST_WHY_SNOOP_REPLAY;
			 n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_src_is_indirect = 1'b0;
			 n_has_delay_slot = 1'b0;
			 n_has_nullifying_delay_slot = 1'b0;
			 n_take_br = 1'b0;
		      end
		    else if(!t_dq_empty)
		      begin
			// if(t_faulted_head_and_serializing_delay)
			 //begin
			 //$display("situation where we need to allocate after fault due to serializing insn");
			 //end
			 
			 if(t_uop.serializing_op)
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
					&& t_enough_hlprfs
					&& t_enough_fprfs
					&& t_enough_fcrprfs
					&& !r_oldest_first_pending
					&& (r_pending_fault ? r_in_delay_slot : 1'b1);


			      t_alloc_two = t_alloc
					    && (t_uop.is_br ? !t_uop2.is_br : 1'b1)   /* one branch per cycle; a branch may pair with its delay slot (rob tail flags it via t_uop.has_delay_slot) */
					    && !t_uop.oldest_first
					    && !t_uop2.serializing_op
					    && !t_uop2.oldest_first
					    && !t_dq_next_empty
					    && !t_rob_next_full
					    && !t_uq_next_full
					    && t_enough_next_iprfs
					    && t_enough_next_hlprfs
					    && t_enough_next_fprfs
					    && t_enough_next_fcrprfs;

			      //&& (t_uop2.op == NOP || t_uop2.op == J);
			   end // else: !if(t_uop.serializing_op && !t_dq_empty)
		      end // if (!t_dq_empty)
		    t_retire = t_rob_head_complete & !t_arch_fault & (t_rob_head.faulted | !r_rp_head);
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
				   /* TRAP_L1 retires alone (TRAP_L2 must report in slot 0) */
				   & (t_rob_head.opcode != TRAP_L1)
				   /* an ldd retires alone: rd+1 takes the second register port */
				   & !t_rob_head.valid_dst2
				   & !t_rob_next_head.valid_dst2
				   & !t_rob_next_head.is_ret
				   & !t_rob_next_head.is_call
		    		   & !t_rob_next_head.valid_hilo_dst
				   & !t_rob_next_head.valid_fcr_dst 
				   & ~single_step;
`endif
		    /* non-trapping FP ops retiring this cycle: accumulate IEEE flags
		     * into FCSR.Flags and set Cause to the youngest's exceptions. */
		    if(t_retire & t_rob_head.fp_set_flags)
		      begin
			 core_fcsr_we = 1'b1;
			 core_fcsr_cause6 = r_fp_flags[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
			 core_fcsr_flags5 = r_fp_flags[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]][4:0];
		      end
		    if(t_retire_two & t_rob_next_head.fp_set_flags)
		      begin
			 core_fcsr_we = 1'b1;
			 core_fcsr_cause6 = r_fp_flags[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
			 core_fcsr_flags5 = core_fcsr_flags5 |
					    r_fp_flags[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]][4:0];
		      end
		 end // if (t_can_retire_rob_head)
	       else if(!t_dq_empty)
		 begin
		    if(t_uop.serializing_op && t_rob_empty)
		      begin
			 n_state =  ALLOC_FOR_SERIALIZE;
		      end // if (t_uop.serializing_op)
		    else if(!t_uop.serializing_op)
		      begin
			 t_possible_to_alloc = !t_rob_full
					       && !t_uq_full
					       && !t_dq_empty;
			 
			 t_alloc = !t_rob_full
				   && !t_uop.serializing_op
				   && !t_uq_full
				   && !t_dq_empty
				   && t_enough_iprfs
				   && t_enough_hlprfs
				   && t_enough_fprfs
				   && t_enough_fcrprfs
				   && !r_oldest_first_pending
				   && (r_pending_fault ? r_in_delay_slot : 1'b1);

			 //$display("r_cycle = %d, can alloc %b, r_pending %b, delay %b", r_cycle, t_alloc, r_pending_fault, r_in_delay_slot);

			 t_alloc_two = t_alloc
				       && (t_uop.is_br ? !t_uop2.is_br : 1'b1)   /* one branch per cycle; a branch may pair with its delay slot (rob tail flags it via t_uop.has_delay_slot) */
				       && !t_uop.oldest_first
				       && !t_uop2.serializing_op
				       && !t_uop2.oldest_first
				       && !t_dq_next_empty
				       && !t_rob_next_full
				       && !t_uq_next_full
				       && t_enough_next_iprfs
				       && t_enough_next_hlprfs
				       && t_enough_next_fprfs
				       && t_enough_next_fcrprfs;

		      end
		 end
	    end // case: ACTIVE
	  DRAIN:	    
	    begin
	       //$display("cycle %d : r_rob_inflight = %b, r_ds_done = %b, t_rob_head_complete = %b, has delay slot", 
	       //r_cycle, r_rob_inflight, r_ds_done, t_rob_head_complete, r_has_delay_slot);

	       
	       /* a nullified (not-taken) slot is discarded: do not wait for it to complete
		* (it may be an oldest_first op that is no longer allowed to issue) */
	       if((r_has_nullifying_delay_slot ? r_take_br : r_has_delay_slot) &&
		  t_rob_head_complete && !r_ds_done && r_rp_head && !t_arch_fault)
		 begin
		    /* the slot is a load to replay (r_snp_replay): the front end is
		     * already headed for the branch's way (r_restart_pc), so run the
		     * slot again first, with that as its nPC.  Only a slot that runs:
		     * a b<cond>,a predicted taken has BOTH has_delay_slot and
		     * has_nullifying_delay_slot, and not taken its slot is annulled
		     * (discarded by the arm below) -- replaying it ran an annulled
		     * load (NetBSD early boot under a storm, r[] off by the load) */
		    n_ds_done = 1'b1;
		    n_restart_pc = t_rob_head.pc;
		    n_restart_npc = r_restart_pc;
		    n_restart_npc_valid = 1'b1;
		    n_restart_valid = 1'b1;
		    n_restart_why = RST_WHY_SNOOP_REPLAY;
		 end
	       else if(r_has_nullifying_delay_slot && (t_rob_head_complete || !r_take_br) && !r_ds_done)
		 begin
		    if(r_take_br)
		      begin
			 $display(">>>> real fault in nullifying delay slot -> t_rob_head.pc = %x, opcode = %d", 
				  t_rob_head.pc,
				  t_rob_head.opcode);		
			 // $stop() relaxed 2026-07-09: this is a TAKEN branch-likely whose
			 // (executed, non-nullified) delay slot takes a real fault -- fall
			 // through to the handler below (ARCH_FAULT on fault, else retire),
			 // as silicon does, instead of halting the sim.  First exercised by
			 // miniroot userspace (a normal userspace TLB miss in the slot).
			 if(t_arch_fault)
			   begin
			      n_state = ARCH_FAULT;
			   end
			 else
			   begin
			      t_retire = 1'b1;
			   end
		      end
		    else
		      begin
			 t_retire = 1'b0;
		      end
		    n_ds_done = 1'b1;
		 end
	       else if(r_has_delay_slot && t_rob_head_complete && !r_ds_done)
		 begin
		    n_ds_done = 1'b1;
		    if(t_rob_head.faulted)
		      begin
			 $display(">>>> real fault in delay slot -> t_rob_head.pc = %x, opcode = %d", 
				  t_rob_head.pc,
				  t_rob_head.opcode);
			 if( (is_store(t_rob_head.opcode) | is_load(t_rob_head.opcode)) == 1'b0)
			   begin
			      $display(">>>> WARNING - not a load or store fault");
			      //$stop();
			   end
		      end
		    if(!t_arch_fault & (t_rob_head.opcode == S_RETT) &
		       (t_rob_head.target_pc != (r_restart_pc + 'd4)))
		      begin
			 /* jmpl;rett behind a mispredicted jmpl: the front end already
			  * restarted at the jmpl's target (r_restart_pc) before the rett's
			  * target was known -- restart it again, into the delay slot */
			 n_restart_npc = t_rob_head.target_pc;
			 n_restart_npc_valid = 1'b1;
			 n_restart_valid = 1'b1;
		      end
		    else if(!t_arch_fault & w_head_dcti & (t_rob_head.opcode != S_RETT))
		      begin
			 /* the mispredicted branch's slot is itself a CTI (a DCTI couple):
			  * the front end restarted at the first branch's next pc T1
			  * (r_restart_pc), which is this CTI's slot; restart it again
			  * with this CTI's own outcome (V8: PC = this, nPC = T1) */
			 if(!t_rob_head.has_delay_slot & !t_rob_head.has_nullifying_delay_slot)
			   begin
			      /* ba,a: T1 annulled, straight to the target */
			      n_restart_pc = t_rob_head.target_pc;
			      n_restart_npc_valid = 1'b0;
			      n_restart_valid = 1'b1;
			   end
			 else if(t_rob_head.has_nullifying_delay_slot & !t_rob_head.take_br)
			   begin
			      /* not taken, a = 1: T1 annulled */
			      n_restart_pc = r_restart_pc + 'd4;
			      n_restart_npc_valid = 1'b0;
			      n_restart_valid = 1'b1;
			   end
			 else if(t_rob_head.take_br & (t_rob_head.target_pc != (r_restart_pc + 'd4)))
			   begin
			      /* taken: T1, then the target */
			      n_restart_npc = t_rob_head.target_pc;
			      n_restart_npc_valid = 1'b1;
			      n_restart_valid = 1'b1;
			   end
		      end
		    if(t_arch_fault)
		      begin
			 /* faulted delay slot (e.g. store TLB miss) -> arch exception.
			  * MUST flush the speculatively-fetched fall-through: the ACTIVE-path
			  * faulted-head handler sets n_machine_clr + restart setup, but this
			  * DRAIN path did not -- so wrong-path insns after the delay slot
			  * (fetched past the mispredicted branch) retired and corrupted a live
			  * register before the vector was taken (go SIGSEGV, bug #3). */
			 n_state = ARCH_FAULT;
			 n_machine_clr = 1'b1;
			 n_restart_pc = t_rob_head.in_delay_slot ? r_last_branch_target : t_rob_head.target_pc;
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_src_is_indirect = t_rob_head.is_indirect && !t_rob_head.is_ret;
		      end
		    else
		      begin
			 t_retire = 1'b1;
		      end
		 end

	       /* restart once non-memory ops have drained; dead memory ops are left in
		* flight and their responses dropped by color (was: r_rob_inflight == 0
		* && memq_empty, i.e. wait out every wrong-path miss) */
	       if(((r_rob_inflight & ~r_rob_is_mem) == 'd0) && r_ds_done && !w_next_color_busy && t_divide_ready && w_drain_min_ok)
		 begin
		    //$display("%d : wait for drain and memq_empty  took  %d cycles",r_cycle, r_restart_cycles);		    
		    n_state = RAT;
`ifdef REPORT_FAULTS		    
		    $display(">>> restarting after fault at cycle %d", r_cycle);
`endif
		 end // if (r_rob_inflight == 'd0 && r_ds_done && memq_empty)


	    end // case: DRAIN
	  EXCEPTION_DRAIN:
	    begin
	       //$display("memq_empty = %b, r_rob_inflight = %d",
	       //memq_empty, r_rob_inflight);
	       if(((r_rob_inflight & ~r_rob_is_mem) == 'd0) && !w_next_color_busy && t_divide_ready && w_drain_min_ok)
		 begin
		    /* drained: a window miss now moves registers (no ALU result can
		     * still land on the PRF's ALU port, which the fills use) */
		    n_state = r_wm_active ? WMISS_SEQ : RAT;
		 end
	    end
	  WMISS_SEQ:
	    begin
	       if(t_wm_done)
		 begin
		    n_state = RAT;
		 end
	    end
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
	       /* CTC1 now takes an FCR dst, so the serialize path must check the
		* non-integer free lists too -- find_lowest_set_bit hands out index
		* 0 on an empty bank, i.e. physreg 0. */
	       t_alloc = !t_rob_full && !t_uq_full
			 && !t_dq_empty
			 && t_enough_iprfs
			 && t_enough_hlprfs
			 && t_enough_fprfs
			 && t_enough_fcrprfs;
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
			 n_restart_pc = t_rob_head.in_delay_slot ? r_last_branch_target : t_rob_head.target_pc;
			 /* jmpl;rett: the jmpl's target runs, then the rett's.  Only a rett
			  * target other than jmpl target + 4 needs the delay-slot restart;
			  * the sequential case is an ordinary restart (and must be: the
			  * instruction there may itself be a branch, e.g. the call after a
			  * ta, whose own target the delay-slot mode would lose) */
			 n_restart_npc = t_rob_head.target_pc;
			 n_restart_npc_valid = (t_rob_head.opcode == S_RETT) & t_rob_head.in_delay_slot &
					       (t_rob_head.target_pc != (r_last_branch_target + 'd4));
			 n_restart_src_pc = t_rob_head.pc;
			 n_restart_why = RST_WHY_SERIALIZE;
			 n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
			 n_restart_src_is_indirect = 1'b0;
			 n_restart_valid = 1'b1;
			 n_pending_fault = 1'b0;
			 if(n_got_restart_ack)
			   begin
			      /* restart debug removed */
			      n_state = ACTIVE;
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
		    n_restart_pc = is_xflush(t_rob_head.opcode) ? t_rob_head.pc :
				   t_rob_head.in_delay_slot ? r_last_branch_target : t_rob_head.target_pc;
		    n_restart_src_pc = t_rob_head.pc;
		    n_restart_why = RST_WHY_CACHE_FLUSH;
		    n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    n_restart_npc_valid = 1'b0;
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
		    n_restart_npc_valid = 1'b0;
		    n_state = HALT_WAIT_FOR_RESTART;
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
	       /* SPARC trap (interpret.cc take_trap), at the ROB head: the trapping
		* instruction does not retire.  ET=1: the trap is taken (w_take_trap
		* moves the committed state; WRITE_EPC restarts at the trap table and
		* TRAP_L1/L2 write %l1/%l2).  ET=0: error mode, which halts. */
	       n_epc = t_rob_head.pc;
	       t_bump_rob_head = 1'b1;
	       /* a window miss (WMISS) is no trap, whatever ET: WRITE_EPC restarts at
		* it once WMISS_SEQ has made its groups resident */
	       if(r_psr_et | w_nf_skip | t_rob_head.is_wmiss)
		 begin
		    n_state = WRITE_EPC;
		 end
	       else
		 begin
		    /* write the dirty L1D (the L2 chains its own flush, as for
		     * XFLUSH) back before halting, so memory holds the final
		     * state; the L1I holds nothing dirty */
		    n_pending_break = 1'b1;
		    n_flush_req_l1d = 1'b1;
		    n_l1i_flush_complete = 1'b1;
		    n_state = FLUSH_FOR_HALT;
		 end
	    end
	  WRITE_EPC:
	    begin
	       
	       n_machine_clr = 1'b1;
	       
	       /* a trap: TBR, tt just written; an NF skip: the skipped instruction's npc;
		* a window miss: the instruction itself (a missed TRAP_L1/L2: the trap
		* vector again, the pair re-injected) */
	       n_restart_pc = (r_wm_active & !r_wm_trap) ? r_wm_pc :
			      r_nf_inj ? r_trap_npc : {r_tbr_tba, r_tbr_tt, 4'd0};
	       n_restart_src_pc = 'd0;
	       n_restart_why = RST_WHY_EXCEPTION;
	       n_restart_head_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
	       n_restart_src_is_indirect = 1'b0;
	       n_restart_valid = 1'b1;
	       n_restart_npc_valid = 1'b0;
	       if(r_wm_active & !r_wm_trap & r_wm_ds)
		 begin
		    /* a missed delay-slot instruction: then its branch's target */
		    n_restart_npc = r_wm_npc;
		    n_restart_npc_valid = 1'b1;
		 end

	       n_got_break = 1'b0;
	       n_got_ud = 1'b0;
	       t_clr_dq = 1'b1;
	       n_ds_done = 1'b1;	       
	       n_state = EXCEPTION_DRAIN;
	    end
	  SERIALIZE_IN_FAULTED_DELAY_SLOT:
	    begin
	       /* CTC1 now takes an FCR dst, so the serialize path must check the
		* non-integer free lists too -- find_lowest_set_bit hands out index
		* 0 on an empty bank, i.e. physreg 0. */
	       t_alloc = !t_rob_full && !t_uq_full
			 && !t_dq_empty
			 && t_enough_iprfs
			 && t_enough_hlprfs
			 && t_enough_fprfs
			 && t_enough_fcrprfs;
	       n_state = t_alloc ? WAIT_FOR_SERIALIZE_IN_FAULTED_DELAY_SLOT : 
			 SERIALIZE_IN_FAULTED_DELAY_SLOT;
	    end
	 WAIT_FOR_SERIALIZE_IN_FAULTED_DELAY_SLOT:
	   begin
	      if(t_rob_head.has_nullifying_delay_slot && !t_rob_head.take_br)
		begin
		   /* an annulled slot never commits and (never non-speculative) never
		    * issues: don't wait for it -- the branch retires and DRAIN drops it */
		   n_pending_fault = 1'b0;
		   n_state = ACTIVE;
		end
	      else if(t_rob_next_head_complete)
		begin
		   if(t_rob_next_head.faulted)
		     begin //todo - is this correct?
			n_state = ARCH_FAULT;
			t_bump_rob_head = 1'b1;
		     end
		   else if(t_rob_next_head.is_cache)
		     begin
			/* a flush in the slot does here what WAIT_FOR_SERIALIZE_AND_RESTART
			 * does for one at the head: wait for the earlier stores, then
			 * invalidate the L1I set its EA indexes.  Without it the funnel
			 * just retired it (DRAIN), and the code a patch store had not yet
			 * written ran stale (sparc_tests/flush_dslot.S; r9999's twin bug
			 * dropped CACHE ops the same way).  No restart: the branch's own
			 * (DRAIN) refetches after this. */
			if(!w_lsu_st_pending)
			  begin
			     n_flush_line_req_l1i = 1'b1;
			     n_flush_line_idx_l1i = t_rob_next_head.data[`LG_L1D_CL_LEN+`LG_L1I_NUM_SETS-1:`LG_L1D_CL_LEN];
			     n_l1d_flush_complete = 1'b1;          /* not flushing L1D */
			     n_l2_flush_complete  = 1'b1;          /* no L2 work for an L1I line */
			     n_state = FAULTED_DS_FLUSH;
			  end
		     end
		   else
		     begin
			n_pending_fault = 1'b0;
			n_state = ACTIVE;
		     end
		end
	   end // case: WAIT_FOR_SERIALIZE_IN_FAULTED_DELAY_SLOT
	  FAULTED_DS_FLUSH:
	    begin
	       /* the slot's L1I line is gone: back to the mispredicted branch */
	       if(n_l1i_flush_complete && n_l1d_flush_complete && n_l2_flush_complete)
		 begin
		    n_l1i_flush_complete = 1'b0;
		    n_l1d_flush_complete = 1'b0;
		    n_l2_flush_complete = 1'b0;
		    n_pending_fault = 1'b0;
		    n_state = ACTIVE;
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

	/* restart_npc_valid is set (or cleared) by every restart and held after:
	 * the l1i reads it whenever it acks, and may ack one restart more than once */
	if(t_clr_rob)
	  n_oldest_first_pending = 1'b0;
	else if((t_retire && t_rob_head.oldest_first) ||
		(t_retire_two && t_rob_next_head.oldest_first))
	  n_oldest_first_pending = 1'b0;
	else if(t_alloc && t_uop.oldest_first)
	  n_oldest_first_pending = 1'b1;

	if(t_alloc)
	  begin
	     n_in_delay_slot = t_alloc_two ? t_uop2.has_delay_slot
			       : t_uop.has_delay_slot;
	  end
	
	else if(t_clr_dq || t_clr_rob)
	  begin
	     /* a jmpl;rett restart puts the first instruction in a delay slot (its
	      * nPC, if it traps, is r_last_branch_target = the rett's target) */
	     n_in_delay_slot = n_restart_npc_valid | r_restart_npc_valid;
	  end
	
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
	if(reset)
	  begin
	     r_hilo_alloc_rat <= 'd0;
	     r_hilo_retire_rat <= 'd0;
	  end
	else
	  begin
	     r_hilo_alloc_rat <= t_rat_copy ? r_hilo_retire_rat : n_hilo_alloc_rat;
	     r_hilo_retire_rat <= n_hilo_retire_rat;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fcr_alloc_rat <= 'd0;
	     r_fcr_retire_rat <= 'd0;
	  end
	else
	  begin
	     r_fcr_alloc_rat <= t_rat_copy ? r_fcr_retire_rat : n_fcr_alloc_rat;
	     r_fcr_retire_rat <= n_fcr_retire_rat;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_icc_alloc_rat <= 'd0;
	     r_icc_retire_rat <= 'd0;
	  end
	else
	  begin
	     r_icc_alloc_rat <= t_rat_copy ? r_icc_retire_rat : n_icc_alloc_rat;
	     r_icc_retire_rat <= n_icc_retire_rat;
	  end
     end // always_ff@ (posedge clk)

   /* per entry: a reset loop over 136 (256) unpacked entries is past what
    * Verilator unrolls */
   generate
      for(genvar i = 0; i < N_INT_ARCH; i = i + 1)
	begin : int_rat
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alloc_rat[i] <= reset_preg(i);
		     r_retire_rat[i] <= reset_preg(i);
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
		  /* only the even arch indices are used (decode_sparc.sv fidx): an
		   * odd slot aliases its even neighbour and takes no register */
		  r_fp_alloc_rat[i_rat[4:0]] <= {i_rat[`LG_PRF_ENTRIES-1:1], 1'b0};
		  r_fp_retire_rat[i_rat[4:0]] <= {i_rat[`LG_PRF_ENTRIES-1:1], 1'b0};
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
	     for(integer i = 0; i < 32; i = i + 2)
	       begin
		  if(n_fp_retire_rat[i] != r_fp_retire_rat[i])
		    begin
		       fp_rrat_wr(i, 32'(n_fp_retire_rat[i]));
		    end
	       end
	  end
     end // always_ff@ (posedge clk)
`endif

   // always_ff@(negedge clk)
   //   begin
   // 	if(t_alloc) $display("alloc1 %x at cycle %d of type %d, monitor=%b", t_uop.pc, r_cycle, t_uop.op, t_uop.op == MONITOR);
   // 	if(t_alloc_two) $display("alloc2 %x at cycle %d of type %d, monitor=%b", t_uop2.pc, r_cycle, t_uop2.op, t_uop2.op == MONITOR);
   //   end
   // 	if(n_state == ACTIVE && r_state == RAT)
   // 	  begin
   // 	     $display("RESTART COMPLETE at cycle %d", r_cycle);
   // 	  end
   // 	if(t_uop.pc == 'h20d2c && t_uop.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x SLL with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop.pc, t_uop.srcA, t_alloc_uop.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(t_uop2.pc == 'h20d2c && t_uop2.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x SLL with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop2.pc, t_uop2.srcA, t_alloc_uop2.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(t_uop.pc == 'h20d28 && t_uop.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x dst %d with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop.pc, t_alloc_uop.dst, t_uop.srcA, t_alloc_uop.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
   // 	if(t_uop2.pc == 'h20d28 && t_uop2.srcA_valid)
   // 	  begin
   // 	     $display("at %d, pc %x dst %d with lsrcA = %d, psrcA = %d, uuid = %d", 
   // 		      r_cycle, t_alloc_uop2.pc, t_alloc_uop2.dst, t_uop2.srcA, t_alloc_uop2.srcA, t_alloc_uop.fetch_cycle);
   // 	  end
	
   //   end

   
   always_comb
     begin
	n_alloc_rat = r_alloc_rat;
	t_rat_wr1 = 1'b0;
	n_icc_alloc_rat = r_icc_alloc_rat;
	n_hilo_alloc_rat = r_hilo_alloc_rat;
	n_fcr_alloc_rat = r_fcr_alloc_rat;
	n_fp_alloc_rat = r_fp_alloc_rat;
	
	t_alloc_uop = t_uop;
	t_alloc_uop2 = t_uop2;
`ifdef VERILATOR
	t_alloc_uop.clear_id = r_clear_cnt;
	t_alloc_uop2.clear_id = r_clear_cnt;
`endif
	
	if(t_uop.srcA_valid)
	  begin
	     t_alloc_uop.srcA = w_rat_rd0;
	  end
	if(t_uop.srcB_valid)
	  begin
	     t_alloc_uop.srcB = w_rat_rd1;
	  end
	/* FP sources: looked up in the FP RAT (mutually exclusive with the int valids above) */
	if(t_uop.fp_srcA_valid)
	  t_alloc_uop.srcA = r_fp_alloc_rat[t_uop.srcA[4:0]];
	if(t_uop.fp_srcB_valid)
	  t_alloc_uop.srcB = r_fp_alloc_rat[t_uop.srcB[4:0]];
	if(t_uop.srcD_valid)
	  begin
	     t_alloc_uop.srcD = w_rat_rd3;   /* slot 2's port (allocates alone) */
	  end
	/* an icc reader takes the youngest icc version (srcC carries nothing) */
	if(t_uop.flags_src_valid)
	  begin
	     t_alloc_uop.icc_src = r_icc_alloc_rat;
	     t_alloc_uop.srcC_valid = 1'b0;
	  end
	else if(t_uop.srcC_valid)
	  begin
	     t_alloc_uop.srcC = w_rat_rd2;   /* slot 2's port (allocates alone) */
	  end
	if(t_uop.fp_srcC_valid)
	  t_alloc_uop.srcC = r_fp_alloc_rat[t_uop.srcC[4:0]];

	if(t_uop.hilo_src_valid)
	  begin
	     t_alloc_uop.hilo_src = r_hilo_alloc_rat;
	  end
	/* FCR source overloads the hilo_src field (mutually exclusive with hilo_src_valid) */
	else if(t_uop.fcr_src_valid)
	  begin
	     t_alloc_uop.hilo_src = `LG_HILO_PRF_ENTRIES'(r_fcr_alloc_rat);
	  end

	//2nd uop begins here
	if(t_uop2.srcA_valid)
	  begin
	     t_alloc_uop2.srcA = (t_uop.dst_valid && (t_uop.dst != 'd0) && (t_uop2.srcA == t_uop.dst)) ?
				 n_prf_entry : w_rat_rd2;
	  end
	if(t_uop2.srcB_valid )
	  begin
	     t_alloc_uop2.srcB = (t_uop.dst_valid && (t_uop.dst != 'd0) && (t_uop2.srcB == t_uop.dst)) ?
				 n_prf_entry : w_rat_rd3;
	  end
	/* FP sources for slot 1, with bypass from a slot-0 FP dst */
	if(t_uop2.fp_srcA_valid)
	  t_alloc_uop2.srcA = (t_uop.fp_dst_valid && (t_uop2.srcA[4:0] == t_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[t_uop2.srcA[4:0]];
	if(t_uop2.fp_srcB_valid)
	  t_alloc_uop2.srcB = (t_uop.fp_dst_valid && (t_uop2.srcB[4:0] == t_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[t_uop2.srcB[4:0]];
	/* slot 2 never renames srcD / srcC from the GPRs: such a uop allocates alone,
	 * from slot 1 */
	if(t_uop2.flags_src_valid)
	  begin
	     t_alloc_uop2.icc_src = t_uop.flags_dst_valid ? w_icc_entry : r_icc_alloc_rat;
	     t_alloc_uop2.srcC_valid = 1'b0;
	  end

	if(t_uop2.fp_srcC_valid)
	  t_alloc_uop2.srcC = (t_uop.fp_dst_valid && (t_uop2.srcC[4:0] == t_uop.dst[4:0])) ?
			      n_fp_prf_entry : r_fp_alloc_rat[t_uop2.srcC[4:0]];

	if(t_uop2.hilo_src_valid)
	  begin
	     t_alloc_uop2.hilo_src = t_uop.hilo_dst_valid ? n_hilo_prf_entry :
				     r_hilo_alloc_rat;
	  end
	/* FCR source for slot 1, with bypass from a slot-0 FCR dst */
	else if(t_uop2.fcr_src_valid)
	  begin
	     t_alloc_uop2.hilo_src = {{(`LG_HILO_PRF_ENTRIES-`LG_FCR_PRF_ENTRIES){1'b0}},
				      (t_uop.fcr_dst_valid ? n_fcr_prf_entry : r_fcr_alloc_rat)};
	  end
	

	if(t_alloc)
	  begin
	     if(t_uop.dst_valid)
	       begin
		  /* a write to %g0 (cmp) gets a register but leaves %g0 mapped to p0 */
		  if(t_uop.dst != 'd0)
		    begin
		       n_alloc_rat[arch_idx(t_uop.dst)] = n_prf_entry;
		    end
		  if(t_uop.flags_dst_valid)
		    begin
		       n_icc_alloc_rat = w_icc_entry;
		       t_alloc_uop.icc_dst = w_icc_entry;
		    end
		  t_alloc_uop.dst = n_prf_entry;
		  if(t_uop.dst2_valid)
		    begin
		       t_rat_wr1 = 1'b1;
		       t_alloc_uop.dst2 = n_prf_entry2;
		    end
	       end
	     else if(t_uop.fcr_dst_valid)
	       begin
		  n_fcr_alloc_rat = n_fcr_prf_entry;
		  t_alloc_uop.hilo_dst = `LG_HILO_PRF_ENTRIES'(n_fcr_prf_entry);
	       end
	     else if(t_uop.fp_dst_valid)
	       begin
		  n_fp_alloc_rat[t_uop.dst[4:0]] = n_fp_prf_entry;
		  t_alloc_uop.dst = n_fp_prf_entry;
	       end
	     /* Y (the HILO rename) beside rd: a multiply writes both */
	     if(t_uop.hilo_dst_valid)
	       begin
		  n_hilo_alloc_rat = n_hilo_prf_entry;
		  t_alloc_uop.hilo_dst = n_hilo_prf_entry;
	       end

	     t_alloc_uop.rob_ptr = r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end // if (t_alloc)

	if(t_alloc_two)
	  begin
	     if(t_uop2.dst_valid)
	       begin
		  if(t_uop2.dst != 'd0)
		    begin
		       t_rat_wr1 = 1'b1;
		    end
		  if(t_uop2.flags_dst_valid)
		    begin
		       n_icc_alloc_rat = w_icc_entry2;
		       t_alloc_uop2.icc_dst = w_icc_entry2;
		    end
		  t_alloc_uop2.dst = n_prf_entry2;
	       end
	     else if(t_uop2.fp_dst_valid)
	       begin
		  n_fp_alloc_rat[t_uop2.dst[4:0]] = n_fp_prf_entry;
		  t_alloc_uop2.dst = n_fp_prf_entry;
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
	t_rrat_wr0 = t_wm_spill | t_wm_fill;
	t_rrat_idx0 = w_wm_flat;
	t_rrat_val0 = t_wm_fill ? t_wm_preg : 'd0;   /* a spilled group maps nothing (p0 is pinned) */
	t_rrat_wr1 = 1'b0;
	t_rrat_idx1 = 'd0;
	t_rrat_val1 = 'd0;
	n_icc_retire_rat = r_icc_retire_rat;
	n_hilo_retire_rat = r_hilo_retire_rat;
	n_fcr_retire_rat = r_fcr_retire_rat;
	n_fp_retire_rat = r_fp_retire_rat;
	
	
	
	t_free_hilo = 1'b0;
	t_free_hilo_ptr = 'd0;
	t_free_fcr = 1'b0;
	t_free_fcr_ptr = 'd0;
	t_free_fp_reg = 1'b0;
	t_free_fp_reg_ptr = 'd0;
	t_free_fp_reg_two = 1'b0;
	t_free_fp_reg_two_ptr = 'd0;

	n_retire_hilo_prf_free = r_retire_hilo_prf_free;
	n_retire_fcr_prf_free = r_retire_fcr_prf_free;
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
		  if(t_rob_head.valid_flags_dst)
		    begin
		       n_icc_retire_rat = t_rob_head.icc_pdst;
		    end
		  if(t_rob_head.valid_dst2)
		    begin
		       t_rrat_wr1 = 1'b1;
		       t_rrat_idx1 = arch_idx(t_rob_head.ldst + 'd1);
		       t_rrat_val1 = t_rob_head.pdst2;
		    end
	       end
	     else if(t_rob_head.valid_fcr_dst)
	       begin
		  t_free_fcr = 1'b1;
		  t_free_fcr_ptr = t_rob_head.old_pdst[`LG_FCR_PRF_ENTRIES-1:0];
		  n_fcr_retire_rat = t_rob_head.pdst[`LG_FCR_PRF_ENTRIES-1:0];
		  n_retire_fcr_prf_free[t_rob_head.pdst[`LG_FCR_PRF_ENTRIES-1:0]] = 1'b0;
		  n_retire_fcr_prf_free[t_rob_head.old_pdst[`LG_FCR_PRF_ENTRIES-1:0]] = 1'b1;
	       end
	     else if(t_rob_head.valid_fp_dst)
	       begin
		  t_free_fp_reg = 1'b1;
		  t_free_fp_reg_ptr = t_rob_head.old_pdst;
		  n_fp_retire_rat[t_rob_head.ldst[4:0]] = t_rob_head.pdst;
		  n_retire_fp_prf_free[t_rob_head.pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
		  n_retire_fp_prf_free[t_rob_head.old_pdst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	       end
	     /* Y beside rd (only the head: t_retire_two excludes a Y writer second) */
	     if(t_rob_head.valid_hilo_dst)
	       begin
		  t_free_hilo = 1'b1;
		  t_free_hilo_ptr = t_rob_head.old_hilo_pdst;
		  n_hilo_retire_rat = t_rob_head.hilo_pdst;
		  n_retire_hilo_prf_free[t_rob_head.hilo_pdst] = 1'b0;
		  n_retire_hilo_prf_free[t_rob_head.old_hilo_pdst] = 1'b1;
	       end

	     if(t_retire_two && t_rob_next_head.valid_dst)
	       begin
		  if(t_rob_next_head.ldst != 'd0)
		    begin
		       t_rrat_wr1 = 1'b1;
		       t_rrat_idx1 = arch_idx(t_rob_next_head.ldst);
		       t_rrat_val1 = t_rob_next_head.pdst;
		    end
		  if(t_rob_next_head.valid_flags_dst)
		    begin
		       n_icc_retire_rat = t_rob_next_head.icc_pdst;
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
	t_rob_tail.valid_hilo_dst = 1'b0;
	t_rob_tail.valid_fcr_dst = 1'b0;
	t_rob_tail.valid_fp_dst = 1'b0;
	t_rob_tail.ldst  = 'd0;
	t_rob_tail.pdst  = 'd0;
	t_rob_tail.old_pdst  = 'd0;
	t_rob_tail.valid_flags_dst = 1'b0;
	t_rob_tail.icc_pdst = 'd0;
	t_rob_tail.old_icc_pdst = 'd0;
	t_rob_tail.valid_dst2 = 1'b0;
	t_rob_tail.pdst2 = 'd0;
	t_rob_tail.old_pdst2 = 'd0;
	t_rob_tail.hilo_pdst = 'd0;
	t_rob_tail.old_hilo_pdst = 'd0;
	/* renamed srcA + its arch name, for the retire trace's rename self-check */
	t_rob_tail.srcA_ptr  = t_alloc_uop.srcA;
	t_rob_tail.srcA_arch = t_uop.srcA;
	t_rob_tail.post_restart = r_post_restart_arm;
	t_rob_tail.pc = t_alloc_uop.pc;
	/* default to sequential next-PC so a serializing op restarts at pc+4;
	 * branches overwrite this with the resolved target at completion (~1963). */
	t_rob_tail.target_pc = t_alloc_uop.pc + 'd4;

	t_rob_tail.is_call = t_alloc_uop.is_call;
	t_rob_tail.is_irq = t_alloc_uop.op == IRQ;
	t_rob_tail.is_ret = t_alloc_uop.is_ret;
	t_rob_tail.is_cache  = t_alloc_uop.is_cache;
	t_rob_tail.cache_act = t_alloc_uop.cache_act;
	t_rob_tail.is_indirect = (t_alloc_uop.op == S_JMPL);
	
	t_rob_tail.is_ii = 1'b0;
	t_rob_tail.is_wmiss = 1'b0;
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

	
	t_rob_tail.in_delay_slot = r_in_delay_slot;
	t_rob_tail.dcti = r_in_delay_slot & (t_alloc_uop.is_br | t_alloc_uop.is_call | (t_alloc_uop.op == S_JMPL)) &
			  (t_alloc_uop.op != S_RETT);   /* jmpl;rett has its own restart */
	t_rob_tail.data = 'd0;
	t_rob_tail.opcode = t_alloc_uop.op;
	t_rob_tail.bpu_idx = t_alloc_uop.bpu_idx;
	t_rob_tail.br_pred = t_alloc_uop.br_pred;
	t_rob_tail.oldest_first = t_uop.oldest_first;
	
	t_rob_next_tail.faulted  = 1'b0;
	t_rob_next_tail.valid_dst  = 1'b0;
	t_rob_next_tail.valid_hilo_dst = 1'b0;
	t_rob_next_tail.valid_fcr_dst = 1'b0;
	t_rob_next_tail.valid_fp_dst = 1'b0;
	t_rob_next_tail.ldst  = 'd0;
	t_rob_next_tail.pdst  = 'd0;
	t_rob_next_tail.old_pdst  = 'd0;
	t_rob_next_tail.valid_flags_dst = 1'b0;
	t_rob_next_tail.icc_pdst = 'd0;
	t_rob_next_tail.old_icc_pdst = 'd0;
	t_rob_next_tail.valid_dst2 = 1'b0;
	t_rob_next_tail.pdst2 = 'd0;
	t_rob_next_tail.old_pdst2 = 'd0;
	t_rob_next_tail.hilo_pdst = 'd0;
	t_rob_next_tail.old_hilo_pdst = 'd0;
	t_rob_next_tail.srcA_ptr  = t_alloc_uop2.srcA;
	t_rob_next_tail.srcA_arch = t_uop2.srcA;
	t_rob_next_tail.post_restart = r_post_restart_arm & ~t_alloc;
	t_rob_next_tail.pc = t_alloc_uop2.pc;
	t_rob_next_tail.target_pc = t_alloc_uop2.pc + 'd4;
	t_rob_next_tail.opcode = t_alloc_uop2.op;
	t_rob_next_tail.is_call = t_alloc_uop2.is_call;
	t_rob_next_tail.is_irq = t_alloc_uop2.op == IRQ;
	
	t_rob_next_tail.is_ret = t_alloc_uop2.is_ret;
	t_rob_next_tail.is_cache = t_alloc_uop2.is_cache;
	t_rob_next_tail.cache_act = t_alloc_uop2.cache_act;
	t_rob_next_tail.is_indirect = (t_alloc_uop2.op == S_JMPL);
	t_rob_next_tail.is_fpe = 1'b0;
	t_rob_next_tail.fp_set_flags = 1'b0;
	t_rob_next_tail.overflow = 1'b0;
	t_rob_next_tail.trap = 1'b0;
	
	t_rob_next_tail.is_ii = 1'b0;
	t_rob_next_tail.is_wmiss = 1'b0;
	t_rob_next_tail.is_bad_addr = 1'b0;
	t_rob_next_tail.mmu = '0;
	t_rob_next_tail.is_bus_err = 1'b0;
	t_rob_next_tail.take_br = 1'b0;
	t_rob_next_tail.is_br = t_alloc_uop2.is_br;	
	t_rob_next_tail.is_store = is_store(t_alloc_uop2.op);
	
	t_rob_next_tail.in_delay_slot = r_in_delay_slot;
	t_rob_next_tail.dcti = r_in_delay_slot & (t_alloc_uop2.is_br | t_alloc_uop2.is_call | (t_alloc_uop2.op == S_JMPL)) &
			       (t_alloc_uop2.op != S_RETT);
	t_rob_next_tail.data = 'd0;
	t_rob_next_tail.bpu_idx = t_alloc_uop2.bpu_idx;
	t_rob_next_tail.br_pred = t_alloc_uop2.br_pred;
	t_rob_next_tail.oldest_first = t_uop2.oldest_first;
	
	t_rob_tail.has_delay_slot = t_alloc_uop.has_delay_slot;
	t_rob_tail.has_nullifying_delay_slot = t_alloc_uop.has_nullifying_delay_slot;
	t_rob_tail.annul_skip = t_alloc_uop.annul_skip;

	t_rob_next_tail.has_delay_slot = t_uop2.has_delay_slot;
	t_rob_next_tail.has_nullifying_delay_slot = t_uop2.has_nullifying_delay_slot;
	t_rob_next_tail.annul_skip = t_uop2.annul_skip;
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
	     if(t_uop.dst_valid)
	       begin
		  t_rob_tail.valid_dst = 1'b1;
		  /* this is correct, we do not want the renamed version */
		  t_rob_tail.ldst = t_uop.dst;
		  t_rob_tail.pdst = n_prf_entry;
		  t_rob_tail.old_pdst = w_rat_old0;
		  t_rob_tail.valid_flags_dst = t_uop.flags_dst_valid;
		  t_rob_tail.icc_pdst = w_icc_entry;
		  t_rob_tail.old_icc_pdst = r_icc_alloc_rat;
		  t_rob_tail.valid_dst2 = t_uop.dst2_valid;
		  t_rob_tail.pdst2 = n_prf_entry2;
		  t_rob_tail.old_pdst2 = w_rat_old1;   /* slot 2's port (an ldd allocates alone) */
	       end
	     else if(t_uop.fcr_dst_valid)
	       begin
		  t_rob_tail.valid_fcr_dst = 1'b1;
		  t_rob_tail.pdst = {{(`LG_PRF_ENTRIES-`LG_FCR_PRF_ENTRIES){1'b0}}, n_fcr_prf_entry};
		  t_rob_tail.old_pdst = {{(`LG_PRF_ENTRIES-`LG_FCR_PRF_ENTRIES){1'b0}}, r_fcr_alloc_rat};
	       end
	     else if(t_uop.fp_dst_valid)
	       begin
		  t_rob_tail.valid_fp_dst = 1'b1;
		  t_rob_tail.ldst = t_uop.dst;
		  t_rob_tail.pdst = n_fp_prf_entry;
		  t_rob_tail.old_pdst = r_fp_alloc_rat[t_uop.dst[4:0]];
	       end
	     if(t_uop.hilo_dst_valid)
	       begin
		  t_rob_tail.valid_hilo_dst = 1'b1;
		  t_rob_tail.hilo_pdst = n_hilo_prf_entry;
		  t_rob_tail.old_hilo_pdst = r_hilo_alloc_rat;
	       end
	     
	     if(t_fold_uop)
	       begin
`ifdef ENABLE_CYCLE_ACCOUNTING
		  t_rob_tail.complete_cycle = r_cycle;
`endif		  
		  if(t_uop.op == II)
		    begin
		       t_rob_tail.faulted = 1'b1;
		       t_rob_tail.is_ii = 1'b1;
		       t_rob_tail.data = `MEM_WIDTH'(t_uop.imm[7:0]);   /* the decode trap type */
		       t_rob_tail.mmu = t_uop.mmu;   /* an instruction_access_exception's FSR */
		    end
		  else if(t_uop.op == IRQ)
		    begin
		       t_rob_tail.faulted = 1'b1;
		    end
		  else if(t_uop.op == WMISS)
		    begin
		       t_rob_tail.faulted = 1'b1;
		       t_rob_tail.is_wmiss = 1'b1;
		       t_rob_tail.data = `MEM_WIDTH'(t_uop.imm[8:0]);   /* {re-inject trap, needed groups} */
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
	     //t_uop.has_delay_slot
	     t_rob_next_tail.in_delay_slot = t_uop.has_delay_slot;
	     t_rob_next_tail.dcti = t_uop.has_delay_slot & (t_uop2.is_br | t_uop2.is_call | (t_uop2.op == S_JMPL)) &
				    (t_uop2.op != S_RETT);

	     if(t_uop2.dst_valid)
	       begin
		  t_rob_next_tail.valid_dst = 1'b1;
		  /* this is correct, we do not want the renamed version */
		  t_rob_next_tail.ldst = t_uop2.dst;
		  t_rob_next_tail.pdst = n_prf_entry2;
		  t_rob_next_tail.old_pdst = (t_uop.dst_valid && (t_uop.dst != 'd0) && (t_uop.dst == t_uop2.dst)) ?
					     t_rob_tail.pdst : w_rat_old1;
		  t_rob_next_tail.valid_flags_dst = t_uop2.flags_dst_valid;
		  t_rob_next_tail.icc_pdst = w_icc_entry2;
		  t_rob_next_tail.old_icc_pdst = t_uop.flags_dst_valid ? w_icc_entry : r_icc_alloc_rat;
	       end
	     else if(t_uop2.fp_dst_valid)
	       begin
		  t_rob_next_tail.valid_fp_dst = 1'b1;
		  t_rob_next_tail.ldst = t_uop2.dst;
		  t_rob_next_tail.pdst = n_fp_prf_entry;
		  t_rob_next_tail.old_pdst = (t_uop.fp_dst_valid && (t_uop.dst == t_uop2.dst)) ? t_rob_tail.pdst : r_fp_alloc_rat[t_uop2.dst[4:0]];
	       end




	     if(t_fold_uop2)
	       begin
`ifdef ENABLE_CYCLE_ACCOUNTING
		  t_rob_next_tail.complete_cycle = r_cycle;
`endif		  
		  if(t_uop2.op == II)
		    begin
		       t_rob_next_tail.faulted = 1'b1;
		       t_rob_next_tail.is_ii = 1'b1;
		       t_rob_next_tail.data = `MEM_WIDTH'(t_uop2.imm[7:0]);
		       t_rob_next_tail.mmu = t_uop2.mmu;
		    end
		  else if(t_uop2.op == IRQ)
		    begin
		       t_rob_next_tail.faulted = 1'b1;
		    end
		  else if(t_uop2.op == WMISS)
		    begin
		       t_rob_next_tail.faulted = 1'b1;
		       t_rob_next_tail.is_wmiss = 1'b1;
		       t_rob_next_tail.data = `MEM_WIDTH'(t_uop2.imm[8:0]);
		    end
	       end // if (t_fold_uop2)
	  end // if (t_alloc_two)
	
	

	

     end // always_comb
   


   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     r_rob_complete <= 'd0;
	     r_rob_sd_complete <= 'd0;
	     r_rob_is_mem <= 'd0;
	  end
	else
	  begin
	     if(t_alloc)
	       begin
		  r_rob_is_mem[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop.is_mem;
		  r_rob_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_fold_uop;
		  /* must match exec.sv w_uop_has_sdata: an FP store's data operand is
		   * fp_srcB (srcB_valid=0).  Without the fp term sdc1/swc1 retired
		   * BEFORE their data half was read; the src physreg could then be
		   * freed + reallocated (find-lowest free list) to a younger load that
		   * sits behind the dataless graduated store in the L1D -> deadlock
		   * (applu jacld_ wedge), or to an op that completes -> wrong store data. */
		  /* a store waits for its data; an ldd for its parked rd+1 (exec.sv) */
		  r_rob_sd_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !(t_uop.is_mem & (t_uop.srcB_valid | (t_uop.fp_srcB_valid & t_uop.is_store) | t_uop.dst2_valid));
	       end
	     if(t_alloc_two)
	       begin
		  r_rob_is_mem[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop2.is_mem;
		  r_rob_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_fold_uop2;
		  r_rob_sd_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !(t_uop2.is_mem & (t_uop2.srcB_valid | (t_uop2.fp_srcB_valid & t_uop2.is_store) | t_uop2.dst2_valid));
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

	     if(core_mem_rsp_valid)
	       begin
		  //$display("rob entry %d marked complete by mem port", core_mem_rsp.rob_ptr);
		  r_rob_complete[core_mem_rsp.rob_ptr] <= 1'b1;
	       end

	     if(t_core_store_data_ptr_valid)
	       begin
		  r_rob_sd_complete[t_core_store_data_ptr] <= 1'b1;
	       end
	     if(w_ldd_lo_done)
	       begin
		  r_rob_sd_complete[w_ldd_lo_rob] <= 1'b1;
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
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_fpe <= t_complete_bundle_2.faulted;
		     r_rob_odd[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fp_set_flags <= 1'b1;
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
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].is_fpe <= t_complete_bundle_2.faulted;
		     r_rob_even[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:1]].fp_set_flags <= 1'b1;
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
		  /* FP IEEE flags side-band (1W), read at retire (see core_fcsr_*) */
		  r_fp_flags[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_2.fp_flags;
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
	t_clr_mask = uq_wait|mq_wait|fp_uq_wait;
	if(t_complete_valid_1)
	  begin
	     t_clr_mask[t_complete_bundle_1.rob_ptr] = 1'b1;
	  end
	if(t_complete_valid_2)
	  begin
	     t_clr_mask[t_complete_bundle_2.rob_ptr] = 1'b1;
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
	     t_snp_mark[i] = snp_done && r_ld_v[i] && (r_ld_line[i] == snp_line) &&
			     (r_ld_done[i] || (core_mem_rsp_valid && core_mem_rsp.cached_ld &&
					       (core_mem_rsp.rob_ptr == `LG_ROB_ENTRIES'(i)))) &&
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
	     r_ld_line[core_mem_req.rob_ptr] <= core_mem_req.addr[11:4];
	  end
     end // always_ff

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
			      r_rob_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	
	t_rob_next_head_complete = r_rob_sd_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
				   r_rob_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
     end // always_comb

   

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i < N_HILO_ENTRIES; i = i + 1)
	       begin
		  r_hilo_prf_free[i] <= (i==0) ? 1'b0 : 1'b1;
		  r_retire_hilo_prf_free[i] <= (i==0) ? 1'b0 : 1'b1;
	       end
	  end
	else
	  begin
	     r_hilo_prf_free <= t_rat_copy ? r_retire_hilo_prf_free : n_hilo_prf_free;
	     r_retire_hilo_prf_free <= n_retire_hilo_prf_free;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i < N_FCR_ENTRIES; i = i + 1)
	       begin
		  r_fcr_prf_free[i] <= (i==0) ? 1'b0 : 1'b1;
		  r_retire_fcr_prf_free[i] <= (i==0) ? 1'b0 : 1'b1;
	       end
	  end
	else
	  begin
	     r_fcr_prf_free <= t_rat_copy ? r_retire_fcr_prf_free : n_fcr_prf_free;
	     r_retire_fcr_prf_free <= n_retire_fcr_prf_free;
	  end
     end // always_ff@ (posedge clk)
   
   


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* the initial RAT maps the 16 used (even) arch pairs to physical 0, 2,
	      * .. 30 (the odd slots alias them): only those are taken */
	     for(integer i = 0; i < N_FP_PRF_ENTRIES; i = i + 1)
	       begin
		  r_fp_prf_free[i] <= ((i < 32) && ((i % 2) == 0)) ? 1'b0 : 1'b1;
		  r_retire_fp_prf_free[i] <= ((i < 32) && ((i % 2) == 0)) ? 1'b0 : 1'b1;
	       end
	  end
	else
	  begin
	     r_fp_prf_free <= t_rat_copy ? r_retire_fp_prf_free : n_fp_prf_free;
	     r_retire_fp_prf_free <= n_retire_fp_prf_free;
	  end
     end // always_ff@ (posedge clk)



   
   find_lowest_set_bit#(`LG_HILO_PRF_ENTRIES) ffs_hilo(.in(r_hilo_prf_free),
						 .y(t_hilo_ffs));

   find_lowest_set_bit#(`LG_FCR_PRF_ENTRIES) ffs_fcr(.in(r_fcr_prf_free),
						.y(t_fcr_ffs));
   always_comb
     begin
	n_fcr_prf_free = r_fcr_prf_free;
	n_fcr_prf_entry = t_fcr_ffs[`LG_FCR_PRF_ENTRIES-1:0];

	if(t_alloc & t_uop.fcr_dst_valid)
	  begin
	     n_fcr_prf_free[n_fcr_prf_entry] = 1'b0;
	  end
	if(t_free_fcr)
	  begin
	     n_fcr_prf_free[t_free_fcr_ptr] = 1'b1;
	  end
     end // always_comb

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
	w_fp_dst_is_mem = (t_alloc & t_uop.fp_dst_valid) ? t_uop.is_mem :
			  (t_alloc_two & t_uop2.fp_dst_valid) ? t_uop2.is_mem : 1'b0;
	/* zero-extended into the integer-width uop/ROB register fields */
	n_fp_prf_entry = {{(`LG_PRF_ENTRIES-`LG_FP_PRF_ENTRIES){1'b0}},
			  (w_fp_dst_is_mem ? t_fp_ffs1[`LG_FP_PRF_ENTRIES-1:0] : t_fp_ffs0[`LG_FP_PRF_ENTRIES-1:0])};
	if(t_alloc & t_uop.fp_dst_valid)
	  n_fp_prf_free[n_fp_prf_entry[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	if(t_alloc_two & t_uop2.fp_dst_valid)
	  n_fp_prf_free[n_fp_prf_entry[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	if(t_free_fp_reg)
	  n_fp_prf_free[t_free_fp_reg_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	if(t_free_fp_reg_two)
	  n_fp_prf_free[t_free_fp_reg_two_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
     end

   always_comb
     begin
	n_hilo_prf_free = r_hilo_prf_free;
	n_hilo_prf_entry = t_hilo_ffs[`LG_HILO_PRF_ENTRIES-1:0];
	
	if(t_alloc & t_uop.hilo_dst_valid)
	  begin
	     n_hilo_prf_free[n_hilo_prf_entry] = 1'b0;
	  end
	if(t_free_hilo)
	  begin
	     n_hilo_prf_free[t_free_hilo_ptr] = 1'b1;
	  end
	
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_bank_sel <= reset ? 1'b0 : ~r_bank_sel;
     end

   always_comb
     begin
	/* uop1 takes the bank_sel parity, uop2 the opposite (the two renamed dsts
	 * differ even within one bank); bank chosen by is_mem. */
	if(t_uop.is_mem)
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
	/* ldd's rd+1 (the second allocator) is a load result too: the MEM bank */
	if(t_uop2.is_mem | t_uop.dst2_valid)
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
    * displaces (old_pdst; an ldd's rd+1 old_pdst2); one whose rd is %g0 (an
    * icc-only writer such as cmp) frees its own pdst, which nothing maps.  A
    * window spill (WMISS_SEQ) frees the group's registers, a fill takes them. */
   wire w_ret0 = t_retire & t_rob_head.valid_dst;
   wire w_ret0_gpr = w_ret0 & (t_rob_head.ldst != 'd0);
   wire w_ret0_dst2 = w_ret0 & t_rob_head.valid_dst2;   /* ldd: always retires as the head */
   wire w_ret1 = t_retire & t_retire_two & t_rob_next_head.valid_dst;
   wire w_ret1_gpr = w_ret1 & (t_rob_next_head.ldst != 'd0);
   wire [`LG_PRF_ENTRIES-1:0] w_free0 = w_ret0_gpr ? t_rob_head.old_pdst : t_rob_head.pdst;
   wire [`LG_PRF_ENTRIES-1:0] w_free1 = w_ret1_gpr ? t_rob_next_head.old_pdst : t_rob_next_head.pdst;
   /* two free ports, as the retire RAT: port 0 is the head or a WMISS_SEQ spill
    * (no retire in WMISS_SEQ), port 1 an ldd's rd+1 or the second retiree (an
    * ldd retires alone).  Port 1 pushes after port 0. */
   wire w_fp0_set = w_ret0 | t_wm_spill;
   wire [`LG_PRF_ENTRIES-1:0] w_fp0_set_idx = t_wm_spill ? t_wm_preg : w_free0;
   wire w_fp1_set = w_ret0_dst2 | w_ret1;
   wire [`LG_PRF_ENTRIES-1:0] w_fp1_set_idx = w_ret0_dst2 ? t_rob_head.old_pdst2 : w_free1;

   /* the integer free list: four FIFOs of free physical register numbers
    * (free_fifo.sv), one per PRF quadrant.  p[LG_PRF_ENTRIES-1] selects the
    * ALU(0)/MEM(1) half, p[0] the parity; pool index {half, parity}.  Rename pops
    * at most one register per pool per cycle (slot 2 takes the other parity);
    * retire pushes the registers it frees and commits the ones it allocated;
    * recovery (t_rat_copy, and all of WMISS_SEQ, which follows a flush) returns
    * the in-flight allocations by moving each head back to its retire head. */
   localparam N_POOL = N_PRF_ENTRIES/4;
   localparam LG_N_POOL = `LG_PRF_ENTRIES-2;

   function automatic logic [1:0] gpr_pool(input logic [`LG_PRF_ENTRIES-1:0] p);
      begin
	 gpr_pool = {p[`LG_PRF_ENTRIES-1], p[0]};
      end
   endfunction // gpr_pool

   /* after reset each pool is filled two entries a cycle (N_POOL/2 cycles; the
    * pools read empty until then, which stalls rename and a window fill).  Pool
    * entry j is physical register {half, j, parity}; the ALU pools skip j < 4,
    * p0..p7 (p0 is pinned, p1..p7 are the reset mappings of %g1..%g7). */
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
   wire w_pop1 = t_alloc & t_uop.dst_valid;
   wire w_pop2 = (t_alloc_two & t_uop2.dst_valid) | (t_alloc & t_uop.dst2_valid);
   wire w_fl_recover = t_rat_copy | (r_state == WMISS_SEQ);

   logic [`LG_PRF_ENTRIES-1:0] w_fl_head[3:0];
   logic 		       w_fl_empty[3:0];
   logic [LG_N_POOL:0] 	       w_fl_count[3:0];

   generate
      for(genvar q = 0; q < 4; q = q + 1)
	begin : int_fl
	   localparam logic HALF = q[1];
	   localparam logic PAR = q[0];
	   localparam integer SKIP = HALF ? 0 : 4;
	   wire [LG_N_POOL-1:0] w_k0 = {r_fl_idx, 1'b0};
	   wire [LG_N_POOL-1:0] w_k1 = {r_fl_idx, 1'b1};
	   wire [LG_N_POOL-1:0] w_j0 = w_k0 + LG_N_POOL'(SKIP);
	   wire [LG_N_POOL-1:0] w_j1 = w_k1 + LG_N_POOL'(SKIP);
	   wire w_init0 = r_fl_init & (32'(w_k0) < (N_POOL - SKIP));
	   wire w_init1 = r_fl_init & (32'(w_k1) < (N_POOL - SKIP));
	   wire w_c0 = w_push0_ok & (gpr_pool(w_fp0_set_idx) == q);
	   wire w_c1 = w_push1_ok & (gpr_pool(w_fp1_set_idx) == q);
	   wire w_pop = (w_pop1 & (t_gpr_pool == q)) | (w_pop2 & (t_gpr_pool2 == q)) |
			(t_wm_fill & (gpr_pool(t_wm_preg) == q));
	   wire [1:0] w_commit = {1'b0, w_ret0 & (gpr_pool(t_rob_head.pdst) == q)} +
				 {1'b0, w_ret0_dst2 & (gpr_pool(t_rob_head.pdst2) == q)} +
				 {1'b0, w_ret1 & (gpr_pool(t_rob_next_head.pdst) == q)} +
				 {1'b0, t_wm_fill & (gpr_pool(t_wm_preg) == q)};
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
	if(t_alloc & t_uop.flags_dst_valid)
	  begin
	     n_icc_prf_free[w_icc_entry] = 1'b0;
	  end
	if(t_alloc_two & t_uop2.flags_dst_valid)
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
	     /* version 0 holds the reset (or checkpoint) icc */
	     r_icc_prf_free <= {{(N_ICC_PRF_ENTRIES-1){1'b1}}, 1'b0};
	     r_retire_icc_prf_free <= {{(N_ICC_PRF_ENTRIES-1){1'b1}}, 1'b0};
	  end
	else
	  begin
	     r_icc_prf_free <= t_rat_copy ? r_retire_icc_prf_free : n_icc_prf_free;
	     r_retire_icc_prf_free <= n_retire_icc_prf_free;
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
	     if(!reset && t_alloc && t_uop.dst_valid && (r_retire_rat[i] == n_prf_entry) && (i != 0))
	       $display("[DBLALLOC] cyc=%0d p%0d allocated to pc=%x but retire RAT maps r%0d to it", r_cycle, n_prf_entry, t_uop.pc, i);
	     if(!reset && t_alloc_two && t_uop2.dst_valid && (r_retire_rat[i] == n_prf_entry2) && (i != 0))
	       $display("[DBLALLOC] cyc=%0d p%0d allocated (slot 2) to pc=%x but retire RAT maps r%0d to it", r_cycle, n_prf_entry2, t_uop2.pc, i);
	  end
     end
`endif

   logic t_dec0_in_delay_slot, t_dec1_in_delay_slot;
   logic n_dec_delay_slot, r_dec_delay_slot;
   
   always_comb
     begin
	n_dec_delay_slot = r_dec_delay_slot;
	t_dec0_in_delay_slot = 1'b0;
	t_dec1_in_delay_slot = 1'b0;
	
	if(t_push_dq_two)
	  begin
	     if(r_dec_delay_slot)
	       begin
		  t_dec0_in_delay_slot = 1'b1;
		  n_dec_delay_slot = insn_two.is_branch;
	       end
	     else
	       begin
		  if(insn.is_branch)
		    begin
		       t_dec1_in_delay_slot = 1'b1;
		    end
		  else if(insn_two.is_branch)
		    begin
		       n_dec_delay_slot = 1'b1;
		    end
	       end
	  end // if (t_push_dq_two)
	else if(t_push_dq_one)
	  begin
	     if(r_dec_delay_slot)
	       begin
		  t_dec0_in_delay_slot = 1'b1;
		  n_dec_delay_slot = 1'b0;
	       end
	     else
	       begin
		  if(insn.is_branch)
		    begin
		       n_dec_delay_slot = 1'b1;		       
		    end
	       end
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_dec_delay_slot <= 1'b0;
	  end
	else
	  begin
	     /* also reset when only the DQ is cleared (serialize / CACHE_FLUSH /
	      * HALT / exception restarts, none of which restart INTO a delay slot):
	      * a stale 1 made the refetched first branch look like a delay slot, so
	      * ITS real delay slot looked like an ordinary insn and the irq/xflush
	      * injection could replace it (caught on silicon: IRIX swtch lost a
	      * delay-slot `lw s2` -> KERNEL FAULT badvaddr 0x1e8). */
	     r_dec_delay_slot <= (t_clr_rob | t_clr_dq) ? 1'b0 : n_dec_delay_slot;
	  end
     end // always_ff@ (posedge clk)
   //t_push_dq_one
   //t_push_dq_two

   

   /* SPARC state outside the renamed registers (icc rides in the integer PRF,
    * Y on the HILO rename).  Committed values, changed at retire: SAVE/RESTORE
    * move CWP; WRPSR/WRWIM/WRTBR and RETT are serializing, so nothing younger
    * has decoded against the old values when they retire. */
   logic		  r_psr_s, n_psr_s;
   assign psr_s = r_psr_s;
   logic		  r_psr_ps, n_psr_ps;
   logic		  r_psr_et, n_psr_et;
   logic		  r_psr_ef, n_psr_ef;
   logic [3:0]		  r_psr_pil, n_psr_pil;
   logic [`LG_NWINDOWS-1:0] r_arch_cwp, n_arch_cwp;
   logic [`NWINDOWS-1:0]  r_wim, n_wim;
   logic [31:12] 	  r_tbr_tba, n_tbr_tba;
   logic [7:0] 		  r_tbr_tt, n_tbr_tt;   /* written when a trap is taken */
   /* the decode-time (speculative) CWP: the window the next decoded instruction
    * names its registers in.  Reloaded from the committed CWP whenever the decode
    * queue is cleared (every restart path clears it) or a CWP-writing serializing
    * op retires. */
   logic [`LG_NWINDOWS-1:0] r_dec_cwp, n_dec_cwp;
   wire [`LG_NWINDOWS-1:0] w_dec0_next_cwp, w_dec1_next_cwp;

`ifdef VERILATOR
   /* checkpoint resume: the state registers at reset (0 = PSR, 1 = WIM, 2 = TBR) */
   import "DPI-C" function int have_checkpoint();
   import "DPI-C" function int ckpt_sreg(input int id);
`endif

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
	if(!reset && w_take_trap)
	  begin
	     $display("[FREE] cyc %0d trap tt %02x pc %x ds %b: free %0d", r_cycle, w_trap_tt, t_rob_head.pc,
		      t_rob_head.in_delay_slot, 32'(w_fl_count[0]) + 32'(w_fl_count[1]) + 32'(w_fl_count[2]) + 32'(w_fl_count[3]));
	  end
	if(!reset && (r_state == WAIT_FOR_SERIALIZE_AND_RESTART) && (r_ser_dbg == 32'd5000))
	  begin
	     $display("[SERSTALL] cyc %0d head pc %x op %0d complete %b st_pending %b memq_empty %b", r_cycle, t_rob_head.pc, t_rob_head.opcode,
		      t_rob_head_complete, w_lsu_st_pending, memq_empty);
	  end
	if(!reset && (r_stall_dbg == 32'd5000))
	  begin
	     $display("[STALL] cyc %0d state %0d: dq head pc %x op %0d ser %b ii %b | rob_full %b uq_full %b iprf %b hlprf %b fprf %b fcrprf %b trap_inj %b dec_hold %b ds %b",
		      r_cycle, r_state, t_uop.pc, t_uop.op, t_uop.serializing_op, (t_uop.op == II), t_rob_full, t_uq_full,
		      t_enough_iprfs, t_enough_hlprfs, t_enough_fprfs, t_enough_fcrprfs, r_trap_inj, w_dec_hold, r_ds_done);
	  end
     end
`endif

`ifdef VERILATOR
   /* the committed PSR fields, CWP and WIM after each retire cycle, for the
    * checker (top.cc compares them with the ISS's: hidden window state otherwise
    * shows only at the next window trap that goes differently) */
   import "DPI-C" function void rtl_sregs(input int psr, input int wim);
   always_ff@(posedge clk)
     begin
	if(!reset && t_retire)
	  begin
	     rtl_sregs(int'({n_psr_ef, n_psr_pil, n_psr_s, n_psr_ps, n_psr_et, 5'(n_arch_cwp)}), int'(n_wim));
	  end
     end
`endif

   /* ---- SPARC traps ---- */
   /* the trap type of the faulting ROB head: decode traps (II) and exec traps
    * carry it in data[7:0]; an exec op that is not implemented is
    * illegal_instruction; a misaligned access mem_address_not_aligned */
   wire [7:0] w_trap_tt = (t_rob_head.is_ii | t_rob_head.trap) ?
			  ((t_rob_head.data[7:0] != 8'd0) ? t_rob_head.data[7:0] : 8'h02) :
			  t_rob_head.is_bad_addr ? 8'h07 :
			  t_rob_head.mmu.fault ? 8'h09 :   /* data_access_exception */
			  t_rob_head.is_bus_err ? 8'h29 :
			  t_rob_head.is_fpe ? 8'h08 :   /* fp_exception */
			  8'h02;
   /* the ROB head is a CTI in another CTI's delay slot (a DCTI couple) */
   wire w_head_dcti = t_rob_head.dcti;
   /* nPC of the trapped instruction: a delay slot's is its branch's target */
   wire [`M_WIDTH-1:0] w_trap_npc = t_rob_head.in_delay_slot ? r_last_branch_target : (t_rob_head.pc + 'd4);
   /* MCR.NF: a data-access fault at the ROB head is recorded (mmu_fault_valid)
    * but not trapped, whatever ET is: the instruction is skipped -- its access
    * was never made, a load's rd keeps its value -- and execution goes on at its
    * npc (interpret.cc: "the access is dropped") */
   wire w_nf_skip = (r_state == ARCH_FAULT) & t_rob_head.mmu.fault & mmu_ctrl_nf;
   wire w_take_trap = (r_state == ARCH_FAULT) & r_psr_et & !w_nf_skip & !t_rob_head.is_wmiss;
   /* an fp_exception's ftt: an FPop the FPU punted (a denormal operand or a tiny
    * result: unfinished_FPop) or one with an enabled IEEE exception (exec.sv
    * w_fp_fault), or an unimplemented FPop (decode: II with tt 8) */
   wire w_fpe_ii = t_rob_head.is_ii & (t_rob_head.data[7:0] == 8'h08);
   wire w_fsr_trap = w_take_trap & (t_rob_head.is_fpe | w_fpe_ii);
   wire [2:0] w_fsr_ftt = w_fpe_ii ? 3'd3 :
			  r_fp_flags[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]][5] ? 3'd2 : 3'd1;
   assign trap_taken = w_take_trap;
   assign trap_taken_tt = w_trap_tt;
   assign trap_taken_pc = t_rob_head.pc[31:0];
   /* an interrupt the next decoded instruction takes instead of executing: traps
    * enabled and the level above PIL (15 is non-maskable).  PSR writes serialize
    * decode, so the committed ET/PIL are the ones in force here. */
   wire w_irq = r_psr_et & (irl != 4'd0) & ((irl == 4'd15) | (irl > r_psr_pil));
   /* the fault status/address are recorded with the trap, never for a wrong-path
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
	     $display(">>>>>>>> at cycle %0d, trap tt %02x at pc %x npc %x, et %b",
		      r_cycle, w_trap_tt, t_rob_head.pc, w_trap_npc, r_psr_et);
	  end
     end
`endif
   logic r_trap_inj, n_trap_inj;
   /* the injection is an NF skip's single NOP (w_nf_uop), not a trap's TRAP_L1/L2 */
   logic r_nf_inj, n_nf_inj;
   logic [`M_WIDTH-1:0] r_trap_pc, r_trap_npc;
   always_ff@(posedge clk)
     begin
	r_trap_inj <= reset ? 1'b0 : n_trap_inj;
	r_nf_inj <= reset ? 1'b0 : n_nf_inj;
	if(w_take_trap | w_nf_skip)
	  begin
	     r_trap_pc <= t_rob_head.pc;
	     r_trap_npc <= w_trap_npc;
	  end
     end


   /* ---- window-miss sequencer (WMISS_SEQ) ----
    * With the machine drained (only committed state left: alloc RAT == retire
    * RAT once RAT copies it), make the missing instruction's groups resident:
    * while more than WIN_RESIDENT_GROUPS would be, spill the resident group
    * farthest from it (16 cycles: PRF -> backing RF through exec's store-data
    * read port, release each register); then fill each missing group (16
    * cycles: backing RF -> a fresh ALU-half register through the ALU write
    * port).  Then RAT, and the restart at the instruction. */
   logic [7:0] 		r_grp_res, n_grp_res;   /* resident window groups */
   logic 		r_wm_active;            /* a window miss, ARCH_FAULT .. WMISS_SEQ */
   logic [7:0] 		r_wm_need;
   logic 		r_wm_trap, r_wm_ds;
   logic [`M_WIDTH-1:0] r_wm_pc, r_wm_npc;
   logic [1:0] 		r_wm_phase, n_wm_phase;   /* 0 decide, 1 spill, 2 fill, 3 settle */
   logic [2:0] 		r_wm_grp, n_wm_grp;
   logic [4:0] 		r_wm_idx, n_wm_idx;
   logic 		t_wm_spill, t_wm_fill, t_wm_done;
   logic [`LG_PRF_ENTRIES-1:0] t_wm_preg;
   wire [LG_N_INT_ARCH-1:0] w_wm_flat = LG_N_INT_ARCH'(8) + LG_N_INT_ARCH'({r_wm_grp, r_wm_idx[3:0]});
   wire w_wm_start = (r_state == ARCH_FAULT) & t_rob_head.is_wmiss;

   always_comb
     begin
	n_grp_res = r_grp_res;
	n_wm_phase = r_wm_phase;
	n_wm_grp = r_wm_grp;
	n_wm_idx = r_wm_idx;
	t_wm_spill = 1'b0;
	t_wm_fill = 1'b0;
	t_wm_done = 1'b0;
	t_wm_preg = r_retire_rat[w_wm_flat];
	if(r_state == WMISS_SEQ)
	  begin
	     case(r_wm_phase)
	       2'd0:
		 begin
		    n_wm_idx = 'd0;
		    if(wm_popcnt(r_grp_res | r_wm_need) > 4'(`WIN_RESIDENT_GROUPS))
		      begin
			 n_wm_grp = wm_victim(r_grp_res & ~r_wm_need, wm_lowest(r_wm_need));
			 n_wm_phase = 2'd1;
		      end
		    else if((r_wm_need & ~r_grp_res) != 8'd0)
		      begin
			 n_wm_grp = wm_lowest(r_wm_need & ~r_grp_res);
			 n_wm_phase = 2'd2;
		      end
		    else
		      begin
			 n_wm_phase = 2'd3;
		      end
		 end
	       2'd1:
		 begin
		    t_wm_spill = 1'b1;
		    n_wm_idx = r_wm_idx + 'd1;
		    if(r_wm_idx == 'd15)
		      begin
			 n_grp_res[r_wm_grp] = 1'b0;
			 n_wm_phase = 2'd0;
		      end
		 end
	       2'd2:
		 begin
		    /* waits for a free ALU-half register (the pools fill after reset) */
		    if(!(w_alu_even_full && w_alu_odd_full))
		      begin
			 t_wm_fill = 1'b1;
			 t_wm_preg = !w_alu_even_full ? w_ffs_alu_even[`LG_PRF_ENTRIES-1:0] :
				     w_ffs_alu_odd[`LG_PRF_ENTRIES-1:0];
			 n_wm_idx = r_wm_idx + 'd1;
			 if(r_wm_idx == 'd15)
			   begin
			      n_grp_res[r_wm_grp] = 1'b1;
			      n_wm_phase = 2'd0;
			   end
		      end
		 end
	       default:
		 begin
		    /* two cycles for exec's last backing-RF read and PRF write */
		    n_wm_idx = r_wm_idx + 'd1;
		    if(r_wm_idx == 'd2)
		      begin
			 t_wm_done = 1'b1;
			 n_wm_phase = 2'd0;
			 n_wm_idx = 'd0;
		      end
		 end
	     endcase // case (r_wm_phase)
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_grp_res <= 8'd0;
	     r_wm_active <= 1'b0;
	     r_wm_phase <= 2'd0;
	     r_wm_grp <= 3'd0;
	     r_wm_idx <= 5'd0;
	  end
	else
	  begin
	     r_grp_res <= n_grp_res;
	     r_wm_active <= w_wm_start ? 1'b1 : (t_wm_done ? 1'b0 : r_wm_active);
	     r_wm_phase <= n_wm_phase;
	     r_wm_grp <= n_wm_grp;
	     r_wm_idx <= n_wm_idx;
	  end
	if(w_wm_start)
	  begin
	     r_wm_need <= t_rob_head.data[7:0];
	     r_wm_trap <= t_rob_head.data[8];
	     r_wm_pc <= t_rob_head.pc;
	     r_wm_npc <= w_trap_npc;
	     r_wm_ds <= t_rob_head.in_delay_slot;
	  end
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   /* window-miss statistics */
   logic [63:0] r_wm_dbg_miss, r_wm_dbg_spill, r_wm_dbg_fill;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_wm_dbg_miss <= 'd0;
	     r_wm_dbg_spill <= 'd0;
	     r_wm_dbg_fill <= 'd0;
	  end
	else
	  begin
	     r_wm_dbg_miss <= r_wm_dbg_miss + {63'd0, w_wm_start};
	     r_wm_dbg_spill <= r_wm_dbg_spill + {63'd0, t_wm_spill && (r_wm_idx == 'd15)};
	     r_wm_dbg_fill <= r_wm_dbg_fill + {63'd0, t_wm_fill && (r_wm_idx == 'd15)};
	  end
     end
   final
     begin
	$display("[WMISS] window misses %0d, group spills %0d, group fills %0d", r_wm_dbg_miss, r_wm_dbg_spill, r_wm_dbg_fill);
     end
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

   /* flat arch index of r in window w (decode_sparc.sv widx) */
   function automatic logic [`LG_PRF_ENTRIES-1:0] arch_widx(input logic [`LG_NWINDOWS-1:0] w, input logic [4:0] r);
      logic [`LG_NWINDOWS+3:0] t;
      begin
	 t = {w, 4'b0000} + {{(`LG_NWINDOWS-1){1'b0}}, r - 5'd8};
	 arch_widx = 'd8 + `LG_PRF_ENTRIES'(t);
      end
   endfunction // arch_widx

   /* TRAP_L1 / TRAP_L2: "sethi" the trapped pc / npc into %l1 / %l2 (r17 / r18)
    * of the new window, pushed into the empty decode queue ahead of the handler */
   function automatic uop_t trap_uop(input opcode_t op, input logic [`LG_PRF_ENTRIES-1:0] dst,
				     input logic [`M_WIDTH-1:0] v, input logic [`M_WIDTH-1:0] pc);
      uop_t u;
      begin
	 u = '0;
	 u.op = op;
	 u.dst = dst;
	 u.dst_valid = 1'b1;
	 u.is_int = 1'b1;
	 u.imm = v[15:0];
	 u.jmp_imm = v[31:16];
	 u.pc = pc;
	 trap_uop = u;
      end
   endfunction // trap_uop
   wire uop_t w_trap_uop1 = trap_uop(TRAP_L1, arch_widx(r_arch_cwp, 5'd17), r_trap_pc, r_trap_pc);
   wire uop_t w_trap_uop2 = trap_uop(TRAP_L2, arch_widx(r_arch_cwp, 5'd18), r_trap_npc, r_trap_pc);
   /* an NF skip's stand-in for the skipped instruction: a NOP at its pc, which
    * retires in its place (so the checker steps it) with no architectural effect */
   function automatic uop_t nf_uop(input logic [`M_WIDTH-1:0] pc);
      uop_t u;
      begin
	 u = '0;
	 u.op = NOP;
	 u.pc = pc;
	 nf_uop = u;
      end
   endfunction // nf_uop
   wire uop_t w_nf_uop = nf_uop(r_trap_pc);
   wire w_trap_push = r_trap_inj & (r_state == ACTIVE) & !t_clr_dq;
   /* decode waits out a serializing CWP/PSR/WIM writer at the ROB head */
   wire w_dec_hold = !t_rob_empty & retire_writes_cwp(t_rob_head.opcode);

   /* serializing ops whose retirement changes what decode reads (CWP, PSR.S/ET/EF,
    * WIM).  They restart the front end once COMPLETE but retire a cycle or more
    * later, so decode holds while one is at the ROB head (it is then alone in the
    * machine) and reloads its CWP when it retires. */
   function automatic logic retire_writes_cwp(input logic [8:0] op);
      begin
	 retire_writes_cwp = (op == S_WRPSR) | (op == S_RETT) | (op == S_WRWIM);
      end
   endfunction // retire_writes_cwp

   /* the CWP change of one retiring op */
   function automatic logic [`LG_NWINDOWS-1:0] retire_cwp(input logic [`LG_NWINDOWS-1:0] cwp,
							  input rob_entry_t e);
      begin
	 retire_cwp = (e.opcode == S_SAVE) ? (cwp - 'd1) :
		      ((e.opcode == S_RESTORE) || (e.opcode == S_RETT)) ? (cwp + 'd1) :
		      (e.opcode == S_WRPSR) ? e.data[`LG_NWINDOWS-1:0] :
		      cwp;
      end
   endfunction // retire_cwp

   always_comb
     begin
	n_psr_s = r_psr_s;
	n_psr_ps = r_psr_ps;
	n_psr_et = r_psr_et;
	n_psr_ef = r_psr_ef;
	n_psr_pil = r_psr_pil;
	n_wim = r_wim;
	n_tbr_tba = r_tbr_tba;
	n_tbr_tt = r_tbr_tt;
	n_arch_cwp = r_arch_cwp;
	if(t_retire)
	  begin
	     n_arch_cwp = retire_cwp(r_arch_cwp, t_rob_head);
	     if(t_retire_two)
	       begin
		  n_arch_cwp = retire_cwp(n_arch_cwp, t_rob_next_head);
	       end
	     /* the serializing writers (never in the second retire slot) */
	     if(t_rob_head.opcode == S_WRPSR)
	       begin
`ifdef NO_FPU
		  n_psr_ef = 1'b0;
`else
		  n_psr_ef = t_rob_head.data[12];
`endif
		  n_psr_pil = t_rob_head.data[11:8];
		  n_psr_s = t_rob_head.data[7];
		  n_psr_ps = t_rob_head.data[6];
		  n_psr_et = t_rob_head.data[5];
	       end
	     else if(t_rob_head.opcode == S_RETT)
	       begin
		  n_psr_s = r_psr_ps;
		  n_psr_et = 1'b1;
	       end
	     else if(t_rob_head.opcode == S_WRWIM)
	       begin
		  n_wim = t_rob_head.data[`NWINDOWS-1:0];
	       end
	     else if(t_rob_head.opcode == S_WRTBR)
	       begin
		  n_tbr_tba = t_rob_head.data[31:12];
	       end
	  end // if (t_retire)
	/* trap entry (ARCH_FAULT, ET=1) */
	n_trap_inj = r_trap_inj & !w_trap_push;
	n_nf_inj = r_nf_inj & !w_trap_push;
	if(w_nf_skip)
	  begin
	     n_trap_inj = 1'b1;
	     n_nf_inj = 1'b1;
	  end
	if((r_state == ARCH_FAULT) & t_rob_head.is_wmiss & t_rob_head.data[8])
	  begin
	     /* a missed TRAP_L1/L2: inject the pair again after the restart */
	     n_trap_inj = 1'b1;
	  end
	if(w_take_trap)
	  begin
	     n_psr_ps = r_psr_s;
	     n_psr_s = 1'b1;
	     n_psr_et = 1'b0;
	     n_arch_cwp = r_arch_cwp - 'd1;
	     n_tbr_tt = w_trap_tt;
	     n_trap_inj = 1'b1;
	  end

	n_dec_cwp = r_dec_cwp;
	if(t_clr_dq | t_clr_rob | (t_retire & retire_writes_cwp(t_rob_head.opcode)))
	  begin
	     n_dec_cwp = n_arch_cwp;
	  end
	else if(w_trap_push)
	  begin
	     /* the injected pair is not decoded: CWP stays */
	  end
	else if(t_push_dq_two)
	  begin
	     n_dec_cwp = w_dec1_next_cwp;
	  end
	else if(t_push_dq_one)
	  begin
	     n_dec_cwp = w_dec0_next_cwp;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     /* V8 reset: S=1, ET=0 (interpret.cc initState); EF=1 as the ISS has it */
	     r_psr_s <= 1'b1;
	     r_psr_ps <= 1'b0;
	     r_psr_et <= 1'b0;
`ifdef NO_FPU
	     r_psr_ef <= 1'b0;
`else
	     r_psr_ef <= 1'b1;
`endif
	     r_psr_pil <= 4'd0;
	     r_arch_cwp <= 'd0;
	     r_dec_cwp <= 'd0;
	     r_wim <= 'd0;
	     r_tbr_tba <= 'd0;
	     r_tbr_tt <= 'd0;
`ifdef VERILATOR
	     if(have_checkpoint() != 0)
	       begin
		  /* resume a checkpoint: PSR (S, PS, ET, EF, PIL, CWP), WIM, TBR */
		  r_psr_s <= 1'((ckpt_sreg(0) >> 7) & 1);
		  r_psr_ps <= 1'((ckpt_sreg(0) >> 6) & 1);
		  r_psr_et <= 1'((ckpt_sreg(0) >> 5) & 1);
`ifdef NO_FPU
		  r_psr_ef <= 1'b0;
`else
		  r_psr_ef <= 1'((ckpt_sreg(0) >> 12) & 1);
`endif
		  r_psr_pil <= 4'((ckpt_sreg(0) >> 8) & 15);
		  r_arch_cwp <= `LG_NWINDOWS'(ckpt_sreg(0) & 31);
		  r_dec_cwp <= `LG_NWINDOWS'(ckpt_sreg(0) & 31);
		  r_wim <= `NWINDOWS'(ckpt_sreg(1));
		  r_tbr_tba <= 20'(ckpt_sreg(2) >> 12);
		  r_tbr_tt <= 8'((ckpt_sreg(2) >> 4) & 255);
	       end
`endif
	  end
	else
	  begin
	     r_psr_s <= n_psr_s;
	     r_psr_ps <= n_psr_ps;
	     r_psr_et <= n_psr_et;
	     r_psr_ef <= n_psr_ef;
	     r_psr_pil <= n_psr_pil;
	     r_arch_cwp <= n_arch_cwp;
	     r_dec_cwp <= n_dec_cwp;
	     r_wim <= n_wim;
	     r_tbr_tba <= n_tbr_tba;
	     r_tbr_tt <= n_tbr_tt;
	  end
     end // always_ff@ (posedge clk)

   decode_sparc dec0 (
		      .s(r_psr_s),
		      .et(r_psr_et),
		      .ef(r_psr_ef),
		      .cwp(r_dec_cwp),
		      .wim(r_wim),
		      .irq(w_irq),
		      .irq_level(irl),
		      .xflush(r_xflush_pend & (t_dec0_in_delay_slot == 1'b0)),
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
		      .next_cwp(w_dec0_next_cwp));

   decode_sparc dec1 (
		      .s(r_psr_s),
		      .et(r_psr_et),
		      .ef(r_psr_ef),
		      .cwp(w_dec0_next_cwp),
		      .wim(r_wim),
		      .irq(w_irq),
		      .irq_level(irl),
		      .xflush(r_xflush_pend & (t_dec1_in_delay_slot == 1'b0)),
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
		      .next_cwp(w_dec1_next_cwp));


   
   logic t_push_1, t_push_2;
   
   always_comb
     begin
	t_any_complete = t_complete_valid_1 | t_complete_valid_2 | core_mem_rsp_valid;
	t_push_1 = t_alloc && !t_fold_uop;
	t_push_2 = t_alloc_two && !t_fold_uop2;
     end

   
   
   logic [319:0] w_dbg_exec_snap;
   wire w_ldd_lo_done;
   wire [`LG_ROB_ENTRIES-1:0] w_ldd_lo_rob;
   wire w_lsu_st_pending;
   /* the PMU's retired-instruction count (rd %asr18/19, exec.sv S_RDASR): the
    * architectural retirements the co-sim checker steps, retire_valid and
    * retire_two_valid */
   logic [63:0] r_pmu_retired;
   always_ff@(posedge clk)
     begin
	r_pmu_retired <= reset ? 64'd0 : (r_pmu_retired + {63'd0, retire_valid} + {63'd0, retire_two_valid});
     end // always_ff@ (posedge clk)

   exec e (
	   .win_spill_valid(t_wm_spill),
	   .win_fill_valid(t_wm_fill),
	   .win_preg(t_wm_preg),
	   .win_bidx({r_wm_grp, r_wm_idx[3:0]}),
	   .ldd_lo_done(w_ldd_lo_done),
	   .ldd_lo_rob(w_ldd_lo_rob),
	   .sparc_psr({8'h41, 4'd0, 6'd0, 1'b0, r_psr_ef, r_psr_pil, r_psr_s, r_psr_ps, r_psr_et, 5'd0}),
	   .sparc_wim(32'(r_wim)),
	   .sparc_tbr({r_tbr_tba, r_tbr_tt, 4'd0}),
	   .retired_insns(r_pmu_retired),
	   .dbg_exec_snap(w_dbg_exec_snap),
	   .clk(clk), 
	   .reset(reset),
	   .core_fcsr_we(core_fcsr_we),
	   .core_fcsr_cause6(core_fcsr_cause6),
	   .core_fcsr_flags5(core_fcsr_flags5),
	   .core_fsr_trap(w_fsr_trap),
	   .core_fsr_ftt(w_fsr_ftt),
	   .core_fsr_cexc5(r_fp_flags[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]][4:0]),

	   .divide_ready(t_divide_ready),
`ifdef VERILATOR
	   .clear_cnt(r_clear_cnt),
`endif
	   .ds_done(r_ds_done),
	   .restart_complete(t_restart_complete),
	   .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	   .head_of_rob_ptr(head_of_rob_ptr),
	   .next_head_of_rob_ptr(next_head_of_rob_ptr),
	   .head_of_rob_ds_committable(head_of_rob_ds_committable),
	   .mq_wait(mq_wait),
	   .uq_wait(uq_wait),
	   .fp_uq_wait(fp_uq_wait),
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
	   .complete_bundle_2(t_complete_bundle_2),
	   .complete_valid_2(t_complete_valid_2),

	   .mem_req(t_mem_req),
	   .mem_req_valid(t_mem_req_valid),
	   .mem_req_ack(core_mem_req_ack),
	   .core_store_data_ptr_valid(t_core_store_data_ptr_valid),
	   .core_store_data_ptr(t_core_store_data_ptr),
	   .mem_rsp_dst_ptr_in(core_mem_rsp.dst_ptr),
	   .mem_rsp_dst2_ptr(core_mem_rsp.dst2_ptr),
	   .mem_rsp_dst2_valid(core_mem_rsp.dst2_valid),
	   .mem_rsp_dst_valid_in(core_mem_rsp.dst_valid),
	   .mem_rsp_fp_dst_in(core_mem_rsp.fp_dst),
	   .mem_rsp_fp_merge(core_mem_rsp.fp_merge),
	   .mem_rsp_fp_hi(core_mem_rsp.fp_hi),
	   .mem_rsp_fp_pres(core_mem_rsp.fp_pres),
	   .mem_rsp_load_data(core_mem_rsp.data),
	   .mem_rsp_rob_ptr(core_mem_rsp.rob_ptr),
	   .mem_rsp_faulted(core_mem_rsp.bad_addr | core_mem_rsp.bus_err | core_mem_rsp.mmu.fault),
	   .mem_rsp_valid(core_mem_rsp_valid),
	   .mem_rsp_lsu_hold(core_mem_rsp.lsu_hold),
	   .mem_rsp_lsu_idx(core_mem_rsp.lsu_idx),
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
	  end
	else
	  begin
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
		
	t_uop = r_dq[r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]];
	t_uop2 = r_dq[r_dq_next_head_ptr[`LG_DQ_ENTRIES-1:0]];
	
	t_dq_push_uop = t_dec_uop;
	t_dq_push_uop2 = t_dec_uop2;
	if(t_clr_dq)
	  begin
	     n_dq_tail_ptr = 'd0;
	     n_dq_head_ptr = 'd0;
	     n_dq_next_head_ptr = 'd1;
	     n_dq_next_tail_ptr = 'd1;
	     n_dq_cnt = 'd0;
	  end
	else
	  begin
	     if(w_trap_push & r_nf_inj)
	       begin
		  /* the queue is empty right after the NF skip's restart */
		  t_push_dq_one = 1'b1;
		  t_dq_push_uop = w_nf_uop;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd1;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd1;
		  n_dq_cnt = n_dq_cnt + 'd1;
	       end
	     else if(w_trap_push)
	       begin
		  /* the queue is empty right after the trap's restart */
		  t_push_dq_one = 1'b1;
		  t_push_dq_two = 1'b1;
		  t_dq_push_uop = w_trap_uop1;
		  t_dq_push_uop2 = w_trap_uop2;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd2;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd2;
		  n_dq_cnt = n_dq_cnt + 'd2;
	       end
	     else if(insn_valid && !t_dq_full && !(!t_dq_next_full && insn_valid_two) && !r_oldest_first_pending && !w_dec_hold)
	       begin
		  //push one instruction
		  t_push_dq_one = 1'b1;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd1;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd1;
		  n_dq_cnt = n_dq_cnt + 'd1;
	       end
	     else if(insn_valid && !t_dq_full && !t_dq_next_full && insn_valid_two && !r_oldest_first_pending && !w_dec_hold)
	       begin
		  //push two instructions
		  t_push_dq_one = 1'b1;
		  t_push_dq_two = 1'b1;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd2;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd2;
		  n_dq_cnt = n_dq_cnt + 'd2;
	       end
	     
	     /* window residency: an instruction that names a register of an absent
	      * group is queued as a WMISS (the residency only changes in WMISS_SEQ,
	      * which empties the queue) */
	     t_dq_push_uop = wm_xform(t_dq_push_uop, r_grp_res);
	     t_dq_push_uop2 = wm_xform(t_dq_push_uop2, r_grp_res);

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
			!(t_enough_iprfs & t_enough_hlprfs & t_enough_fprfs & t_enough_fcrprfs) ? 3'd3 :
			r_oldest_first_pending ? 3'd4 :
			r_pending_fault ? 3'd5 : 3'd6;
	  end
	if((w_td_avail == 2'd2) & t_alloc & !t_alloc_two)
	  begin
	     t_td_be1 = t_rob_next_full ? 3'd1 :
			t_uq_next_full ? 3'd2 :
			!(t_enough_next_iprfs & t_enough_next_hlprfs & t_enough_next_fprfs & t_enough_next_fcrprfs) ? 3'd3 :
			((t_uop.is_br & t_uop2.is_br) | t_uop.oldest_first | t_uop2.oldest_first | t_uop2.serializing_op) ? 3'd7 : 3'd6;
	  end
     end // always_comb
`ifdef TOPDOWN
   /* TOP-DOWN accounting (Verilator-only; +define+TOPDOWN, top.cc --topdown).  The
    * allocation stage is the dispatch point: 2 slots per cycle.  Each cycle report
    * the state, how many uops the decode queue OFFERS (0/1/2), how many allocated
    * and retired, and WHY an offered slot did not allocate:
    *   1 ROB full  2 uop queue full  3 PRF/HILO/FP/FCR free list short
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

   /* Case 2: latch the resolved target of the most-recently-retired branch.
    * A serializing op restarts only once it is the ROB head (oldest), by which
    * point its delay-slot parent branch has retired -- so this holds that
    * branch's target, the correct restart_pc for a delay-slot serializing op. */
   always_ff@(posedge clk)
     begin
	if(reset)
	  r_last_branch_target <= 'd0;
	else if(t_retire_two && (t_rob_next_head.is_br || t_rob_next_head.is_call || t_rob_next_head.is_indirect))
	  r_last_branch_target <= t_rob_next_head.target_pc;
	else if(t_retire && (t_rob_head.is_br || t_rob_head.is_call || t_rob_head.is_indirect))
	  r_last_branch_target <= t_rob_head.target_pc;
     end






`ifdef FORMAL
   // P-rob-adjacency (PASSES @ -t20): dual-retire pair is program-order consecutive.
   wire w_fdbg_head_br = t_rob_head.is_br | t_rob_head.is_call | t_rob_head.is_indirect;
   wire w_fdbg_next_ds = t_rob_next_head.in_delay_slot;
   always_ff@(posedge clk)
     if(!reset && t_retire && t_retire_two)
       assert(w_fdbg_next_ds == w_fdbg_head_br);
   // P-restart-pc: deep trigger (WAIT state ~40+ cyc from reset). Needs a precise
   // cutpoint (not wildcard) or config-floor to exercise; see memory notes.
   wire w_frst_wait = (r_state == WAIT_FOR_SERIALIZE_AND_RESTART) && t_rob_head_complete && t_rob_head.in_delay_slot;
   always_ff@(posedge clk)
     if(!reset && w_frst_wait)
       assert(n_restart_pc == r_last_branch_target);
   // cover: can the BMC reach a committed Reserved Instruction (the P-mode-hazard gate)?
   always_ff@(posedge clk)
     if(!reset)
       cover((r_state == ARCH_FAULT) && t_rob_head.is_ii);
`endif


`ifdef FORMAL_RETIRE_MON
   /* ------------------------------------------------------------------------
    * Retire-count monitor for the mispredicted-branch + delay-slot protocol.
    * Property (dsheffie 2026-09-04): after a mispredicted branch with a delay
    * slot enters DRAIN, EXACTLY ONE instruction retires before the restart --
    * the delay slot itself (pc+4, in_delay_slot) -- except a not-taken
    * branch-likely, whose nullified slot must contribute EXACTLY ZERO; a
    * delay slot that arch-faults ends the window at ARCH_FAULT instead.
    * This is the guard against "bug #3" (wrong-path retires after the ds).
    * The monitor latches its OWN copies of the branch state at the arming
    * cycle so a bug in the DUT's r_has_delay_slot/r_take_br latches cannot
    * blind it.
    * ---------------------------------------------------------------------- */
`ifdef FORMAL_RETIRE_PORTS
   output logic fml_ret_bad;
   output logic fml_ret_act;
   output logic [3:0] fml_ret_badv;
`endif
   logic        r_mon_armed;
   logic [1:0]  r_mon_cnt;
   logic        r_mon_expect_zero;   /* not-taken likely: nullified slot */
   logic [`M_WIDTH-1:0] r_mon_ds_pc;
   logic 	r_mon_bad, r_mon_act;
   logic [3:0] r_mon_badv;   /* {cnt-at-restart, extra/zero-retire, wrong-ds, dual-retire} */
`ifdef VERILATOR
   logic [63:0] r_mon_arm_cnt = 'd0;
   logic [63:0] r_mon_nullify_cnt = 'd0;
`endif
`ifdef VERILATOR
   logic [63:0] r_mon_drain_cnt = 'd0;
   logic [63:0] r_mon_cfault_cnt = 'd0;
   logic [63:0] r_mon_fret_cnt = 'd0;
   always_ff@(posedge clk)
     begin
	r_mon_cfault_cnt <= r_mon_cfault_cnt
			    + ((t_complete_valid_1 && t_complete_bundle_1.faulted) ? 64'd1 : 64'd0)
			    + ((t_complete_valid_2 && t_complete_bundle_2.faulted) ? 64'd1 : 64'd0);
	if(t_retire && t_rob_head.faulted)
	  begin
	     r_mon_fret_cnt <= r_mon_fret_cnt + 64'd1;
	  end
	if((r_mon_cfault_cnt & 64'h3ff) == 64'd1023)
	  begin
	     $display("[RETMON-CNT] cyc=%0d cfaults=%0d fretire=%0d drains=%0d",
		      r_cycle, r_mon_cfault_cnt, r_mon_fret_cnt, r_mon_drain_cnt);
	  end
	if((r_state == ACTIVE) && (n_state != ACTIVE) && (r_mon_drain_cnt < 64'd12))
	  begin
	     $display("[RETMON-XSTATE] cyc=%0d n_state=%0d faulted=%b hds=%b", r_cycle, n_state,
		      t_rob_head.faulted, t_rob_head.has_delay_slot);
	  end
	if((r_state == ACTIVE) && (n_state == DRAIN))
	  begin
	     r_mon_drain_cnt <= r_mon_drain_cnt + 64'd1;
	     if(r_mon_drain_cnt < 64'd6)
	       begin
		  $display("[RETMON-DRAIN] cyc=%0d faulted=%b hds=%b nds=%b pc=%x",
			   r_cycle, t_rob_head.faulted, t_rob_head.has_delay_slot,
			   t_rob_head.has_nullifying_delay_slot, t_rob_head.pc);
	       end
	  end
     end
`endif
   wire w_mon_arm = (r_state == ACTIVE) && (n_state == DRAIN) &&
		    t_rob_head.faulted &&
		    (t_rob_head.has_delay_slot | t_rob_head.has_nullifying_delay_slot);
   wire w_mon_ret = t_retire | t_retire_two;
   wire w_mon_end_ok  = t_restart_complete;
   wire w_mon_end_af  = (n_state == ARCH_FAULT);
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mon_armed <= 1'b0;
	     r_mon_cnt <= 2'd0;
	     r_mon_expect_zero <= 1'b0;
	     r_mon_ds_pc <= 'd0;
	     r_mon_bad <= 1'b0;
	     r_mon_act <= 1'b0;
	     r_mon_badv <= 4'd0;
	  end
	else if(w_mon_arm)
	  begin
	     r_mon_armed <= 1'b1;
	     r_mon_cnt <= 2'd0;
	     r_mon_expect_zero <= t_rob_head.has_nullifying_delay_slot & ~t_rob_head.take_br;
	     r_mon_ds_pc <= t_rob_head.pc + 'd4;
	     r_mon_act <= 1'b1;
`ifdef VERILATOR
	     r_mon_arm_cnt <= r_mon_arm_cnt + 64'd1;
	     r_mon_nullify_cnt <= r_mon_nullify_cnt +
				  ((t_rob_head.has_nullifying_delay_slot & ~t_rob_head.take_br) ? 64'd1 : 64'd0);
	     if(r_mon_arm_cnt < 64'd4 || ((r_mon_arm_cnt & 64'hfffff) == 64'd0))
	       begin
		  $display("[RETMON-ARM] cyc=%0d arms=%0d nullified=%0d pc=%x nds=%b tb=%b",
			   r_cycle, r_mon_arm_cnt, r_mon_nullify_cnt, t_rob_head.pc,
			   t_rob_head.has_nullifying_delay_slot, t_rob_head.take_br);
	       end
`endif
	  end
	else if(r_mon_armed)
	  begin
	     if(w_mon_ret)
	       begin
		  r_mon_cnt <= r_mon_cnt + (t_retire ? 2'd1 : 2'd0) + (t_retire_two ? 2'd1 : 2'd0);
		  /* any retire in the window when zero are allowed, a second retire,
		   * a dual retire, or a retire that is not the delay slot = bad */
		  if(r_mon_expect_zero
		     | (r_mon_cnt != 2'd0)
		     | t_retire_two
		     | (t_rob_head.pc != r_mon_ds_pc)
		     | ~t_rob_head.in_delay_slot)
		    begin
		       r_mon_bad <= 1'b1;
		       r_mon_badv[0] <= r_mon_badv[0] | t_retire_two;
		       r_mon_badv[1] <= r_mon_badv[1] | (t_rob_head.pc != r_mon_ds_pc) | ~t_rob_head.in_delay_slot;
		       r_mon_badv[2] <= r_mon_badv[2] | r_mon_expect_zero | (r_mon_cnt != 2'd0);
`ifdef VERILATOR
		       $display("[RETMON-BAD] cyc=%0d cnt=%0d exp0=%b two=%b pc=%x want=%x ids=%b",
				r_cycle, r_mon_cnt, r_mon_expect_zero, t_retire_two,
				t_rob_head.pc, r_mon_ds_pc, t_rob_head.in_delay_slot);
`endif
		    end
	       end
	     if(w_mon_end_ok)
	       begin
		  r_mon_armed <= 1'b0;
		  /* at a clean restart the count must equal expectation */
		  if((r_mon_expect_zero ? (r_mon_cnt != 2'd0) : (r_mon_cnt != 2'd1)) & ~w_mon_ret)
		    begin
		       r_mon_bad <= 1'b1;
		       r_mon_badv[3] <= 1'b1;
`ifdef VERILATOR
		       $display("[RETMON-BADCNT] cyc=%0d cnt=%0d exp0=%b", r_cycle, r_mon_cnt, r_mon_expect_zero);
`endif
		    end
	       end
	     else if(w_mon_end_af)
	       begin
		  r_mon_armed <= 1'b0;   /* ds arch-faulted: window void */
	       end
	  end
     end // always_ff
`ifdef FORMAL_RETIRE_PORTS
   assign fml_ret_bad = r_mon_bad;
   assign fml_ret_act = r_mon_act;
   assign fml_ret_badv = r_mon_badv;
`endif
`endif //  FORMAL_RETIRE_MON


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
