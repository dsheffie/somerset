`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

module core_l1d_l1i(clk, 
		    reset,
		    sys_reset,
		    retire_allowed,
		    single_step,
		    pmu_sel,
		    pmu_value,
		    bp_enable,
		    fault_clear,
		    bp_pc,
		    bp_wp_addr,
		    bp_wp_val,
		    bp_fault_only,
		    rt_oneshot,
		    l2_nocache,
		    step,
		    in_flush_mode,
		    resume,
		    resume_pc,
		    halt_no_flush,
		    oea,
		    ext_irq,
		    ready_for_resume,
		    
		    mem_req_valid, 
		    mem_req_addr, 
		    mem_req_store_data,
		    mem_req_opcode,
		    mem_req_mask,
		    mem_req_uncached,
		    mem_rsp_valid,
		    mem_rsp_bad,
		    mem_rsp_retry,
		    mem_rsp_load_data,
		    
		    retire_fp_reg_ptr,
		    retire_fp_reg_data,
		    retire_fp_reg_valid,
		    retire_fp_reg_two_ptr,
		    retire_fp_reg_two_data,
		    retire_fp_reg_two_valid,
		    retire_load_addr,
		    retire_load_addr_two,
		    wf_epc,
		    wf_badv,
		    wf_stat,
		    retire_reg_ptr,
		    retire_reg_data,
		    retire_reg_valid,
		    retire_reg_two_ptr,
		    retire_reg_two_data,
		    retire_reg_two_valid,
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
		    branch_pc,
		    branch_pc_valid,		    
		    branch_fault,
		    l1i_cache_accesses,
		    l1i_cache_hits,
		    l1d_cache_accesses,
		    l1d_cache_hits,
		    l2_cache_accesses,
		    l2_cache_hits,
		    got_break,
		    got_ud,
		    got_bad_addr,
		    core_state,
		    l1i_state,
		    l1d_state,
		    l2_state,
		    l2_rsp_state,
		    inflight,
		    dbg_rob_inflight,
		    epc,
		    dbg_frozen,
		    dbg_wp_data,
		    l1i_flush_done,
		    l1d_flush_done,
		    l2_flush_done,
		    ext_flush_req,
		    ext_flush_done,
		    ext_flush_ppn,
		    ext_flush_whole,
		    ext_flush_drop,
		    ext_flush_dirty_cnt,
		    dbg_flush,
		    dma_inval_req,
		    dma_inval_addr,
		    dma_inval_ack,
		    snoop_req_valid,
		    snoop_req_addr,
		    snoop_req_ack,
		    snoop_req_wbinv,
		    snoop_done,
		    dma_win_valid,
		    dma_win_addr,
		    dbg_head_pc,
		    dbg_head_status,
		    dbg_head_fetch_cycle,
		    dbg_head_alloc_cycle,
		    dbg_serialize_cycle,
		    dbg_cycle,
		    dbg_oldest_first_pending,
		    dbg_trace_index,
		    dbg_trace_data,
		    dbg_trace_wptr
		    );

   localparam L1D_CL_LEN = 1 << `LG_L1D_CL_LEN;
   localparam L1D_CL_LEN_BITS = 1 << (`LG_L1D_CL_LEN + 3);
   
   input logic clk;
   input logic reset;
   /* a system reset (the SS-20 sysctrl): resets the core as reset does, except
    * the MMU keeps its context, table pointer and fault registers (mmu.sv) */
   input logic sys_reset;
   wire w_reset = reset | sys_reset;
   input logic retire_allowed;
   
   
   input logic single_step;
   /* HW_TOPDOWN counters: 0-15 the core's (core.sv), 16-21 the L1I/L1D/L2
    * access and hit counts, 22 the L2's D3 snoop absorbs; pmu_value follows
    * pmu_sel two cycles later */
   input logic [4:0] pmu_sel;
   output logic [47:0] pmu_value;
   input logic bp_enable;
   input logic fault_clear;
   input logic [31:0] bp_pc;
   input logic [31:0] bp_wp_addr;
   input logic [31:0] bp_wp_val;
   input logic bp_fault_only;
   input logic rt_oneshot;
   input logic l2_nocache;
   input logic step;
   input logic resume;
   input logic [(`M_WIDTH-1):0] resume_pc;
   /* an arch fault halts without a cache flush (top.cc --user, sim only) */
   input logic 			halt_no_flush;
   /* --system: the OEA (core.sv) */
   input logic 			oea;
   input logic 			ext_irq;   /* the external interrupt line (level; 0x500 under MSR[EE]) */
   output logic 		in_flush_mode;
   output logic 		ready_for_resume;
   

   logic [(`M_WIDTH-1):0] 	restart_pc;
   logic 			restart_valid;
   logic 			restart_ack;
   logic [`LG_BPU_TBL_SZ-1:0] 	branch_bpu_idx;
   logic 			took_branch;

   logic [(`M_WIDTH-1):0] 	t_branch_pc;
   logic [(`M_WIDTH-1):0] 	t_branch_target;
   logic 			t_branch_is_indirect;
   logic 			t_branch_pc_valid;
   logic 			t_branch_fault;

   output logic [(`M_WIDTH-1):0] branch_pc;
   output logic 		 branch_pc_valid;
   output logic 		 branch_fault;
   
   assign branch_pc = t_branch_pc;
   assign branch_pc_valid = t_branch_pc_valid;   
   assign branch_fault = t_branch_fault;

   output logic [63:0] 			l1i_cache_accesses;
   output logic [63:0] 			l1i_cache_hits;
   output logic [63:0] 			l1d_cache_accesses;
   output logic [63:0] 			l1d_cache_hits;
   output logic [63:0] 			l2_cache_accesses;
   output logic [63:0] 			l2_cache_hits;   

   
   /* mem port */
   output logic 		 mem_req_valid;
   output logic [`PA_WIDTH-1:0] 	 mem_req_addr;
   output logic [127:0] 	 mem_req_store_data;
   output logic [4:0] 		 mem_req_opcode;
   output logic [15:0]		 mem_req_mask;
   output logic 		 mem_req_uncached;
   
   
   input logic  			  mem_rsp_valid;
   input logic				  mem_rsp_bad;
   input logic				  mem_rsp_retry;   /* the uncached load was NACKed (l2.sv) */
   
   input logic [127:0] 			  mem_rsp_load_data;

   /* henry_soc taps.  DEAD STUBS:
    * henry_soc.sv reaches for FP retire taps, retiring-load VAs and the
    * wild-fault latch, but no r9999 core implements them (they were added on the
    * henry side and never plumbed through).  Nothing consumes them either -- the
    * on-board driver reads none of these, and the AXI wrapper touches only wf_*.
    * Tied to zero so the SoC elaborates; they READ ZERO, they are not measurements.
    * Implement them for real before trusting any register that shows them. */
   output logic [4:0] 			  retire_fp_reg_ptr;
   output logic [`FP_WIDTH-1:0]		  retire_fp_reg_data;
   output logic 			  retire_fp_reg_valid;
   output logic [4:0] 			  retire_fp_reg_two_ptr;
   output logic [`FP_WIDTH-1:0]		  retire_fp_reg_two_data;
   output logic 			  retire_fp_reg_two_valid;
   output logic [31:0] 			  retire_load_addr;
   output logic [31:0] 			  retire_load_addr_two;
   output logic [31:0] 			  wf_epc;
   output logic [31:0] 			  wf_badv;
   output logic [31:0] 			  wf_stat;

   assign retire_fp_reg_ptr        = 5'd0;
   assign retire_fp_reg_data       = 'd0;
   assign retire_fp_reg_valid      = 1'b0;
   assign retire_fp_reg_two_ptr    = 5'd0;
   assign retire_fp_reg_two_data   = 'd0;
   assign retire_fp_reg_two_valid  = 1'b0;
   assign retire_load_addr         = 32'd0;
   assign retire_load_addr_two     = 32'd0;
   assign wf_epc                   = 32'd0;
   assign wf_badv                  = 32'd0;
   assign wf_stat                  = 32'd0;

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_ptr;
   output logic [`M_WIDTH-1:0]		  retire_reg_data;
   output logic 			  retire_reg_valid;

   output logic [`LG_PRF_ENTRIES-1:0] 	  retire_reg_two_ptr;
   output logic [`M_WIDTH-1:0]		  retire_reg_two_data;
   output logic 			  retire_reg_two_valid;
   
   output logic 			  retire_valid;
   output logic 			  retire_two_valid;
   output logic [(`M_WIDTH-1):0] 	  retire_pc;
   output logic [(`M_WIDTH-1):0] 	  retire_two_pc;
`ifdef VERILATOR
   output logic [31:0] 			  retire_insn;
   output logic [31:0] 			  retire_two_insn;
`endif

   output logic [8:0]			  retire_op;
   output logic [8:0]			  retire_two_op;   
   
   logic 				  retired_call;
   logic 				  retired_ret;

   logic 				  retired_rob_ptr_valid;
   logic 				  retired_rob_ptr_two_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  retired_rob_ptr;
   logic [`LG_ROB_ENTRIES-1:0] 		  retired_rob_ptr_two;

   
   output logic 			  got_break;
   output logic 			  got_ud;
   output logic 			  got_bad_addr;
   
   output logic [`LG_ROB_ENTRIES:0] 	  inflight;
   output logic [31:0]                    dbg_rob_inflight;
   wire [(1<<`LG_ROB_ENTRIES)-1:0] w_core_dbg_rob, w_l1d_dbg_rob;
   /* 32b AXI debug reg = {l1d, core} x 16 ROB entries; a larger ROB shows only entries 15..0 */
   generate
      if(`LG_ROB_ENTRIES > 4)
	begin
	   assign dbg_rob_inflight = {w_l1d_dbg_rob[15:0], w_core_dbg_rob[15:0]};
	end
      else
	begin
	   assign dbg_rob_inflight = {{(16-(1<<`LG_ROB_ENTRIES)){1'b0}}, w_l1d_dbg_rob,
				      {(16-(1<<`LG_ROB_ENTRIES)){1'b0}}, w_core_dbg_rob};
	end
   endgenerate
   output logic [4:0]			  core_state; 
   output logic [3:0]			  l1i_state;
   output logic [3:0]			  l1d_state;
   output logic [3:0]			  l2_state;
   output logic [3:0]			  l2_rsp_state;
   
   output logic [`M_WIDTH-1:0]		  epc;
   output logic [2:0]			  dbg_frozen;
   output logic [31:0]			  dbg_wp_data;

   
      
   output logic			 l1d_flush_done;
   output logic			 l1i_flush_done;
   output logic			 l2_flush_done;
   /* DMA-completion invalidate (henry SoC -> L1D, which forwards MEM_INVL to L2).
    * Independent of the CPU CACHE-op handshake: the core never stalls on it, and
    * it must NOT pulse l1d flush_complete (that latches into the whole-cache flush
    * arbiter above and would falsely satisfy a pending CACHE_FLUSH). */
   /* Whole-cache flush request from the SoC (DMA completion).  Feeds the SAME
    * L1I->L1D->L2 sequencer the CPU's CACHE_FLUSH uses; the sticky req/done
    * latches below mean a concurrent CPU request cannot be dropped.  Over-
    * flushing is always safe, so a shared sequence satisfying both is fine.
    * Observe completion via in_flush_mode (r_flush) going 1 -> 0. */
   input logic 		 ext_flush_req;
   /* Explicit completion PULSE for the external requester.  Do NOT have the SoC
    * poll in_flush_mode instead: r_flush takes a couple of cycles to rise after
    * ext_flush_req, so a requester that samples it immediately sees 0, concludes
    * the flush already finished, and drops the ordering guarantee silently.
    * Request -> wait for this pulse has no such gap. */
   output logic 	 ext_flush_done;
   /* what the ARM-requested flush covers, sampled with ext_flush_req: the physical
    * page, or (ext_flush_whole) the whole cache.  ext_flush_drop picks the page op:
    * 1 = drop without write back (after a deposit), 0 = write back + invalidate. */
   input logic [`PA_WIDTH-1:`LG_PG_SZ] ext_flush_ppn;
   input logic 		 ext_flush_whole;
   /* page mode only: 0 = write back + invalidate (before a transfer), 1 = drop
    * (after a deposit) */
   input logic 		 ext_flush_drop;
   /* dirty lines an XPG_INV page drop found (L1D + L2, saturating): nonzero = a page
    * was not cleaned before its DMA deposit, i.e. a coherence bug */
   output logic [15:0] 	 ext_flush_dirty_cnt;
   /* On-silicon flush diagnostics, readable over AXI even when the CORE is wedged
    * (mips-axi reads registers on the ARM bus).  REQ != DONE counts => a flush is
    * outstanding, and [2:0] says which stage owns it.  Localising the L2 stall
    * cost three board deploys without this. */
   output logic [31:0]   dbg_flush;
   input logic 		 dma_inval_req;
   input logic [`PA_WIDTH-1:0] dma_inval_addr;
   output logic 	 dma_inval_ack;
   input logic 		 snoop_req_valid;
   input logic [`PA_WIDTH-1:0] snoop_req_addr;
   output logic		 snoop_req_ack;
   input logic 		 snoop_req_wbinv;   /* 1 = WBINV (probe + writeback + invalidate), 0 = discard */
   output logic		 snoop_done;        /* the snoop has fully completed */
   input logic 		 dma_win_valid;     /* a DMA write is between its two snoops (l2.sv): tie to 0 if unused */
   input logic [`PA_WIDTH-1:0] dma_win_addr;
   output logic [31:0]  dbg_head_pc;
   output logic [31:0]  dbg_head_status;
   output logic [31:0]  dbg_head_fetch_cycle;
   output logic [31:0]  dbg_head_alloc_cycle;
   output logic [31:0]  dbg_serialize_cycle;
   output logic [31:0]  dbg_cycle;
   output logic         dbg_oldest_first_pending;
   input  logic [19:0]  dbg_trace_index;
   output logic [31:0]  dbg_trace_data;
   output logic [15:0]  dbg_trace_wptr;
      


   logic 				  head_of_rob_ptr_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  head_of_rob_ptr;
   logic 				  nonspec_rob_ptr_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  nonspec_rob_ptr;
   

   wire 				  flush_req_l1i, flush_req_l1d;
   logic 				  flush_cl_req;
   logic [`M_WIDTH-1:0] 		  flush_cl_addr;
   logic 				  flush_cl_inval;
   logic 				  flush_pg_req;
   wire 				  l1d_flush_complete;
   wire 				  l1i_flush_complete;
   /* per-line L1I invalidate (I-side CACHE ops), core <-> l1i only */
   wire 				  w_flush_line_req_l1i, w_l1i_flush_line_complete;
   wire [`LG_L1I_NUM_SETS-1:0] 		  w_flush_line_idx_l1i;

   
   mem_req_t core_mem_req;
   mem_rsp_t core_mem_rsp;
   /* lwbrx/lhbrx (mem_rsp_t.brx): the load's result byte-reversed on its way
    * to the core (its register write and the ROB's copy); a fault's data (the
    * address) and a split load's first half pass as they are */
   mem_rsp_t w_core_mem_rsp;
   always_comb
     begin
	w_core_mem_rsp = core_mem_rsp;
	if(core_mem_rsp.dst_valid && !core_mem_rsp.partial && !core_mem_rsp.bad_addr &&
	   !core_mem_rsp.bus_err && !core_mem_rsp.mmu.fault)
	  begin
	     if(core_mem_rsp.brx == 2'd1)
	       begin
		  w_core_mem_rsp.data = `MEM_WIDTH'({core_mem_rsp.data[7:0], core_mem_rsp.data[15:8],
						      core_mem_rsp.data[23:16], core_mem_rsp.data[31:24]});
	       end
	     else if(core_mem_rsp.brx == 2'd2)
	       begin
		  w_core_mem_rsp.data = `MEM_WIDTH'({core_mem_rsp.data[7:0], core_mem_rsp.data[15:8]});
	       end
	  end
     end // always_comb
   
   logic 				  core_mem_req_valid;
   logic 				  core_mem_req_ack;
   logic 				  core_mem_rsp_valid;
   logic 				  core_mem_blk_valid, core_mem_wake_valid;
   logic 				  core_mem_st_done_valid;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] 	  core_mem_st_done_idx;
   lsu_sb_t lsu_sb;
   logic 				  restart_color;
   logic [1:0] 				  mem_color_busy;
   logic 				  mem_quiet;
   
   
   typedef enum logic [2:0] {
			     FLUSH_IDLE = 'd0,
			     WAIT_FOR_L1D_L1I = 'd1,
			     GOT_L1D = 'd2,
			     GOT_L1I = 'd3,
			     FLUSH_L2 = 'd4
   } flush_state_t;
   flush_state_t n_flush_state, r_flush_state;
   logic 	r_flush, n_flush;
   logic 	r_ext_pend, n_ext_pend;      /* an external flush is outstanding */
   logic 	r_ext_cov,  n_ext_cov;       /* the IN-FLIGHT sequence started while pending */
   logic 	r_ext_done, n_ext_done;
   /* the ARM's whole-cache flush now runs through the CORE, like an IRQ (decode
    * injects a serializing whole-L1D CACHE op; see core.sv ext_flush_req), so the
    * caches are never flushed under live core traffic.  The sequencer's own
    * ext path below is no longer driven (r_ext_pend stays 0). */
   wire 	w_core_ext_done;
   assign ext_flush_done = w_core_ext_done;

   logic [7:0] r_ext_req_cnt, r_ext_done_cnt;
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_ext_req_cnt <= 8'd0;
	     r_ext_done_cnt <= 8'd0;
	  end
	else
	  begin
	     if(ext_flush_req)
	       begin
		  r_ext_req_cnt <= r_ext_req_cnt + 8'd1;
	       end
	     if(w_core_ext_done)
	       begin
		  r_ext_done_cnt <= r_ext_done_cnt + 8'd1;
	       end
	  end
     end // always_ff

   assign dbg_flush = { r_ext_done_cnt,            /* [31:24] completed flushes */
			r_ext_req_cnt,             /* [23:16] requested flushes */
			5'd0,
			w_l2_flush_complete,       /* [10] */
			r_dn_l1d, r_dn_l1i,        /* [9:8] */
			r_req_l1d_l, r_req_l1i_l,  /* [7:6] */
			r_ext_done,                /* [5] */
			r_ext_cov,                 /* [4] */
			r_ext_pend,                /* [3] */
			r_flush_state[2:0] };      /* [2:0] 0=IDLE 4=FLUSH_L2 */

`ifdef VERILATOR
   /* Which stage stalls?  Print every flush-FSM transition plus the handshake
    * latches, and nag if a sequence sits in one state -- distinguishes "never
    * started" (stuck in FLUSH_IDLE waiting for mem_q_empty) from "started and
    * hung" (WAIT_FOR_L1D_L1I awaiting a cache that never completes) from
    * "L2 never finishes" (FLUSH_L2). */
   logic [63:0] r_dbg_cyc, r_dbg_stuck;
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_dbg_cyc <= 64'd0;
	     r_dbg_stuck <= 64'd0;
	  end
	else
	  begin
	     r_dbg_cyc <= r_dbg_cyc + 64'd1;
	     if(n_flush_state != r_flush_state)
	       begin
		  r_dbg_stuck <= 64'd0;
		  $display("[flushfsm] cyc=%0d st %0d->%0d req(i=%b d=%b) dn(i=%b d=%b) l2dn=%b pend=%b cov=%b",
			   r_dbg_cyc, r_flush_state, n_flush_state,
			   n_req_l1i_l, n_req_l1d_l, n_dn_l1i, n_dn_l1d,
			   w_l2_flush_complete, r_ext_pend, r_ext_cov);
	       end
	     else if(r_flush_state != FLUSH_IDLE)
	       begin
		  r_dbg_stuck <= r_dbg_stuck + 64'd1;
		  if(r_dbg_stuck == 64'd200000)
		    begin
		       $display("[flushfsm] STUCK cyc=%0d in st %0d for 200k cyc: req(i=%b d=%b) dn(i=%b d=%b) l2dn=%b pend=%b cov=%b",
				r_dbg_cyc, r_flush_state,
				n_req_l1i_l, n_req_l1d_l, n_dn_l1i, n_dn_l1d,
				w_l2_flush_complete, r_ext_pend, r_ext_cov);
		    end
	       end
	     else if(r_ext_pend && (r_dbg_stuck == 64'd200000))
	       begin
		  /* pending but FSM never left IDLE -> the cache never reached a
		   * quiescent point to begin the flush */
		  $display("[flushfsm] PEND-IN-IDLE cyc=%0d req(i=%b d=%b)", r_dbg_cyc, n_req_l1i_l, n_req_l1d_l);
	       end
	     else if(r_ext_pend)
	       begin
		  r_dbg_stuck <= r_dbg_stuck + 64'd1;
	       end
	  end
     end // always_ff
`endif
   logic 	r_flush_l2, n_flush_l2;
   /* sticky latches for the flush handshake: flush_req_l1i/l1d and
    * l1i/l1d_flush_complete arrive as SINGLE-CYCLE pulses.  The old arbiter checked
    * each pulse only in one specific state, so a pulse that arrived when the arbiter
    * was elsewhere (blast_icache32 fires CACHE ops back-to-back and timing drifts --
    * e.g. ROB-16 / skid-off) was LOST -> arbiter never chained the L2 flush -> the
    * core's CACHE_FLUSH waited forever on l2_flush_complete -> boot deadlock.  Latch
    * the pulses so none is dropped; cleared at sequence end (FLUSH_L2 done). */
   logic 	r_req_l1i_l, n_req_l1i_l;
   logic 	r_req_l1d_l, n_req_l1d_l;
   logic 	r_dn_l1i, n_dn_l1i;
   logic 	r_dn_l1d, n_dn_l1d;
   wire 	w_l2_flush_complete;
   wire 	w_l1_mem_rsp_valid;   
   wire 	w_l1_mem_rsp_bad;
   logic 	memq_empty;   
   assign in_flush_mode = r_flush;

 
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_flush_state <= FLUSH_IDLE;
	     r_flush <= 1'b0;
	     r_ext_pend <= 1'b0;
	     r_ext_cov <= 1'b0;
	     r_ext_done <= 1'b0;
	     r_flush_l2 <= 1'b0;
	     r_req_l1i_l <= 1'b0;
	     r_req_l1d_l <= 1'b0;
	     r_dn_l1i <= 1'b0;
	     r_dn_l1d <= 1'b0;
	  end
	else
	  begin
	     r_flush_state <= n_flush_state;
	     r_flush <= n_flush;
	     r_flush_l2 <= n_flush_l2;
	     r_ext_pend <= n_ext_pend;
	     r_ext_cov <= n_ext_cov;
	     r_ext_done <= n_ext_done;
	     r_req_l1i_l <= n_req_l1i_l;
	     r_req_l1d_l <= n_req_l1d_l;
	     r_dn_l1i <= n_dn_l1i;
	     r_dn_l1d <= n_dn_l1d;
	  end
     end // always_ff@ (posedge clk)

	      
   always_comb
     begin
	n_flush_state = r_flush_state;
	n_flush = r_flush;
	n_flush_l2 = 1'b0;
	/* accumulate the single-cycle req/complete pulses so no state can miss one */
	n_ext_pend  = r_ext_pend;
	n_ext_cov   = r_ext_cov;
	n_ext_done  = 1'b0;
	/* drive from the PENDING flag, not the request pulse: a request arriving
	 * mid-sequence would otherwise be stranded (pulse gone by the time the FSM
	 * returns to FLUSH_IDLE) and the SoC would wait for a done that never comes. */
	n_req_l1i_l = r_req_l1i_l | flush_req_l1i | n_ext_pend;
	n_req_l1d_l = r_req_l1d_l | flush_req_l1d | n_ext_pend;
	n_dn_l1i    = r_dn_l1i    | l1i_flush_complete;
	n_dn_l1d    = r_dn_l1d    | l1d_flush_complete;

	case(r_flush_state)
	  FLUSH_IDLE:
	    begin
	       /* between sequences the complete-latches must read clear so a stale
		* prior-sequence pulse can't pre-satisfy this one. */
	       n_dn_l1i = 1'b0;
	       n_dn_l1d = 1'b0;
	       /* a pending external request is only covered by a sequence that
		* STARTS now -- one already in flight may have walked past the
		* DMA'd lines before the transfer landed. */
	       if(n_req_l1i_l | n_req_l1d_l)
		 begin
		    n_ext_cov = n_ext_pend;
		 end
	       if(n_req_l1i_l && n_req_l1d_l)
		 begin
		    n_flush_state = WAIT_FOR_L1D_L1I;
		    n_flush = 1'b1;
		 end
	       else if(n_req_l1i_l && !n_req_l1d_l)
		 begin
		    n_flush_state = GOT_L1D;
		    n_flush = 1'b1;
		 end
	       else if(!n_req_l1i_l && n_req_l1d_l)
		 begin
		    n_flush_state = GOT_L1I;
		    n_flush = 1'b1;
		 end
	    end
	  WAIT_FOR_L1D_L1I:
	    begin
	       if(n_dn_l1d && !n_dn_l1i)
		 begin
		    n_flush_state = GOT_L1D;
		 end
	       else if(!n_dn_l1d && n_dn_l1i)
		 begin
		    n_flush_state = GOT_L1I;
		 end
	       else if(n_dn_l1d && n_dn_l1i)
		 begin
		    $display("flush l2");
		    n_flush_state = FLUSH_L2;
		    n_flush_l2 = 1'b1;
		 end
	    end
	  GOT_L1D:
	    begin
	       /* L1I-only flush (the I-side CACHE op): DONE once the L1I is
		* invalidated.  Do NOT chain an L2 flush -- the I-cache is read-only
		* and L2 is its refill source; flushing L2 here was wrong and the
		* deadlock/O(n^2) source.  Return to IDLE and clear the latches. */
	       if(n_dn_l1i)
		 begin
		    n_flush = 1'b0;
		    n_flush_state = FLUSH_IDLE;
		    n_req_l1i_l = 1'b0;
		    n_req_l1d_l = 1'b0;
		    n_dn_l1i = 1'b0;
		    n_dn_l1d = 1'b0;
		 end
	    end
	  GOT_L1I:
	    begin
	       if(n_dn_l1d)
		 begin
		    $display("flush l2");
		    n_flush_state = FLUSH_L2;
		    n_flush_l2 = 1'b1;
		 end
	    end
	  FLUSH_L2:
	    begin
	       if(w_l2_flush_complete)
		 begin
		    $display("L2 FLUSH COMPLETE");
		    n_flush = 1'b0;
		    n_flush_state = FLUSH_IDLE;
		    /* an externally-requested flush is satisfied by ANY completed
		     * sequence -- the caches are scrubbed either way. */
		    if(r_ext_cov)
		      begin
			 n_ext_done = 1'b1;
			 n_ext_pend = 1'b0;
			 n_ext_cov  = 1'b0;
		      end
		    /* sequence done: clear all handshake latches */
		    n_req_l1i_l = 1'b0;
		    n_req_l1d_l = 1'b0;
		    n_dn_l1i = 1'b0;
		    n_dn_l1d = 1'b0;
		 end
	    end
	  default:
	    begin
	    end
	endcase // case (r_flush_state)
     end // always_comb
   
   typedef enum logic [2:0] {
      IDLE = 'd0,
      GNT_L1D = 'd1,
      GNT_L1I = 'd2,
      GNT_MMU = 'd3,
      GNT_L1DP = 'd4   /* the L1D's second miss engine (L1D_MULTI_MISS) */
   } state_t;

   /* the SRMMU walker: a third requester on the L1 -> L2 port (cached line reads;
    * the L2 sets PTE R/M inside the read, see mmu.sv), ahead of both L1s */
   wire 				  w_mmu_mem_req_valid;
   wire [`PA_WIDTH-1:0] 		  w_mmu_mem_req_addr;
   wire [127:0] 			  w_mmu_mem_req_data;
   logic 				  t_mmu_mem_req_ack, t_mmu_mem_rsp_valid;
   
   logic 				  l1d_mem_req_ack;
   logic 				  l1d_mem_req_valid;
   logic [(`PA_WIDTH-1):0] 		  l1d_mem_req_addr;
   logic [`L1D_N_COLOUR-1:0] 		  l1d_mem_req_colour;
   logic [L1D_CL_LEN_BITS-1:0] 		  l1d_mem_req_store_data;
   logic [5:0] 				  l1d_mem_req_opcode;
   logic				  l1d_mem_req_cacheable;
   logic [15:0]				  l1d_mem_req_mask;
   
   logic 				  l1i_mem_req_ack;   
   logic 				  l1i_mem_req_valid;
   logic				  l1i_mem_req_cacheable;
   logic [(`PA_WIDTH-1):0]		  l1i_mem_req_addr;
   logic [15:0]				  l1i_mem_req_mask;
   
   logic [L1D_CL_LEN_BITS-1:0] 		  l1i_mem_req_store_data;
   logic [5:0] 				  l1i_mem_req_opcode;
   logic 				  l1d_mem_rsp_valid, l1i_mem_rsp_valid;
   
   state_t t_sel;
   logic 				  r_l1d_req, n_l1d_req;
   logic 				  r_l1i_req, n_l1i_req;
   logic 				  r_last_gnt, n_last_gnt;
   /* one L2 transaction per requester: a grant ends at the L2's ack, and the requester
    * stays outstanding until the response the L2 tags with its id (l1_mem_rsp_src) --
    * with L2_HIT_UNDER_MISS the L2 may answer another requester first */
   /* the L1D's second-miss engines (L1D_MULTI_MISS) are sources 3.. , one each */
   localparam NPF = `L1D_PF_ENGINES;
   localparam LG_NPF = (NPF > 1) ? $clog2(NPF) : 1;
   logic 				  r_out_d, r_out_i, r_out_m;
   logic 				  t_ack_d, t_ack_i, t_ack_m;
   logic [NPF-1:0] 			  r_out_p, t_ack_p;
   logic [NPF-1:0] 			  r_l1dp_req, n_l1dp_req;
   wire [NPF-1:0] 			  w_pf_req_valid;
   wire [NPF-1:0][`PA_WIDTH-1:0] 	  w_pf_req_addr;
   wire [NPF-1:0][`L1D_N_COLOUR-1:0] 	  w_pf_req_colour;
   logic [NPF-1:0] 			  t_pf_rsp_valid;
   logic [LG_NPF-1:0] 			  t_sel_p;   /* the engine offered, with GNT_L1DP */
   logic [2:0] 				  t_l2_req_src;
   wire [2:0] 				  w_l1_mem_rsp_src;

   logic 				  insn_valid,insn_valid2;
   logic 				  insn_ack, insn_ack2;
   insn_fetch_t insn, insn2;


   logic [`PA_WIDTH-1:0]			  t_l2_req_addr;
   logic [5:0] 				  t_l2_req_opcode;
   logic				  t_l2_req_cacheable;
   logic [15:0]				  t_l2_req_mask;
   logic [127:0]			  t_l2_req_store_data;


   
   wire w_l1_mem_req_ack;
   

   /* the request offered to the L2 this cycle: the MMU first, then the L1D and the
    * L1I (alternating when both wait), then the L1D's second miss engine, each with
    * at most one transaction outstanding.  The L2 acks in the cycle it takes the
    * request (l1_mem_req_ack is combinational), so another can follow the next
    * cycle; an L1's request is offered in the cycle it raises it. */
   wire w_d_pend = (r_l1d_req || l1d_mem_req_valid) && !r_out_d;
   wire w_i_pend = (r_l1i_req || l1i_mem_req_valid) && !r_out_i;
   wire [NPF-1:0] w_p_pend = (r_l1dp_req | w_pf_req_valid) & ~r_out_p;
   always_comb
     begin
	t_sel = IDLE;
	t_sel_p = 'd0;
	for(integer e = NPF-1; e >= 0; e = e - 1)
	  begin
	     if(w_p_pend[e])
	       begin
		  t_sel_p = LG_NPF'(e);
	       end
	  end
	if(w_mmu_mem_req_valid && !r_out_m)
	  begin
	     t_sel = GNT_MMU;
	  end
	else if(w_d_pend && w_i_pend)
	  begin
	     t_sel = r_last_gnt ? GNT_L1D : GNT_L1I;
	  end
	else if(w_d_pend)
	  begin
	     t_sel = GNT_L1D;
	  end
	else if(w_i_pend)
	  begin
	     t_sel = GNT_L1I;
	  end
	else if(|w_p_pend)
	  begin
	     t_sel = GNT_L1DP;
	  end
	t_l2_req_addr = (t_sel == GNT_MMU) ? w_mmu_mem_req_addr :
			(t_sel == GNT_L1I) ? l1i_mem_req_addr :
			(t_sel == GNT_L1DP) ? w_pf_req_addr[t_sel_p] : l1d_mem_req_addr;
	t_l2_req_opcode = (t_sel == GNT_MMU) ? MEM_LW :
			  (t_sel == GNT_L1I) ? l1i_mem_req_opcode :
			  (t_sel == GNT_L1DP) ? MEM_LW : l1d_mem_req_opcode;
	t_l2_req_cacheable = (t_sel == GNT_MMU) ? 1'b1 :
			     (t_sel == GNT_L1I) ? l1i_mem_req_cacheable :
			     (t_sel == GNT_L1DP) ? 1'b1 : l1d_mem_req_cacheable;
	t_l2_req_mask = (t_sel == GNT_MMU) ? 16'hffff :
			(t_sel == GNT_L1I) ? l1i_mem_req_mask :
			(t_sel == GNT_L1DP) ? 16'hffff : l1d_mem_req_mask;
	t_l2_req_store_data = (t_sel == GNT_MMU) ? w_mmu_mem_req_data : l1d_mem_req_store_data;
	t_l2_req_src = (t_sel == GNT_MMU) ? 3'd2 : ((t_sel == GNT_L1I) ? 3'd1 :
						    ((t_sel == GNT_L1DP) ? (3'd3 + 3'(t_sel_p)) : 3'd0));
     end // always_comb

   always_comb
     begin
	n_last_gnt = r_last_gnt;
	n_l1i_req = r_l1i_req || l1i_mem_req_valid;
	n_l1d_req = r_l1d_req || l1d_mem_req_valid;
	n_l1dp_req = r_l1dp_req | w_pf_req_valid;
	l1d_mem_rsp_valid = 1'b0;
	l1i_mem_rsp_valid = 1'b0;
	t_mmu_mem_req_ack = 1'b0;
	t_mmu_mem_rsp_valid = 1'b0;
	t_ack_d = 1'b0;
	t_ack_i = 1'b0;
	t_ack_m = 1'b0;
	t_ack_p = 'd0;
	t_pf_rsp_valid = 'd0;
	if(w_l1_mem_req_ack)
	  begin
	     case(t_sel)
	       GNT_L1D:
		 begin
		    n_l1d_req = 1'b0;
		    n_last_gnt = 1'b0;
		    t_ack_d = 1'b1;
		 end
	       GNT_L1I:
		 begin
		    n_l1i_req = 1'b0;
		    n_last_gnt = 1'b1;
		    t_ack_i = 1'b1;
		 end
	       GNT_MMU:
		 begin
		    t_ack_m = 1'b1;
		    t_mmu_mem_req_ack = 1'b1;
		 end
	       GNT_L1DP:
		 begin
		    n_l1dp_req[t_sel_p] = 1'b0;
		    t_ack_p[t_sel_p] = 1'b1;
		 end
	       default:
		 begin
		 end
	     endcase // case (t_sel)
	  end
	/* responses go to the requester the L2 names */
	if(w_l1_mem_rsp_valid)
	  begin
	     l1d_mem_rsp_valid = (w_l1_mem_rsp_src == 3'd0);
	     l1i_mem_rsp_valid = (w_l1_mem_rsp_src == 3'd1);
	     t_mmu_mem_rsp_valid = (w_l1_mem_rsp_src == 3'd2);
	     for(integer e = 0; e < NPF; e = e + 1)
	       begin
		  t_pf_rsp_valid[e] = (w_l1_mem_rsp_src == (3'd3 + 3'(e)));
	       end
	  end
     end // always_comb


   
   wire [127:0] w_l1_mem_load_data;

`ifdef PIPETRACE
   /* pipetrace: the L1D fill's trip through the arbiter and L2, stamped on the
    * load that owns it (dcache.r_req; stores/commits skipped) */
   import "DPI-C" function void pt_event(input int rob_ptr, input int letter, input longint cycle);
   logic [63:0] r_pt_cycle;
   state_t r_pt_sel;
   always_ff@(posedge clk)
     begin
	r_pt_cycle <= w_reset ? 64'd0 : r_pt_cycle + 64'd1;
	r_pt_sel <= w_reset ? IDLE : ((w_l1_mem_req_ack || (t_sel != GNT_L1D)) ? IDLE : t_sel);
     end
   always_ff@(negedge clk)
     begin
	if(!w_reset && !dcache.r_req.is_store)
	  begin
	     if((t_sel == GNT_L1D) && (r_pt_sel != GNT_L1D))
	       begin
		  pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, dcache.r_req.rob_ptr}, "G", r_pt_cycle);
	       end
	     if((t_sel == GNT_L1D) && w_l1_mem_req_ack)
	       begin
		  pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, dcache.r_req.rob_ptr}, "N", r_pt_cycle);
	       end
	     if(l1d_mem_rsp_valid)
	       begin
		  pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, dcache.r_req.rob_ptr}, "L", r_pt_cycle);
	       end
	  end
     end // always_ff@ (negedge clk)
`endif

   
   /* inclusive-l2-v2 stage B: L2 -> L1D back-invalidate probe */
   wire 		 w_probe_req;
   wire [`PA_WIDTH-1:0] w_probe_addr;
   wire [`L1D_N_COLOUR-1:0] w_probe_colour;
   wire 		 w_probe_ack;
   wire 		 w_probe_dirty;
   wire [127:0] 	 w_probe_data;
   wire [31:0] 		 w_l2_snp_absorbs;   /* D3 absorbs (l2.sv), HW_TOPDOWN select 22 */
   wire 		 w_probe_wbif;   /* D3: probe ack data came from the L1D's in-transit writeback */

   /* R10000 block op: the L2 has the L1I invalidate the block (l2.sv, l1i.sv) */
   wire w_l1i_blk_inv_req, w_l1i_blk_inv_done, w_l1i_blk_inv_line;
   wire [`PA_WIDTH-1:0] w_l1i_blk_inv_addr;
   l2 l2cache (
	       .clk(clk),
	       .reset(w_reset),
	       .state(l2_state),
	       .rsp_state(l2_rsp_state),
	       /* the L2 keys its own flush off these (n_need_l1i/l1d in l2.sv), so the
		* external request must be OR'd here TOO -- omitting it left the L2
		* never starting and w_l2_flush_complete never asserting, hanging the
		* sequence in FLUSH_L2 forever. */
	       .l1i_flush_req(flush_req_l1i ),
	       .l1d_flush_req(flush_req_l1d ),
	       .l1i_flush_complete(l1i_flush_complete),
	       .l1d_flush_complete(l1d_flush_complete),
	       
	       .flush_complete(w_l2_flush_complete),
	       
	       .l1_mem_req_valid(t_sel != IDLE),
	       .l1_mem_req_ack(w_l1_mem_req_ack),
	       .l1_mem_req_addr(t_l2_req_addr),
	       .l1_mem_req_cacheable(t_l2_req_cacheable),
	       .l1_mem_req_mask(t_l2_req_mask),
	       .l1_mem_req_store_data(t_l2_req_store_data),
	       .l1_mem_req_opcode(t_l2_req_opcode),
	       .l1_mem_req_from_d(t_sel != GNT_L1I),
	       .l1_mem_req_colour((t_sel == GNT_L1DP) ? w_pf_req_colour[t_sel_p] :
				  (((t_sel != GNT_L1I) && (t_sel != GNT_MMU)) ? l1d_mem_req_colour : '0)),
	       .l1_mem_req_src(t_l2_req_src),
		       .l2_nocache(l2_nocache),
	       
	       .l1_mem_rsp_valid(w_l1_mem_rsp_valid),
	       .l1_mem_rsp_bad(w_l1_mem_rsp_bad),
	       .l1_mem_rsp_src(w_l1_mem_rsp_src),
	       .l1_mem_load_data(w_l1_mem_load_data),
	       
	       .mem_req_ack(),
	       .mem_req_valid(mem_req_valid),
	       .mem_req_addr(mem_req_addr),
	       .mem_req_store_data(mem_req_store_data),
	       .mem_req_opcode(mem_req_opcode),
	       .mem_req_mask(mem_req_mask),
	       .mem_req_uncached(mem_req_uncached),
	       
	       .mem_rsp_valid(mem_rsp_valid),
	       .mem_rsp_bad(mem_rsp_bad),
	       .mem_rsp_retry(mem_rsp_retry),
	       .mem_rsp_load_data(mem_rsp_load_data),
	       .cache_accesses(l2_cache_accesses),
	       .cache_hits(l2_cache_hits),
	       .snp_absorbs(w_l2_snp_absorbs),
		       .snoop_req_valid(snoop_req_valid),
		       .snoop_req_wbinv(snoop_req_wbinv),
		       .snoop_done(snoop_done),
		       .dma_win_valid(dma_win_valid),
		       .dma_win_addr(dma_win_addr),
		       .snoop_req_addr(snoop_req_addr),
		       .snoop_req_ack(snoop_req_ack),
	       .probe_req(w_probe_req),
	       .probe_addr(w_probe_addr),
	       .probe_colour(w_probe_colour),
	       .probe_ack(w_probe_ack),
	       .probe_dirty(w_probe_dirty),
	       .probe_data(w_probe_data),
	       .probe_wbif(w_probe_wbif),
	       .l1i_blk_inv_req(w_l1i_blk_inv_req),
	       .l1i_blk_inv_addr(w_l1i_blk_inv_addr),
	       .l1i_blk_inv_line(w_l1i_blk_inv_line),
	       .l1i_blk_inv_done(w_l1i_blk_inv_done)
	       );
   
   
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_last_gnt <= 1'b0;
	     r_l1d_req <= 1'b0;
	     r_l1i_req <= 1'b0;
	     r_out_d <= 1'b0;
	     r_out_i <= 1'b0;
	     r_out_m <= 1'b0;
	     r_out_p <= 'd0;
	     r_l1dp_req <= 'd0;
	  end
	else
	  begin
	     r_last_gnt <= n_last_gnt;
	     r_l1d_req <= n_l1d_req;
	     r_l1i_req <= n_l1i_req;
	     r_out_d <= (r_out_d | t_ack_d) & !l1d_mem_rsp_valid;
	     r_out_i <= (r_out_i | t_ack_i) & !l1i_mem_rsp_valid;
	     r_out_m <= (r_out_m | t_ack_m) & !t_mmu_mem_rsp_valid;
	     r_out_p <= (r_out_p | t_ack_p) & ~t_pf_rsp_valid;
	     r_l1dp_req <= n_l1dp_req;
	  end
     end

   /* SRMMU walker + registers: walks for the dtlb, the core records faults at
    * the trap, and M-marks for the dtlb; walks for the itlb. */
   wire 			  w_dtlb_walk_req;
   wire [31:0] 			  w_dtlb_walk_va;
   wire 			  w_dtlb_walk_mark;
   wire 			  w_itlb_walk_req;
   wire [31:0] 			  w_itlb_walk_va;
   wire 			  w_psr_s;
   wire 			  w_tlb_busy;
   wire 			  w_mmu_fault_valid;
   mmu_fault_t 			  w_mmu_fault;
   wire [31:0] 			  w_mmu_fault_va;
   wire 			  w_mmu_ctrl_e;
   wire 			  w_mmu_ctrl_nf;
   /* the L1D's record of a data bus error (l1d.sv buserr_*) */
   wire 			  w_buserr_valid;
   wire [2:0] 			  w_buserr_at;
   wire 			  w_buserr_asi;
   wire [31:0] 			  w_buserr_pa;
   wire 			  w_mmu_ctrl_bm;
   wire [`SRMMU_CTX_BITS-1:0] 	  w_mmu_ctx;
   page_walk_rsp_t 		  w_page_walk_rsp;
   wire 			  w_dtlb_walk_probe;
   wire [31:0] 			  w_walk_pte;
   wire 			  w_mmu_l1i_rsp_valid, w_mmu_l1d_rsp_valid;
   wire w_mmureg_wr, w_mmureg_fsr_clr, w_tlb_flush, w_asi_tlb_flush;
   wire [2:0] w_mmureg_sel;
   wire [31:0] w_mmureg_wdata, w_mmureg_ctrl, w_mmureg_ctpr, w_mmureg_fsr, w_mmureg_far;
   /* somerset: the 604's translation (mmu_ppc.sv) in place of the SRMMU
    * walker; the SRMMU register file and its controls are gone: translation
    * follows MSR[IR]/[DR] (core.sv's committed OEA state), and the L1D's old
    * control-register inputs are tied to "data cache on, untranslated
    * accesses cacheable" */
   wire [31:0] 			  w_oea_msr;
   wire [15:0][31:0] 		  w_oea_sr;
   wire [15:0][31:0] 		  w_oea_bat;
   wire [31:0] 			  w_oea_sdr1;
   wire 			  w_oea_tlb_flush;
   assign w_tlb_flush = w_oea_tlb_flush;
   assign w_mmu_ctrl_e = 1'b0;   /* (unused: the L1s take MSR[IR]/[DR]) */
   assign w_mmu_ctrl_nf = 1'b0;
   assign w_mmu_ctrl_bm = 1'b0;
   assign w_mmu_ctx = 'd0;
   assign w_walk_pte = 32'd0;
   assign w_mmureg_ctrl = 32'h00008900;   /* DE (bit 8), AC (bit 15) */
   assign w_mmureg_ctpr = 32'd0;
   assign w_mmureg_fsr = 32'd0;
   assign w_mmureg_far = 32'd0;
   mmu_ppc mmu0(
		.clk(clk),
		.reset(reset | sys_reset),
		.sr(w_oea_sr),
		.bat(w_oea_bat),
		.sdr1(w_oea_sdr1),
		.tlb_flush(w_oea_tlb_flush),
		.l1i_req(w_itlb_walk_req),
		.l1i_va(w_itlb_walk_va),
		.l1i_super(!w_oea_msr[14]),
		.l1d_req(w_dtlb_walk_req),
		.l1d_va(w_dtlb_walk_va),
		.l1d_super(!w_oea_msr[14]),
		.l1d_mark(w_dtlb_walk_mark),
		.page_walk_rsp(w_page_walk_rsp),
		.l1i_rsp_valid(w_mmu_l1i_rsp_valid),
		.l1d_rsp_valid(w_mmu_l1d_rsp_valid),
		.mem_req_valid(w_mmu_mem_req_valid),
		.mem_req_addr(w_mmu_mem_req_addr),
		.mem_req_data(w_mmu_mem_req_data),
		.mem_req_ack(t_mmu_mem_req_ack),
		.mem_rsp_valid(t_mmu_mem_rsp_valid),
		.mem_rsp_data(w_l1_mem_load_data)
		);

   logic 			  drain_ds_complete;
   logic [(1<<`LG_ROB_ENTRIES)-1:0] dead_rob_mask;
   
   wire [255:0] w_dbg_l1d_snap;   /* STALL_SNAP: the l1d's debug words (below) */
   wire 	w_resv_held;          /* core -> l1d: the lwarx reservation */
   l1d dcache (
	       .clk(clk),
	       .resv_held(w_resv_held),
	       .reset(w_reset),
	       .state(l1d_state),
	       .nonspec_rob_ptr_valid(nonspec_rob_ptr_valid),
	       .nonspec_rob_ptr(nonspec_rob_ptr),
	       .retired_rob_ptr_valid(retired_rob_ptr_valid),
	       .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	       .retired_rob_ptr(retired_rob_ptr),
	       .retired_rob_ptr_two(retired_rob_ptr_two),
	       .restart_valid(restart_valid),
	       .memq_empty(memq_empty),
	       .dbg_rob_inflight(w_l1d_dbg_rob),
	       .drain_ds_complete(drain_ds_complete),
	       .dead_rob_mask(dead_rob_mask),
	       /* BUGFIX: the external (DMA-completion) request must reach the CACHE
		* itself, not just the FSM's bookkeeping latches.  Wiring only the
		* latches made the FSM wait forever in WAIT_FOR_L1D_L1I for a
		* completion from a cache that was never told to flush -> ext_flush_done
		* never fired -> the SCSI IRQ was held forever and the disk never
		* attached.  l1d/l1i latch flush_req stickily, so a pulse suffices. */
	       .flush_req(flush_req_l1d ),
	       .flush_cl_req(flush_cl_req),
	       .flush_cl_addr(flush_cl_addr),
	       .flush_cl_inval(flush_cl_inval),
	       .dma_inval_req(dma_inval_req),
	       .dma_inval_addr(dma_inval_addr),
	       .dma_inval_ack(dma_inval_ack),
	       .probe_req(w_probe_req),
	       .probe_addr(w_probe_addr),
	       .probe_colour(w_probe_colour),
	       .probe_ack(w_probe_ack),
	       .probe_dirty(w_probe_dirty),
	       .probe_data(w_probe_data),
	       .probe_wbif(w_probe_wbif),
	       .flush_pg_req(flush_pg_req),
	       .pg_drop_dirty_cnt(ext_flush_dirty_cnt),
	       .flush_complete(l1d_flush_complete),
	       .core_mem_req_valid(core_mem_req_valid),
	       .core_mem_req(core_mem_req),
	       .core_mem_req_ack(core_mem_req_ack),

	       
	       .core_mem_rsp_valid(core_mem_rsp_valid),
	       .core_mem_blk_valid(core_mem_blk_valid),
	       .core_mem_wake_valid(core_mem_wake_valid),
	       .core_mem_st_done_valid(core_mem_st_done_valid),
	       .core_mem_st_done_idx(core_mem_st_done_idx),
	       .lsu_sb(lsu_sb),
	       .restart_color(restart_color),
	       .mem_color_busy(mem_color_busy),
	     .mem_quiet(mem_quiet),
	       .core_mem_rsp(core_mem_rsp),

	       .mem_req_ack(l1d_mem_req_ack),
	       .mem_req_valid(l1d_mem_req_valid),
	       .mem_req_addr(l1d_mem_req_addr),
	       .mem_req_colour(l1d_mem_req_colour),
	       .mem_req_store_data(l1d_mem_req_store_data),
	       .mem_req_opcode(l1d_mem_req_opcode),
	       .mem_req_cacheable(l1d_mem_req_cacheable),
	       .mem_req_mask(l1d_mem_req_mask),

	       
	       .mem_rsp_valid(l1d_mem_rsp_valid),
	       .pf_req_valid(w_pf_req_valid),
	       .pf_req_addr(w_pf_req_addr),
	       .pf_req_colour(w_pf_req_colour),
	       .pf_rsp_valid(t_pf_rsp_valid),
	       .mem_rsp_bad(w_l1_mem_rsp_bad),
	       .mem_rsp_load_data(w_l1_mem_load_data),

	       .cache_accesses(l1d_cache_accesses),
	       .cache_hits(l1d_cache_hits),
	       .mmu_ctrl_e(w_oea_msr[4]),   /* MSR[DR] */
	       .mmu_ctrl_nf(w_mmu_ctrl_nf),
	       .mmu_ctrl_de(w_mmureg_ctrl[8]),
	       .mmu_ctrl_ac(w_mmureg_ctrl[15]),
	       .oea(oea),
	       .buserr_valid(w_buserr_valid),
	       .buserr_at(w_buserr_at),
	       .buserr_asi(w_buserr_asi),
	       .buserr_pa(w_buserr_pa),
	       .mmu_ctrl_bm(w_mmu_ctrl_bm),
	       .mmu_ctx(w_mmu_ctx),
	       .page_walk_req_valid(w_dtlb_walk_req),
	       .page_walk_req_va(w_dtlb_walk_va),
	       .page_walk_req_mark(w_dtlb_walk_mark),
	       .page_walk_req_probe(w_dtlb_walk_probe),
	       .page_walk_rsp_valid(w_mmu_l1d_rsp_valid),
	       .page_walk_rsp(w_page_walk_rsp),
	       .page_walk_pte(w_walk_pte),
	       .tlb_busy(w_tlb_busy),
	       .mmureg_wr(w_mmureg_wr),
	       .mmureg_fsr_clr(w_mmureg_fsr_clr),
	       .mmureg_sel(w_mmureg_sel),
	       .mmureg_wdata(w_mmureg_wdata),
	       .mmureg_ctrl(w_mmureg_ctrl),
	       .mmureg_ctpr(w_mmureg_ctpr),
	       .mmureg_fsr(w_mmureg_fsr),
	       .mmureg_far(w_mmureg_far),
	       .asi_tlb_flush(w_asi_tlb_flush),
	       .tlb_flush(w_tlb_flush),
	       .dbg_l1d_snap(w_dbg_l1d_snap)
	       );

   l1i icache(
	      .clk(clk),
	      .reset(w_reset),
	      .state(l1i_state),
	      .flush_req(flush_req_l1i ),
	      .flush_line_req(w_flush_line_req_l1i),
	      .flush_line_idx(w_flush_line_idx_l1i),
	      .flush_line_complete(w_l1i_flush_line_complete),
	      .blk_inv_req(w_l1i_blk_inv_req),
	      .blk_inv_addr(w_l1i_blk_inv_addr),
	      .blk_inv_line(w_l1i_blk_inv_line),
	      .blk_inv_done(w_l1i_blk_inv_done),
	      .flush_complete(l1i_flush_complete),
	      .restart_pc(restart_pc),
	      .dbg_arch_hist(w_dbg_arch_hist),
	      .dbg_spec_hist(w_dbg_spec_hist),
	      .restart_valid(restart_valid),
	      .restart_ack(restart_ack),
	      .retire_reg_ptr(retire_reg_ptr),
	      .retire_reg_data(retire_reg_data),
	      .retire_reg_valid(retire_reg_valid),	      
	      .retire_reg_two_ptr(retire_reg_two_ptr),
	      .retire_reg_two_data(retire_reg_two_data),
	      .retire_reg_two_valid(retire_reg_two_valid),
	      .retire_op(retire_op),
	      .retire_two_op(retire_two_op),
	      .branch_pc_valid(t_branch_pc_valid),
	      .branch_pc(t_branch_pc),
	      .branch_target(t_branch_target),
	      .branch_is_indirect(t_branch_is_indirect),
	      .took_branch(took_branch),
	      .branch_fault(t_branch_fault),
	      .branch_bpu_idx(branch_bpu_idx),
	      .retire_valid(retire_valid),
	      .retired_call(retired_call),
	      .retired_ret(retired_ret),
	      .insn(insn),
	      .insn_valid(insn_valid),
	      .insn_ack(insn_ack),
	      .insn_two(insn2),
	      .insn_valid_two(insn_valid2),
	      .insn_ack_two(insn_ack2),
	      .mem_req_ack(l1i_mem_req_ack),
	      .mem_req_valid(l1i_mem_req_valid),
	      .mem_req_cacheable(l1i_mem_req_cacheable),
	      .mem_req_mask(l1i_mem_req_mask),
	      .mem_req_addr(l1i_mem_req_addr),
	      .mem_req_opcode(l1i_mem_req_opcode),
	      .mem_rsp_valid(l1i_mem_rsp_valid),
	      .mem_rsp_load_data(w_l1_mem_load_data),
	      .cache_accesses(l1i_cache_accesses),
	      .cache_hits(l1i_cache_hits),
	      .mmu_ctrl_e(w_oea_msr[5]),   /* MSR[IR] */
	      .oea(oea),
	       .mmu_ctrl_bm(w_mmu_ctrl_bm),
	      .mmu_ctx(w_mmu_ctx),
	      .tlb_flush(w_tlb_flush),
	      .psr_s(!w_oea_msr[14]),   /* supervisor: !MSR[PR] */
	      .msr_le(oea & w_oea_msr[0]),
	      .page_walk_req_valid(w_itlb_walk_req),
	      .page_walk_req_va(w_itlb_walk_va),
	      .page_walk_rsp_valid(w_mmu_l1i_rsp_valid),
	      .page_walk_rsp(w_page_walk_rsp)
	      );

   /* two stages on both sides: the core registers its pick, this side registers
    * the cache counters' pick, then the final select (pmu_sel[4] a cycle late) */
   wire [47:0] w_core_pmu_value;
   logic [47:0] r_cache_pmu, r_pmu_value;
   logic 	r_pmu_sel4;
   assign pmu_value = r_pmu_value;
   always_ff@(posedge clk)
     begin
	r_pmu_sel4 <= pmu_sel[4];
	r_cache_pmu <= (pmu_sel[3:0] == 4'd0) ? l1i_cache_accesses[47:0] :
		       (pmu_sel[3:0] == 4'd1) ? l1i_cache_hits[47:0] :
		       (pmu_sel[3:0] == 4'd2) ? l1d_cache_accesses[47:0] :
		       (pmu_sel[3:0] == 4'd3) ? l1d_cache_hits[47:0] :
		       (pmu_sel[3:0] == 4'd4) ? l2_cache_accesses[47:0] :
		       (pmu_sel[3:0] == 4'd5) ? l2_cache_hits[47:0] :
		       (pmu_sel[3:0] == 4'd6) ? {16'd0, w_l2_snp_absorbs} : 48'd0;
	r_pmu_value <= r_pmu_sel4 ? r_cache_pmu : w_core_pmu_value;
     end // always_ff


   /* the DMA snoop's line bits inside the page, for the core's load replay
    * (core.sv r_snp_replay): taken while the request is up -- the next can come
    * only after this one's snoop_done -- so they hold to its done */
   logic [7:0] r_snp_line;
   always_ff@(posedge clk)
     begin
	if(snoop_req_valid)
	  begin
	     r_snp_line <= snoop_req_addr[11:4];
	  end
     end // always_ff

   core cpu (
	     .clk(clk),
	     .snp_done(snoop_done),
	     .snp_line(r_snp_line),
	     .resv_held(w_resv_held),
	     .reset(w_reset),
	     .single_step(single_step),
	     .pmu_sel(pmu_sel[3:0]),
	     .pmu_value(w_core_pmu_value),
	     .bp_enable(bp_enable),
	     .fault_clear(fault_clear),
	     .bp_pc(bp_pc),
	     .bp_wp_addr(bp_wp_addr),
	     .bp_wp_val(bp_wp_val),
	     .bp_fault_only(bp_fault_only),
	     .rt_oneshot(rt_oneshot),
	     .step(step),
	     .resume(resume),
	     .memq_empty(memq_empty),
	     .drain_ds_complete(drain_ds_complete),
	     .dead_rob_mask(dead_rob_mask),	     
	     .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	     .head_of_rob_ptr(head_of_rob_ptr),
	     .nonspec_rob_ptr_valid(nonspec_rob_ptr_valid),
	     .nonspec_rob_ptr(nonspec_rob_ptr),
	     .resume_pc(resume_pc),
	     .halt_no_flush(halt_no_flush),
	     .oea(oea),
	     .ext_irq(ext_irq),
	     .oea_msr(w_oea_msr),
	     .oea_sr(w_oea_sr),
	     .oea_bat(w_oea_bat),
	     .oea_sdr1(w_oea_sdr1),
	     .oea_tlb_flush(w_oea_tlb_flush),
	     .ready_for_resume(ready_for_resume),  
	     .flush_req_l1d(flush_req_l1d),
	     .flush_req_l1i(flush_req_l1i),
	     .flush_line_req_l1i(w_flush_line_req_l1i),
	     .flush_line_idx_l1i(w_flush_line_idx_l1i),
	     .l1i_flush_line_complete(w_l1i_flush_line_complete),	     
	     .flush_cl_req(flush_cl_req),
	     .flush_cl_addr(flush_cl_addr),
	     .flush_cl_inval(flush_cl_inval),
	     .flush_pg_req(flush_pg_req),
	     .l1d_flush_complete(l1d_flush_complete),
	     .l1i_flush_complete(l1i_flush_complete),
	     .l2_flush_complete(w_l2_flush_complete),
	     .ext_flush_req(ext_flush_req),
	     .ext_flush_ppn(ext_flush_ppn),
	     .ext_flush_whole(ext_flush_whole),
	     .ext_flush_drop(ext_flush_drop),
	     .ext_flush_done(w_core_ext_done),
	     .insn(insn),
	     .insn_valid(insn_valid),
	     .insn_ack(insn_ack),
	     .insn_two(insn2),
	     .insn_valid_two(insn_valid2),
	     .insn_ack_two(insn_ack2),
	     .branch_pc(t_branch_pc),
	     .branch_target(t_branch_target),
	     .branch_is_indirect(t_branch_is_indirect),
	     .branch_pc_valid(t_branch_pc_valid),
	     .branch_fault(t_branch_fault),
	     .took_branch(took_branch),
	     .branch_bpu_idx(branch_bpu_idx),
	     .restart_pc(restart_pc),
	     .restart_src_pc(),
	     .restart_src_is_indirect(),
	     .restart_valid(restart_valid),
	     .restart_ack(restart_ack),

	     .core_mem_req_ack(core_mem_req_ack),
	     .core_mem_req_valid(core_mem_req_valid),
	     .core_mem_req(core_mem_req),
	     
	     
	     .core_mem_rsp_valid_in(core_mem_rsp_valid),
	     .core_mem_blk_valid(core_mem_blk_valid),
	     .core_mem_wake_valid(core_mem_wake_valid),
	     .core_mem_st_done_valid(core_mem_st_done_valid),
	     .core_mem_st_done_idx(core_mem_st_done_idx),
	     .lsu_sb(lsu_sb),
	     .restart_color(restart_color),
	     .mem_color_busy(mem_color_busy),
	     .mem_quiet(mem_quiet),
	     .core_mem_rsp(w_core_mem_rsp),
	     
	     .retire_reg_ptr(retire_reg_ptr),
	     .retire_reg_data(retire_reg_data),
	     .retire_reg_valid(retire_reg_valid),
	     .retire_reg_two_ptr(retire_reg_two_ptr),
	     .retire_reg_two_data(retire_reg_two_data),
	     .retire_reg_two_valid(retire_reg_two_valid),
	     .retire_fp_reg_ptr(retire_fp_reg_ptr),
	     .retire_fp_reg_data(retire_fp_reg_data),
	     .retire_fp_reg_valid(retire_fp_reg_valid),
	     .retire_fp_reg_two_ptr(retire_fp_reg_two_ptr),
	     .retire_fp_reg_two_data(retire_fp_reg_two_data),
	     .retire_fp_reg_two_valid(retire_fp_reg_two_valid),
	     .retire_valid(retire_valid),
	     .retire_two_valid(retire_two_valid),
	     .retire_pc(retire_pc),
	     .retire_two_pc(retire_two_pc),
`ifdef VERILATOR
	     .retire_insn(retire_insn),
	     .retire_two_insn(retire_two_insn),
`endif
	     .retire_op(retire_op),
	     .retire_two_op(retire_two_op),
	     .retired_call(retired_call),
	     .retired_ret(retired_ret),
	     .retired_rob_ptr_valid(retired_rob_ptr_valid),
	     .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	     .retired_rob_ptr(retired_rob_ptr),
	     .retired_rob_ptr_two(retired_rob_ptr_two),
	     .got_break(got_break),
	     .got_ud(got_ud),
	     .got_bad_addr(got_bad_addr),
	     .core_state(core_state),
	     .inflight(inflight),
	     .dbg_rob_inflight(w_core_dbg_rob),
	     .epc(epc),
	     .dbg_frozen(dbg_frozen),
	     .dbg_wp_data(dbg_wp_data),
	     .l1i_flush_done(l1i_flush_done),
	     .l1d_flush_done(l1d_flush_done),
	     .l2_flush_done(l2_flush_done),
	     .dbg_head_pc(dbg_head_pc),
	     .dbg_head_status(dbg_head_status),
	     .dbg_head_fetch_cycle(dbg_head_fetch_cycle),
	     .dbg_head_alloc_cycle(dbg_head_alloc_cycle),
	     .dbg_serialize_cycle(dbg_serialize_cycle),
	     .dbg_cycle(dbg_cycle),
	     .dbg_oldest_first_pending(dbg_oldest_first_pending),
	     .dbg_trace_index(dbg_trace_index),
	     .dbg_trace_data(w_core_trace_data),
	     .dbg_trace_wptr(w_core_trace_wptr),
	     .mmu_fault_valid(w_mmu_fault_valid),
	     .mmu_fault(w_mmu_fault),
	     .mmu_fault_va(w_mmu_fault_va),
	     .tlb_busy(w_tlb_busy),
	     .psr_s(w_psr_s)
	     );

   /* ---- L2<->AXI event trace ring (debug the uncached-turnaround deadlock) ----
    * Logs the L2<->AXI boundary on each AXI req-issue (mem_req_valid rising) and
    * each response (mem_rsp_valid): {dbg_cycle, l2_state, req, rsp, opcode, addr}.
    * On a freeze the last entries show the exact req->rsp sequence + the L2 state
    * at each -- e.g. a req issued with no following rsp = stuck AXI turnaround.
    * Muxed into the existing dbg_trace readback on dbg_trace_index[11] (1=L2 ring,
    * 0=core retire ring), so it reuses the driver's trace readback path. */
   logic [63:0] w_dbg_arch_hist, w_dbg_spec_hist;
   /* Free word slots on the existing debug read port.  dbg_trace_index is
    * {row[7:0], word[3:0]}; bit 11 already selects the L2 trace, and the retire
    * ring uses words 0-3, so words 4-7 are free.  One register dumped once beats
    * replicating predictor state into all 256 ring entries. */
   wire [31:0] w_hist_word = (dbg_trace_index[16:15] == 2'd0) ? w_dbg_arch_hist[31:0]  :
			     (dbg_trace_index[16:15] == 2'd1) ? w_dbg_arch_hist[63:32] :
			     (dbg_trace_index[16:15] == 2'd2) ? w_dbg_spec_hist[31:0]  :
							      w_dbg_spec_hist[63:32];
   wire        w_hist_sel  = (dbg_trace_index[17:15] >= 3'd4);
   /* STALL_SNAP: the l1d's walker / store-buffer words (l1d.sv dbg_l1d_snap) on
    * index bit 18, word = index[2:0] */
   wire [31:0] w_l1d_word = (dbg_trace_index[2:0] == 3'd0) ? w_dbg_l1d_snap[31:0] :
			    (dbg_trace_index[2:0] == 3'd1) ? w_dbg_l1d_snap[63:32] :
			    (dbg_trace_index[2:0] == 3'd2) ? w_dbg_l1d_snap[95:64] :
			    (dbg_trace_index[2:0] == 3'd3) ? w_dbg_l1d_snap[127:96] :
			    (dbg_trace_index[2:0] == 3'd4) ? w_dbg_l1d_snap[159:128] :
			    (dbg_trace_index[2:0] == 3'd5) ? w_dbg_l1d_snap[191:160] :
			    (dbg_trace_index[2:0] == 3'd6) ? w_dbg_l1d_snap[223:192] :
			    w_dbg_l1d_snap[255:224];
   wire        w_l1d_sel = dbg_trace_index[18];

   logic [31:0] w_core_trace_data;
   logic [15:0] w_core_trace_wptr;
   /* Gated debug: define ENABLE_L2_EVENT_RING (e.g. sv2v -DENABLE_L2_EVENT_RING, or
    * a Verilator +define) to synthesize the ring; a bare per-file `ifdef strips
    * cleanly through sv2v (unlike the machine.vh-scoped ENABLE_TRACE_BUFFER). When
    * off, dbg_trace_data/wptr pass through the core retire ring unchanged. */
`ifdef ENABLE_L2_EVENT_RING
   (* ram_style = "block" *) logic [3:0][31:0] r_l2trace_ram [255:0];
   logic [7:0] 	     r_l2trace_wptr;
   logic [3:0][31:0] r_l2trace_row;
   logic 	     r_mem_req_valid_d;
   wire 	     w_l2_evt = (mem_req_valid & ~r_mem_req_valid_d) | mem_rsp_valid;
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_l2trace_wptr    <= 8'd0;
	     r_mem_req_valid_d <= 1'b0;
	  end
	else
	  begin
	     r_mem_req_valid_d <= mem_req_valid;
	     if(w_l2_evt)
	       begin
		  r_l2trace_ram[r_l2trace_wptr] <=
		    { {28'd0, mem_req_addr[`PA_WIDTH-1:32]},
		      mem_req_addr[31:0],
		      {l2_state, 21'd0, mem_req_valid, mem_rsp_valid, mem_req_opcode},
		      dbg_cycle };
		  r_l2trace_wptr <= r_l2trace_wptr + 8'd1;
	       end
	  end
	r_l2trace_row <= r_l2trace_ram[dbg_trace_index[9:2]];
     end // always_ff
   assign dbg_trace_data = dbg_trace_index[19] ? r_l2trace_row[dbg_trace_index[1:0]] :
			   w_l1d_sel                 ? w_l1d_word :
			   w_hist_sel                ? w_hist_word :
						       w_core_trace_data;
   assign dbg_trace_wptr = dbg_trace_index[19] ? {8'd0, r_l2trace_wptr}              : w_core_trace_wptr;
`else
   assign dbg_trace_data = w_l1d_sel ? w_l1d_word : w_hist_sel ? w_hist_word : w_core_trace_data;
   assign dbg_trace_wptr = w_core_trace_wptr;
`endif

   


`ifdef VERILATOR
   /* inclusive-l2-v2 stage A shadow check (sim only): every 16K cycles walk the L1D and,
    * for each valid line, look its PA up in the L2.  Two outcomes are counted separately:
    *   not in the L2 at all  -> an inclusion violation (expected until stage B adds the
    *                            back-invalidate probe: an L1I miss can evict an L1D line)
    *   in the L2 but pd clear or pidx != the line's colour -> a stage A tracking BUG */
   localparam CHK_L1D_SETS = 1 << `LG_L1D_NUM_SETS;
   localparam CHK_L1D_TAG_LSB = ((`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS) < `LG_PG_SZ) ?
				(`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS) : `LG_PG_SZ;
   localparam CHK_L2_IDX_STOP = `LG_L2_NUM_SETS + 4;
   localparam CHK_L1D_IDX_STOP = `LG_L1D_CL_LEN + `LG_L1D_NUM_SETS;
   logic [13:0] r_preschk_cnt;
   logic [63:0] r_preschk_bad, r_preschk_incl, r_preschk_lines, r_preschk_infl, r_preschk_dup;
   localparam CHK_IDX_IN_PG = CHK_L1D_TAG_LSB - `LG_L1D_CL_LEN;   /* set bits below the colour */
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     r_preschk_cnt <= 'd0;
	     r_preschk_bad <= 'd0;
	     r_preschk_incl <= 'd0;
	     r_preschk_lines <= 'd0;
	     r_preschk_infl <= 'd0;
	     r_preschk_dup <= 'd0;
	  end
	else
	  begin
	     r_preschk_cnt <= r_preschk_cnt + 'd1;
	     if(r_preschk_cnt == 'd0)
	       begin
		  logic [63:0] t_lines, t_bad, t_incl, t_infl, t_dup;
		  int seen[logic [63:0]];   /* stage C2: PA -> the set holding it (one copy only) */
		  t_lines = 'd0; t_bad = 'd0; t_incl = 'd0; t_infl = 'd0; t_dup = 'd0;
		  seen.delete();   /* static storage: clear it every scan */
		  for(integer i = 0; i < CHK_L1D_SETS; i = i + 1)
		    begin
		       if(dcache.dc_valid.b0.r_ram[i] != 'd0)
			 begin
			    logic [63:0] pa, l2i;
			    logic [63:0] l2t;
			    int l2w;   /* the L2 way holding pa, -1 if none (l2.sv's sim mirror) */
			    pa = ({{(64-$bits(dcache.dc_tag.b0.r_ram[i])){1'b0}}, dcache.dc_tag.b0.r_ram[i]} << CHK_L1D_TAG_LSB)
			       | ((64'(i) << `LG_L1D_CL_LEN) & ((64'd1 << CHK_L1D_TAG_LSB) - 64'd1));
			    l2i = (pa >> 4) & ((64'd1 << `LG_L2_NUM_SETS) - 64'd1);
			    l2t = pa >> CHK_L2_IDX_STOP;
			    t_lines = t_lines + 'd1;
			    if(seen.exists(pa) != 0)
			      begin
				 if((r_preschk_dup + t_dup) < 'd20)
				   begin
				      $display("[PRESCHK] DUPLICATE: pa %x in L1D sets %0d and %0d", pa, seen[pa], i);
				   end
				 t_dup = t_dup + 'd1;
			      end
			    seen[pa] = i;
			    l2w = -1;
			    for(integer k = 0; k < `L2_WAYS; k = k + 1)
			      begin
				 if(l2cache.dbg_valid[k][l2i[`LG_L2_NUM_SETS-1:0]] &&
				    (64'(l2cache.dbg_tag[k][l2i[`LG_L2_NUM_SETS-1:0]]) == l2t))
				   begin
				      l2w = k;
				   end
			      end
			    if(l2w < 0)
			      begin
				 /* benign transient: the L1D has a fill outstanding to this very
				  * index -- its old clean line stays valid until the fill lands,
				  * but the L2 already (correctly) evicted it on the L1D's behalf */
				 if((dcache.r_state != dcache.ACTIVE) &&
				    (dcache.r_mem_req_idx == i[`LG_L1D_NUM_SETS-1:0]))
				   begin
				      t_infl = t_infl + 'd1;
				   end
				 else
				   begin
				      if((r_preschk_incl + t_incl) < 'd20)
					begin
					   $display("[PRESCHK] NOT-IN-L2: L1D set %0d pa %x dirty %b | L2 idx %x valid %b tag %x pres %b | l1d state %0d mem_req_idx %0d | l2 state %0d",
						    i, pa, dcache.dc_dirty.b0.r_ram[i], l2i[`LG_L2_NUM_SETS-1:0],
						    l2cache.dbg_valid[0][l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_tag[0][l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_pres[0][l2i[`LG_L2_NUM_SETS-1:0]],
						    dcache.r_state, dcache.r_mem_req_idx, l2cache.r_state);
					   $display("[PRESCHK]   L1D set %0d history: last valid write cyc %0d state %0d val %0d | last fill cyc %0d pa %x state %0d",
						    i, dcache.dbg_v_cyc[i], dcache.dbg_v_state[i], dcache.dbg_v_val[i],
						    dcache.dbg_f_cyc[i], dcache.dbg_f_pa[i], dcache.dbg_f_state[i]);
					   $display("[PRESCHK]   L2 idx %x history: last valid/tag write cyc %0d state %0d op %0d uncache %0d valid %0d->%0d tag %x->%x pres %b probed %0d | last pres write cyc %0d op %0d val %b (now cyc %0d)",
						    l2i[`LG_L2_NUM_SETS-1:0],
						    l2cache.dbg_v_cyc[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_v_state[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_v_op[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_v_unc[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_v_oldval[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_v_newval[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_v_oldtag[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_v_newtag[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_v_pres[l2i[`LG_L2_NUM_SETS-1:0]][2:0], l2cache.dbg_v_probed[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_p_cyc[l2i[`LG_L2_NUM_SETS-1:0]], l2cache.dbg_p_op[l2i[`LG_L2_NUM_SETS-1:0]],
						    l2cache.dbg_p_val[l2i[`LG_L2_NUM_SETS-1:0]][2:0], dcache.r_cycle);
					end
				      t_incl = t_incl + 'd1;
				   end
			      end
			    else if(!l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]][l2cache.N_PIDX] ||
				    (64'(l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]][l2cache.N_PIDX-1:0]) !=
				     ((64'(i) >> CHK_IDX_IN_PG) & ((64'd1 << l2cache.N_PIDX) - 64'd1))))
			      begin
				 if((r_preschk_bad + t_bad) < 'd20)
				   begin
				      $display("[PRESCHK] L1D set %0d pa %x: L2 pres %b (want pd=1 pidx=%0d)",
					       i, pa, l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]],
					       (64'(i) >> CHK_IDX_IN_PG) & ((64'd1 << l2cache.N_PIDX) - 64'd1));
				   end
				 t_bad = t_bad + 'd1;
			      end
			 end
		    end
		  r_preschk_lines <= r_preschk_lines + t_lines;
		  r_preschk_bad <= r_preschk_bad + t_bad;
		  r_preschk_incl <= r_preschk_incl + t_incl;
		  r_preschk_infl <= r_preschk_infl + t_infl;
		  r_preschk_dup <= r_preschk_dup + t_dup;
	       end
	  end
     end
   /* back-invalidate (L2 -> L1D probe) statistics by reason, counted where the L1D
    * answers (PROBE_CHK: n_prb_ack).  Reasons are l2cache.r_probe_reason. */
   logic [63:0] r_bi_cnt[10][3];   /* [reason][0 probes, 1 L1D hit, 2 dirty] */
   always_ff@(posedge clk)
     begin
	if(w_reset)
	  begin
	     for(integer r = 0; r < 10; r = r + 1)
	       begin
		  r_bi_cnt[r][0] <= 'd0;
		  r_bi_cnt[r][1] <= 'd0;
		  r_bi_cnt[r][2] <= 'd0;
	       end
	  end
	else if(dcache.n_prb_ack)
	  begin
	     r_bi_cnt[l2cache.r_probe_reason][0] <= r_bi_cnt[l2cache.r_probe_reason][0] + 'd1;
	     r_bi_cnt[l2cache.r_probe_reason][1] <= r_bi_cnt[l2cache.r_probe_reason][1] + {63'd0, dcache.t_prb_hit};
	     r_bi_cnt[l2cache.r_probe_reason][2] <= r_bi_cnt[l2cache.r_probe_reason][2] + {63'd0, dcache.n_prb_dirty};
	  end
     end
   final
     begin
	$display("[PRESCHK] scans: L1D lines checked %0d, tracking mismatches %0d, not-in-L2 (inclusion) %0d, not-in-L2 behind an own in-flight fill %0d, duplicate copies %0d",
		 r_preschk_lines, r_preschk_bad, r_preschk_incl, r_preschk_infl, r_preschk_dup);
	$display("[BISTAT] reason            probes   l1d_hit     dirty");
	$display("[BISTAT] evict_l1i_miss  %8d  %8d  %8d", r_bi_cnt[0][0], r_bi_cnt[0][1], r_bi_cnt[0][2]);
	$display("[BISTAT] evict_l1d_miss  %8d  %8d  %8d", r_bi_cnt[1][0], r_bi_cnt[1][1], r_bi_cnt[1][2]);
	$display("[BISTAT] alias_fill      %8d  %8d  %8d", r_bi_cnt[2][0], r_bi_cnt[2][1], r_bi_cnt[2][2]);
	$display("[BISTAT] alias_invl      %8d  %8d  %8d", r_bi_cnt[3][0], r_bi_cnt[3][1], r_bi_cnt[3][2]);
	$display("[BISTAT] alias_pgdrop    %8d  %8d  %8d", r_bi_cnt[4][0], r_bi_cnt[4][1], r_bi_cnt[4][2]);
	$display("[BISTAT] snoop_wbinv     %8d  %8d  %8d", r_bi_cnt[5][0], r_bi_cnt[5][1], r_bi_cnt[5][2]);
	$display("[BISTAT] snoop_drop      %8d  %8d  %8d", r_bi_cnt[6][0], r_bi_cnt[6][1], r_bi_cnt[6][2]);
	$display("[BISTAT] block_op        %8d  %8d  %8d", r_bi_cnt[7][0], r_bi_cnt[7][1], r_bi_cnt[7][2]);
	$display("[BISTAT] uncached_hit    %8d  %8d  %8d", r_bi_cnt[8][0], r_bi_cnt[8][1], r_bi_cnt[8][2]);
	$display("[BISTAT] coherent_l1i    %8d  %8d  %8d", r_bi_cnt[9][0], r_bi_cnt[9][1], r_bi_cnt[9][2]);
     end
`endif

`ifdef VERILATOR
   /* address-translation stall accounting (sim only): cycles with a D-side walk
    * in flight (l1d tlb_busy) or the fetch waiting on an I-side one (l1i
    * WAIT_FOR_TLB), and the part of each in which nothing retired */
   longint unsigned c_cyc, c_dwalk, c_iwalk, c_anywalk, c_nr, c_nr_dwalk, c_nr_iwalk, c_nr_anywalk;
   wire w_iwalk = (l1i_state == 4'd8);
   wire w_noret = !(retire_valid | retire_two_valid);
   wire w_anywalk = w_tlb_busy | w_iwalk;
   wire w_nr_dwalk = w_noret & w_tlb_busy;
   wire w_nr_iwalk = w_noret & w_iwalk;
   wire w_nr_anywalk = w_noret & w_anywalk;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     c_cyc <= 0; c_dwalk <= 0; c_iwalk <= 0; c_anywalk <= 0;
	     c_nr <= 0; c_nr_dwalk <= 0; c_nr_iwalk <= 0; c_nr_anywalk <= 0;
	  end
	else
	  begin
	     c_cyc <= c_cyc + 1;
	     c_dwalk <= c_dwalk + 64'(w_tlb_busy);
	     c_iwalk <= c_iwalk + 64'(w_iwalk);
	     c_anywalk <= c_anywalk + 64'(w_anywalk);
	     c_nr <= c_nr + 64'(w_noret);
	     c_nr_dwalk <= c_nr_dwalk + 64'(w_nr_dwalk);
	     c_nr_iwalk <= c_nr_iwalk + 64'(w_nr_iwalk);
	     c_nr_anywalk <= c_nr_anywalk + 64'(w_nr_anywalk);
	  end
     end
   final
     begin
	$display("[XLAT] cycles %0d: walk in flight D %0d I %0d any %0d; no-retire %0d, of which walk in flight D %0d I %0d any %0d",
		 c_cyc, c_dwalk, c_iwalk, c_anywalk, c_nr, c_nr_dwalk, c_nr_iwalk, c_nr_anywalk);
     end
`endif
endmodule // core_l1d_l1i



