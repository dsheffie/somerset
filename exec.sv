`include "uop.vh"
`include "rob.vh"
`include "fp_ppc.vh"

`ifdef VERILATOR
import "DPI-C" function void report_exec(input int int_valid, 
					 input int int_blocked,
					 input int mem_valid, 
					 input int mem_blocked,
					 input int fp_valid, 
					 input int fp_blocked,
					 input int iq_full,
					 input int mq_full,
					 input int fq_full,
					 input int blocked_by_store,
					 input int int_ready
					 );
`endif

module exec(clk, 
	    reset,
	    core_fpf0_we,
	    core_fpf0,
	    core_fpf1_we,
	    core_fpf1,
`ifdef VERILATOR
	    clear_cnt,
`endif
	    divide_ready,
	    ds_done,
	    flag_rrat,
	    xso_rrat,
	    oea,
	    oea_rdata,
	    sr_file,
	    restart_complete,
	    head_of_rob_ptr_valid,
	    head_of_rob_ptr,
	    nonspec_rob_ptr_valid,
	    nonspec_rob_ptr,
	    dbg_exec_snap,
	    uq_wait,
	    mq_wait,
	    fp_uq_wait,
	    br_uq_wait,
	    dbg_memop_idx,
	    dbg_memop_pc,
	    uq_full,
	    uq_next_full,
	    uq_uop,
	    uq_uop_two,
	    uq_push,
	    uq_push_two,
	    complete_bundle_1,
	    complete_valid_1,
	    ea_complete_valid,
	    ea_complete_ptr,
	    complete_bundle_2,
	    complete_valid_2,
	    complete_bundle_3,
	    complete_valid_3,
	    mem_req,
	    mem_req_valid, 
	    mem_req_ack,
	    //tell rob store data has been read
	    core_store_data_ptr,
	    core_store_data_ptr_valid,
	    mem_rsp_dst_ptr_in,
	    mem_rsp_dst_valid_in,
	    mem_rsp_fp_dst_in,
	    mem_rsp_fp_sgl,
	    mem_rsp_fp_hi,
	    mem_rsp_fp_pres,
	    mem_rsp_rob_ptr,
	    mem_rsp_faulted,
	    mem_rsp_load_data,
	    mem_rsp_valid,
	    mem_rsp_lsu_hold,
	    mem_rsp_lsu_idx,
	    mem_rsp_partial,
	    mem_blk_valid,
	    mem_blk_code,
	    mem_blk_st,
	    mem_wake_valid,
	    mem_tlb_busy,
	    lsu_st_pending,
	    mem_st_done_valid,
	    mem_st_done_idx,
	    lsu_sb,
	    restart_color,
	    mem_color_pending,
	    retired_rob_ptr_valid,
	    retired_rob_ptr_two_valid,
	    retired_rob_ptr,
	    retired_rob_ptr_two
	    );
   input logic clk;
   input logic reset;
       
   /* FPSCR update from retire: the FPSCR effect (rob.vh FPF_*) of the FP ops
    * retiring this cycle, the head's [0] then the next's [1] */
   input logic		      core_fpf0_we;
   input logic [`FPF_W-1:0]   core_fpf0;
   input logic		      core_fpf1_we;
   input logic [`FPF_W-1:0]   core_fpf1;

   




   
   
`ifdef VERILATOR
   input logic [31:0] clear_cnt;
`endif
   output logic       divide_ready;
   input logic ds_done;
   /* somerset: the flag retire RAT (CR0..CR7, CA), for the serializing ops'
    * in-place reads and writes of the committed flag registers */
   input logic [8*`LG_ICC_PRF_ENTRIES-1:0] flag_rrat;
   /* the committed XER {SO, OV} entry (serializing mullwo/divwo/divwuo) */
   input logic [`LG_XER_PRF_ENTRIES-1:0] xso_rrat;
   /* P_MFOEA: the committed OEA register the serializing op names (core.sv),
    * and the segment registers for mfsrin */
   input logic [31:0] oea_rdata;
   /* --system: a misaligned lwarx/stwcx. takes the alignment exception */
   input logic oea;
   input logic [15:0][31:0] sr_file;
   input logic restart_complete;
   input logic head_of_rob_ptr_valid;
   input logic [`LG_ROB_ENTRIES-1:0] head_of_rob_ptr;
   /* core.sv's fault queue head: a memory op there is non-speculative (an
    * uncached load's BLK_UNCACHEABLE releases there, as the l1d admits it) */
   input logic nonspec_rob_ptr_valid;
   input logic [`LG_ROB_ENTRIES-1:0] nonspec_rob_ptr;
   output logic [319:0] dbg_exec_snap;   /* STALL_SNAP: head/scheduler/LSU/PRF state for the AXI debug port */
      
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);   
   output logic [N_ROB_ENTRIES-1:0]  uq_wait;
   output logic [N_ROB_ENTRIES-1:0]  mq_wait;
   output logic [N_ROB_ENTRIES-1:0]  fp_uq_wait;
   output logic [N_ROB_ENTRIES-1:0]  br_uq_wait;
   /* DEBUG: ROB-indexed PC of the last memory op scheduled into each ROB slot.
    * Written at the one-mem-op-per-cycle schedule point (t_pop_mem_uq); survives
    * squash (only overwritten when the slot is reused).  Snarfed by rob index to
    * identify a memory op that stranded its L1D r_rob_inflight bit but never
    * retired (the applu FP-wedge orphan). */
   input logic [`LG_ROB_ENTRIES-1:0] dbg_memop_idx;
   output logic [31:0] 		     dbg_memop_pc;
   
   output logic 			     uq_full;
   output logic 			     uq_next_full;
   
   input 				     uop_t uq_uop;
   input 				     uop_t uq_uop_two;
   
   input logic 				     uq_push;
   input logic 				     uq_push_two;
   
   output 	complete_t complete_bundle_1;
   output logic complete_valid_1;
   /* the int half of a store with update (uop.ea_upd) has written rA: the ROB
    * entry's second completion (core.sv r_rob_ea_complete); the store half
    * completes it through the l1d's ack */
   output logic ea_complete_valid;
   output logic [`LG_ROB_ENTRIES-1:0] ea_complete_ptr;
   output 	complete_t complete_bundle_2;
   output logic complete_valid_2;
   /* SECOND_EXEC_PORT cheap-ALU completions (constant 0 without the knob) */
   output 	complete_t complete_bundle_3;
   output logic complete_valid_3;


   output 	mem_req_t mem_req;
   output 	logic mem_req_valid;
   input logic 	      mem_req_ack;

   
   output logic [`LG_ROB_ENTRIES-1:0] core_store_data_ptr;
   output logic 		      core_store_data_ptr_valid;
   
   
   input logic [`LG_PRF_ENTRIES-1:0] mem_rsp_dst_ptr_in;
   input logic 			     mem_rsp_dst_valid_in;
   input logic 			     mem_rsp_fp_dst_in;
   input logic 			     mem_rsp_fp_sgl;   /* lfs: widen the single */
   input logic 			     mem_rsp_fp_hi;
   input logic [31:0]		     mem_rsp_fp_pres;
   input logic [`MEM_WIDTH-1:0]	     mem_rsp_load_data;
   input logic [`LG_ROB_ENTRIES-1:0] mem_rsp_rob_ptr;
   input logic 			     mem_rsp_faulted;   /* the access trapped (ldfsr writes nothing) */
   /* LSU: a completing simple load frees its entry (mem_rsp_valid & lsu_hold);
    * a block parks it with a code; a wakeup makes it issuable again */
   input logic 			     mem_rsp_valid;
   input logic 			     mem_rsp_lsu_hold;
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] mem_rsp_lsu_idx;
   /* somerset: the first half of a line-crossing load answered (mem_rsp_load_data) */
   input logic 			     mem_rsp_partial;
   input logic 			     mem_blk_valid;
   input 			     blk_code_t mem_blk_code;
   input logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] mem_blk_st;
   input logic 			     mem_wake_valid;
   input logic 			     mem_tlb_busy;   /* a dtlb walk is pending (BLK_TLB release) */
   /* the LSU holds a store (unretired, or retired and not yet written by the
    * l1d): a SPARC flush waits for none before it invalidates the L1I line */
   output logic 			     lsu_st_pending;
   input logic 			     mem_st_done_valid;
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] mem_st_done_idx;
   output 			     lsu_sb_t lsu_sb;
   /* restart color: flips at every restart; stamped into each memory request */
   output logic 		     restart_color;
   /* a request of color c is between issue and the l1d (AGU stage / request FIFO) */
   output logic [1:0] 		     mem_color_pending;
   /* retirement: a plain store in the LSU becomes committable */
   input logic 			     retired_rob_ptr_valid;
   input logic 			     retired_rob_ptr_two_valid;
   input logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr;
   input logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr_two;

   /* int-domain mem writeback: an FP mem result (mem_rsp_fp_dst) writes the FP
    * PRF, not the int PRF.  int/FP physical reg numbers OVERLAP, so int-domain
    * wakeup/bypass must gate on this -- else an FP load whose FP pdst happens to
    * equal an int op's source pdst would falsely forward FP data into the int op. */
   /* PRODUCER-SIDE $zero GUARD (mem).  rf4r2w refuses to WRITE physreg 0
    * (wrptr0 != 'd0, the r0/SSNOP fix) but nothing refused to BYPASS onto it: a
    * producer with dst==0 was blocked from the register file yet would still
    * forward its result to every consumer reading $zero.  That asymmetry is the
    * hazard; the decode-side work only removed some of the readers.  Qualifying
    * the single valid signal here covers every mem forward and wakeup compare at
    * once.  Per the decode audit this is currently redundant (all 13 integer
    * loads plus SC/SCD/MFC1/DMFC1 set dst_valid=(rt!='d0)), which is the point --
    * it makes the invariant STRUCTURAL instead of resting on ~68 per-arm guards,
    * two of which were already found missing this month. */
   /* the branch queue's CTR stage (bdnz ...: r_brc, below): it reads CTR on the
    * PRF's 6th read port (w_brc_rd) and writes the decremented CTR on the MEM
    * bank's write port in a cycle with no load response (t_brc_fire) */
   logic r_brc_valid;
   uop_t r_brc;
   logic t_brc_fire;
   logic [`M_WIDTH-1:0] w_brc_rd;
   wire [31:0] w_brc_ctr = w_brc_rd[31:0] - 32'd1;
   /* the load response, or the branch queue's CTR write */
   wire [`LG_PRF_ENTRIES-1:0] mem_rsp_dst_ptr = mem_rsp_dst_valid_in ? mem_rsp_dst_ptr_in : r_brc.dst;
   wire mem_rsp_dst_valid = mem_rsp_dst_valid_in | t_brc_fire;
   wire mem_rsp_fp_dst = mem_rsp_dst_valid_in & mem_rsp_fp_dst_in;
   wire w_mem_rsp_int_valid = mem_rsp_dst_valid & ~mem_rsp_fp_dst &
			      (mem_rsp_dst_ptr != 'd0);
   wire [`M_WIDTH-1:0] w_mem_rsp_int_data = mem_rsp_dst_valid_in ? mem_rsp_load_data[`M_WIDTH-1:0] :
					    `M_WIDTH'(w_brc_ctr);
   


   
   
   localparam N_INT_SCHED_ENTRIES = 1<<`LG_INT_SCHED_ENTRIES;
   localparam logic [N_INT_SCHED_ENTRIES-1:0] INT_SCHED_USABLE = {N_INT_SCHED_ENTRIES{1'b1}} >> (N_INT_SCHED_ENTRIES - `INT_SCHED_ENTRIES);
   
   localparam N_MQ_ENTRIES = (1<<`LG_MQ_ENTRIES);
   localparam N_INT_PRF_ENTRIES = (1<<`LG_PRF_ENTRIES);
   localparam N_FP_PRF_ENTRIES = (1<<`LG_FP_PRF_ENTRIES);
   
   localparam N_UQ_ENTRIES = (1<<`LG_UQ_ENTRIES);
   localparam N_MEM_UQ_ENTRIES = (1<<`LG_MEM_UQ_ENTRIES);
   localparam N_MEM_DQ_ENTRIES = (1<<`LG_MEM_DQ_ENTRIES);
   
      
   logic [N_INT_PRF_ENTRIES-1:0]  r_prf_inflight, n_prf_inflight;

   /* FP register file: clustered/banked rf4r2w-style (fp_regfile, instanced below).
    * All four read ports are SYNCHRONOUS (registered inside the module): rd0/rd1 =
    * fpu operand reads (consumed one cycle later in the FP read stage); rd2 = mfc1
    * source (srcB); rd3 = FP store data (dq).  No flat r_fp_prf flop array anymore. */
   logic [`FP_WIDTH-1:0] 	  w_fp_rawA, w_fp_rawB;     // fpu reads  (rd0/rd1): whole pairs
   logic [`FP_WIDTH-1:0] 	  w_fp_srcA, w_fp_srcB;     // the operands: a single's half, low-justified
   logic [`FP_WIDTH-1:0] 	  w_fp_srcC;                // the old pair of a single dst (rd4)
   logic [`FP_WIDTH-1:0] 	  r_fp_rd_srcB, r_fp_rd_dq; // mem reads (rd2/rd3)
   logic [N_FP_PRF_ENTRIES-1:0]   r_fp_prf_inflight, n_fp_prf_inflight;

   logic 			  t_wr_int_prf;
   /* the PowerPC FPSCR (not renamed: SOMERSET_PLAN.md FP plan), IBM bit n at
    * bit 31 - n (fp_ppc.vh).  Retiring FP ops apply their effect in order
    * (core_fpf*); the FPSCR ops and FP record forms serialize and write it in
    * place (t_fpscr_we).  FP ops read RN as a stable value: an RN write
    * serializes */
   logic [31:0]			  r_fcsr, n_fcsr;
   logic			  t_fpscr_we;
   logic [31:0]			  t_fpscr_new;
   wire [1:0] w_fsr_rd = r_fcsr[1:0];   /* RN: the units' rm encoding */
   /* never flush: denormals are IEEE (NI is ignored) */
   wire       w_fsr_ns = 1'b0;
   
   logic	t_overflow;
   logic	t_trap;
   
   logic 	t_take_br;
   logic 	t_mispred_br;
   logic 	t_alu_valid;
      
   
   mem_req_t r_mem_q[N_MQ_ENTRIES-1:0];
   logic [`LG_MQ_ENTRIES:0] r_mq_head_ptr, n_mq_head_ptr;
   logic [`LG_MQ_ENTRIES:0] r_mq_tail_ptr, n_mq_tail_ptr;
   logic [`LG_MQ_ENTRIES:0] r_mq_next_tail_ptr, n_mq_next_tail_ptr;
   mem_req_t t_mem_tail, t_mem_head;
   logic 		    mem_q_full,mem_q_next_full, mem_q_empty;


   
   

   
   

   logic 	t_pop_uq,t_pop_mem_uq;
   logic 	r_mem_ready;
   
   
   localparam E_BITS = `M_WIDTH-16;
   localparam HI_EBITS = `M_WIDTH-32;
   
   logic [`M_WIDTH-1:0] t_simm, t_mem_simm;
   logic [`M_WIDTH-1:0] t_result;

   
   
   logic [`M_WIDTH-1:0] t_pc;
   logic 	t_srcs_rdy;

   
   wire [`M_WIDTH-1:0] w_srcA, w_srcB;
   wire [`M_WIDTH-1:0] w_mem_srcA, w_mem_srcB;
   wire [`M_WIDTH-1:0] w_mem_srcC;   /* ENABLE_MIPS4: indexed FP load/store index (rf port 4) */
   
   logic 	r_fwd_int_srcA, r_fwd_int_srcB;
   logic 	r_fwd_mem_srcA, r_fwd_mem_srcB;

   logic t_fwd_int_mem_srcA,t_fwd_mem_mem_srcA;
   logic r_fwd_int_mem_srcA,r_fwd_mem_mem_srcA;
   logic t_fwd_int_mem_srcC,t_fwd_mem_mem_srcC;
   logic r_fwd_int_mem_srcC,r_fwd_mem_mem_srcC;
   
   /* Dedicated forward-DATA registers, one per forward flag, captured in the
    * SAME if() that sets the flag.  ROOT-CAUSE FIX for the 2026-09-02/03 stale
    * forward (4 silicon ring captures, fwd_sel field): the flags are one-shot
    * but the old free-running result registers (since removed) were overwritten EVERY
    * cycle, so any consumer that executes later than pick+1 forwards a LATER
    * producer's value.  Capture 20260903_120637 shows it exactly: two load
    * responses one cycle apart, the bnez forwarded from MEM and received the
    * SECOND load's data (the ra value, non-zero) while its own producer had
    * written 0 -- so the never-taken __free_hook branch was taken and jr t9
    * jumped to 0.  REG_L1D_RSP moved the timing and the fault survived, which
    * proves the defect is this flag/data lifetime mismatch and not the L1D
    * response path.  With the data captured beside its flag the pair cannot
    * desynchronise, whatever the pick-to-execute delay. */
   logic [`M_WIDTH-1:0]     r_fwd_srcA_data, r_fwd_srcB_data;
   logic [`M_WIDTH-1:0]     r_fwd_mem_srcA_data;
   logic [`M_WIDTH-1:0]     r_fwd_mem_srcC_data;
      
   logic [`M_WIDTH-1:0] t_srcA, t_srcB;
   logic [`M_WIDTH-1:0] t_mem_srcA;
   logic [`M_WIDTH-1:0] t_mem_srcC;
   
   
   logic [`M_WIDTH-1:0] t_cpr0_srcA;
   
   
   logic 	t_unimp_op;
   logic 	t_fault;
   

   logic 	t_start_mul;
   logic 	t_mul_complete;
   logic [`LG_PRF_ENTRIES-1:0] w_mul_dst;
   logic 	w_mul_dst_val, w_mul_cc;
   logic 	t_iwb, t_iwb_flags;
   logic [`LG_PRF_ENTRIES-1:0] t_iwb_dst;
   logic [`M_WIDTH-1:0] t_iwb_data;
   logic [3:0] 	t_iwb_icc;
   logic [`LG_ICC_PRF_ENTRIES-1:0] t_iwb_icc_dst;
   /* somerset fcmp: the FP side's CR field write (the single-cycle path's
    * completion), the second flag writeback beside the ALU's */
   logic 	r_cvt_fcmp;
   logic [3:0] 	r_cvt_cc;
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_cvt_icc_dst;
   logic 	w_fcc_wb;
   logic [31:0] w_s_op2;	/* SPARC operand 2 (the datapath below) */
   logic [127:0] w_div_y;	/* uni_divider: {remainder, quotient} */
   logic [(`M_WIDTH*2)-1:0] t_mul_result;
   
   logic [`LG_ROB_ENTRIES-1:0] t_rob_ptr_out;

   
   
   logic [`MAX_LAT:0] r_wb_bitvec, n_wb_bitvec;

   /* divider */
   logic 	t_div_ready, t_signed_div, t_start_div;
   /* w_div_ok = the divider's `ready`, flopped (uni_divider div_ok, r9999 8714dd3): the
    * ALU select reads it instead of t_div_ready, so start_div/fp_start leave the select
    * path.  t_div_start_next = an int divide enters the issue stage next cycle
    * (r_start_int's next state & the picked uop is a divide). */
   wire 	w_div_ok;
   logic 	t_div_start_next;
   logic [`LG_ROB_ENTRIES-1:0] t_div_rob_ptr_out;
   /* unified divider, FP side (uni_divider.sv).
    * t_fdiv_pop = an FP div/sqrt pops from fp_uq THIS cycle (it starts NEXT cycle) */
   logic 			    t_fdiv_pop, t_fdiv_start, t_fdiv_wb_used;
   logic 			    w_fdiv_ready, w_fdiv_complete, w_fdiv_denorm;
   logic [63:0] 		    w_fdiv_y;
   logic [4:0] 			    w_fdiv_fflags;
   logic 			    w_fdiv_fr;
   logic [`LG_ROB_ENTRIES-1:0] 	    w_fdiv_rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] 	    w_fdiv_dst_ptr;
   logic 			    t_div_complete;

   logic [N_ROB_ENTRIES-1:0] 	    r_uq_wait, r_mq_wait, r_fp_uq_wait;
   /* DEBUG mem-op PC shadow, ROB-indexed (see dbg_memop_pc port). */
   logic [31:0] 		    r_memop_pc [N_ROB_ENTRIES-1:0];
   /* non mem uop queue: banked by entry parity into LUTRAM (r9999 f939744).  The two
    * pushes go to tail/tail+1 and the two reads to head/head+1, which always differ in
    * parity, so each bank needs only one write and one read port (as r_rob_even/odd).
    * As flops the full-uop queue cost a 2-write-port data mux per bit plus an 8:1
    * read mux; as LUTRAM it is ~0.6 LUT per bit-column. */
   localparam N_UQ_BANK = N_UQ_ENTRIES/2;
   (* ram_style = "distributed" *) uop_t r_uq_even[N_UQ_BANK];
   (* ram_style = "distributed" *) uop_t r_uq_odd[N_UQ_BANK];
   logic [`LG_UQ_ENTRIES-2:0] r_uq_even_raddr, r_uq_odd_raddr;
   logic [`LG_UQ_ENTRIES-2:0] t_uq_even_waddr, t_uq_odd_waddr;
   logic t_uq_even_we, t_uq_odd_we;
   uop_t t_uq_even_wdata, t_uq_odd_wdata;
   uop_t t_uq_even_rdata, t_uq_odd_rdata;
   uop_t uq, int_uop;
   /* ENABLE_UQ_DUAL_POP: second uq entry written into a second free entry */
   uop_t uq2;
   logic t_pop_uq2;
   logic 			    r_start_int;
   /* uq -> scheduler allocations: s1 = the main ALU scheduler (first/second entry),
    * s2 = the SECOND_EXEC_PORT cheap ALU's.  Without the knob s1/s1_2 are the old
    * t_pop_uq&!bypass / t_pop_uq2 and s2 is 0. */
   logic 			    t_s1_alloc, t_s1_alloc2, t_s2_alloc;
   /* the uq head/next as stored; uq/uq2 are these, swapped (t_uq_swz) so that uq
    * always feeds s1 and uq2 feeds s2 when the cheap one is at the head */
   uop_t 			    t_uq_head, t_uq_next;
   logic 			    t_uq_swz;
   /* the cheap ALU's writeback as one valid/dst/data (and its CR field), so every
    * wakeup and forward site can name it unconditionally (constant 0 without
    * SECOND_EXEC_PORT) */
   logic 			    w_alu2_wb, w_alu2_flags;
   logic [`LG_PRF_ENTRIES-1:0] 	    w_alu2_dst;
   logic [`M_WIDTH-1:0] 	    w_alu2_result;
   logic [`LG_ICC_PRF_ENTRIES-1:0]  w_alu2_icc_dst;
   logic [3:0] 			    w_alu2_icc;
   logic 			    r_fwd_int2_srcA, r_fwd_int2_srcB;
   logic 			    t_fwd_int2_mem_srcA, r_fwd_int2_mem_srcA;
   logic 			    t_fwd_int2_mem_srcC, r_fwd_int2_mem_srcC;
`ifdef SECOND_EXEC_PORT
   logic 			    t_head_cheap, t_next_cheap, t_s1_ok, t_s2_ok;
   logic 			    t_sched_two, t_head_to_s2;
   logic 			    t_alu_sched2_full;
   uop_t 			    t_picked_uop2, int_uop2;
   logic 			    r_start_int2;
   logic 			    t_wr_int_prf2, t_alu_valid2;
   logic [`M_WIDTH-1:0] 	    t_result2;
   logic [`M_WIDTH-1:0] 	    w_srcA2, w_srcB2;
`endif
   
   
   
   logic 			    t_uq_read, t_uq_empty, t_uq_full, t_uq_next_full;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_head_ptr, n_uq_head_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_tail_ptr, n_uq_tail_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_next_head_ptr, n_uq_next_head_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_next_tail_ptr, n_uq_next_tail_ptr;

   /* mem uop queue */
   uop_t r_mem_uq[N_MEM_UQ_ENTRIES];
   uop_t t_mem_uq, mem_uq;
   logic 	      t_mem_uq_read, t_mem_uq_empty, t_mem_uq_full,
		      t_mem_uq_next_full;
   
   logic [`LG_MEM_UQ_ENTRIES:0]  r_mem_uq_head_ptr, n_mem_uq_head_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0]  r_mem_uq_tail_ptr, n_mem_uq_tail_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0] r_mem_uq_next_head_ptr, n_mem_uq_next_head_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0] r_mem_uq_next_tail_ptr, n_mem_uq_next_tail_ptr;

   /* LSU: the memory scheduler (rv64core's age-matrix scheduler, extended to
    * hold loads until answered and stores until written -- see the LSU block) */
   localparam N_MEM_SCHED_ENTRIES = 1<<`LG_MEM_SCHED_ENTRIES;
   localparam logic [N_MEM_SCHED_ENTRIES-1:0] MEM_SCHED_USABLE = {N_MEM_SCHED_ENTRIES{1'b1}} >> (N_MEM_SCHED_ENTRIES - `MEM_SCHED_ENTRIES);
   uop_t r_mem_sched_uops[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_valid, n_mem_sched_valid;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ld, n_mem_sched_ld;          /* simple load */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_st, n_mem_sched_st;          /* plain store */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ser, n_mem_sched_ser;        /* CACHE hit op: serializing */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_old1, n_mem_sched_old1;      /* ldstub/swap: a held op that issues only when oldest */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_mg, n_mem_sched_mg;          /* LWL/LWR/LDL/LDR: needs the old rt (captured) before issue */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_issued, n_mem_sched_issued;  /* address pass issued */
   /* somerset split loads: the entry replays as its second half (MEM_LWR) once
    * the first (MEM_LWL) answers; its bytes so far are kept here */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ph, n_mem_sched_ph;
   /* a plain store that crosses the 16-byte line (seen at its address pass):
    * it commits twice, the second half (ph) after the first drains */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_sp, n_mem_sched_sp;
   /* ... and its address passes: the first (at EA) answers partial, then the
    * entry replays as the second (xa: at the next line, split_hi), which
    * translates the second line on its own -- it may be on another page */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_xa, n_mem_sched_xa;
   logic [31:0] 		   r_mem_sched_part[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_sd_sel, n_mem_sched_sd_sel;  /* store data read issued */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_sd_ok, n_mem_sched_sd_ok;    /* store data in the l1d */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ret, n_mem_sched_ret;        /* store retired */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_cmt, n_mem_sched_cmt;        /* store commit issued */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ep, n_mem_sched_ep;          /* slot epoch (per alloc) */
`ifdef VERILATOR
   /* debug: a unique id per slot allocation, carried in each request's
    * uuid[63:32] (the l1d checks slot ownership against lsu_sb.owner) */
   logic [31:0] r_mem_sched_aid[N_MEM_SCHED_ENTRIES-1:0];
   logic [31:0] r_mem_aid_next, r_mem_uq_aid;
`endif
   blk_code_t r_mem_sched_blk[N_MEM_SCHED_ENTRIES-1:0];
   blk_code_t n_mem_sched_blk[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_blk_st[N_MEM_SCHED_ENTRIES-1:0];   /* LSU-owned block: stores waited on */
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_blk_st[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ep_snap[N_MEM_SCHED_ENTRIES-1:0];  /* epochs at issue */
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_ep_snap[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_matrix[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_matrix[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_entry_rdy, t_mem_elig, t_mem_strict, t_mem_pending, t_mem_st_live;
   /* every commit sent (a crossing store's second too): younger stores may commit */
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_cmt_all;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_alloc_entry, t_mem_select_entry, t_mem_free_entry;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_sched_mask_valid, t_mem_survive;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_cmt_rdy, t_mem_sd_rdy, t_mem_st_retire, t_blk_release;
   wire [N_MEM_SCHED_ENTRIES-1:0]  w_mem_sched_oldest_ready;
   logic [`LG_MEM_SCHED_ENTRIES:0] t_mem_sched_alloc_ptr, t_mem_sched_select_ptr, t_mem_sched_pick_ptr;
   logic [`LG_MEM_SCHED_ENTRIES:0] t_mem_cmt_ptr, t_mem_sd_ptr;
   uop_t t_picked_mem_uop;
   logic 	t_mem_issue, t_mem_issue_addr, t_mem_issue_cmt;
   logic 	t_mem_uq_generic_load, t_mem_uq_plain_store, t_mem_uq_serial, t_mem_uq_old1, t_mem_uq_merge, t_mem_uq_mmureg, t_mem_uq_stcx;
   /* the issued op, one stage on (AGU) */
   logic [`LG_MEM_SCHED_ENTRIES-1:0] r_mem_uq_lsu_idx;
   logic 	r_mem_uq_lsu_hold, r_mem_uq_commit, r_mem_uq_color;
   logic 	r_restart_color;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_uq_older_st, r_mem_uq_older_ep;
   /* store data capture */
   logic 	t_sd_go, r_sd_go, r_sd_fp, r_sd_fp_cvt, r_sd_zero;
   logic [1:0] 	r_sd_brx;   /* stwbrx/sthbrx: 1 word, 2 halfword */
   logic [`LG_PRF_ENTRIES-1:0] t_sd_src;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] r_sd_idx;
   logic [`LG_ROB_ENTRIES-1:0] r_sd_rob;

   
   logic             t_push_two_mem,  t_push_two_int;
   logic             t_push_one_mem,  t_push_one_int;
   
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   logic t_fp_uq_empty, t_fp_uq_full, t_fp_uq_next_full;
   logic t_push_one_fp, t_push_two_fp, t_pop_fp_uq;
   wire [`LG_ICC_PRF_ENTRIES-1:0] w_mul_icc_dst;
   wire 		       w_mul_hi;
   logic [N_ROB_ENTRIES-1:0] r_br_uq_wait;
   wire        w_fpu_result_valid, w_fpu_cmp_valid;   /* an arithmetic result / a compare */
   wire [`LG_PRF_ENTRIES-1:0]     w_fpu_dst_ptr;
   logic        r_cvt_valid;
   logic        r_cvt_fpd;      /* it writes an FPR (not mtfsf / mtfsfi / mtfsb / mcrfs) */
   logic [`LG_PRF_ENTRIES-1:0] r_cvt_dst;
   wire w_skid_bypass;
   wire [63:0] w_fp_wb0_data;
   wire [`FPF_W+3:0] w_fcmp;
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   logic t_br_uq_empty, t_br_uq_full, t_push_br, t_pop_br_uq;
   logic 			t_flash_clear;
   always_comb
     begin
	t_flash_clear = ds_done;
     end

   always_comb
     begin
	/* the branch queue takes at most one branch a cycle (core.sv), so its full
	 * flag covers a two-uop push too */
	uq_full = t_uq_full || t_mem_uq_full || t_fp_uq_full || t_br_uq_full;
	uq_next_full = t_uq_next_full || t_mem_uq_next_full || t_fp_uq_next_full || t_br_uq_full;
     end
   
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_uq_head_ptr <= 'd0;
	     r_uq_tail_ptr <= 'd0;
	     r_uq_next_head_ptr <= 'd1;
	     r_uq_next_tail_ptr <= 'd1;	     
	  end
	else
	  begin
	     r_uq_head_ptr <=  n_uq_head_ptr;
	     r_uq_tail_ptr <=  n_uq_tail_ptr;
	     r_uq_next_head_ptr <= n_uq_next_head_ptr;
	     r_uq_next_tail_ptr <= n_uq_next_tail_ptr;	     
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset  || t_flash_clear)
	  begin
	     r_mem_uq_head_ptr <= 'd0;
	     r_mem_uq_tail_ptr <= 'd0;
	     r_mem_uq_next_head_ptr <= 'd1;
	     r_mem_uq_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_mem_uq_head_ptr <= n_mem_uq_head_ptr;
	     r_mem_uq_tail_ptr <= n_mem_uq_tail_ptr;
	     r_mem_uq_next_head_ptr <= n_mem_uq_next_head_ptr;
	     r_mem_uq_next_tail_ptr <= n_mem_uq_next_tail_ptr;
	  end
     end // always_ff@ (posedge clk// )
   
   
   


   always_comb
     begin
	n_mem_uq_head_ptr = r_mem_uq_head_ptr;
	n_mem_uq_tail_ptr = r_mem_uq_tail_ptr;
	n_mem_uq_next_head_ptr = r_mem_uq_next_head_ptr;
	n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr;


	
	t_mem_uq_empty = (r_mem_uq_head_ptr == r_mem_uq_tail_ptr);
	t_mem_uq_full = (r_mem_uq_head_ptr != r_mem_uq_tail_ptr) && (r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0] == r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]);

	t_mem_uq_next_full = (r_mem_uq_head_ptr != r_mem_uq_next_tail_ptr) && 
			     (r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0] == r_mem_uq_next_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]);

		
	t_mem_uq = r_mem_uq[r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0]];


	t_push_two_mem = uq_push && uq_push_two && uq_uop.is_mem && uq_uop_two.is_mem;
	t_push_one_mem = ((uq_push && uq_uop.is_mem) || (uq_push_two && uq_uop_two.is_mem)) && !t_push_two_mem;

	
	/* these need work */
	if(t_push_two_mem)
	  begin
	     n_mem_uq_tail_ptr = r_mem_uq_tail_ptr + 'd2;
	     n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr + 'd2;

	  end
	else if(uq_push_two && uq_uop_two.is_mem || uq_push && uq_uop.is_mem)
	  begin
	     n_mem_uq_tail_ptr = r_mem_uq_tail_ptr + 'd1;
	     n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr + 'd1;
	  end
	
	if(t_pop_mem_uq)
	  begin
	     n_mem_uq_head_ptr = r_mem_uq_head_ptr + 'd1;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	mem_uq <= t_picked_mem_uop;
	r_mem_uq_lsu_idx <= t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0];
	r_mem_uq_lsu_hold <= r_mem_sched_ld[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] |
			     r_mem_sched_st[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] |
			     r_mem_sched_ser[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	r_mem_uq_commit <= t_mem_issue_cmt;
	r_mem_uq_color <= r_restart_color;
	r_mem_uq_older_st <= r_mem_sched_matrix[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] & t_mem_st_live;
	r_mem_uq_older_ep <= r_mem_sched_ep;
     end

`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mem_aid_next <= 'd1;
	  end
	else if(t_pop_mem_uq)
	  begin
	     r_mem_sched_aid[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= r_mem_aid_next;
	     r_mem_aid_next <= r_mem_aid_next + 'd1;
	  end
	r_mem_uq_aid <= r_mem_sched_aid[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
     end // always_ff@ (posedge clk)

   /* debug: a plain store's address pass is answered once (its PA is in the
    * l1d store buffer from then on).  Flag anything that sends a store whose
    * pass is done back for another one: a late partial / block for its slot,
    * or an address issue (the board livelock: a retired store re-translated,
    * missed the dtlb, and lost its PA with no way to re-resolve it) */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_dbg_st_done;
   logic [63:0] r_dbg_st_done_cyc[N_MEM_SCHED_ENTRIES-1:0];
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_dbg_st_done <= 'd0;
	  end
	else
	  begin
	     if(mem_rsp_valid && mem_rsp_lsu_hold && !mem_rsp_partial && r_mem_sched_st[mem_rsp_lsu_idx] &&
		!r_dbg_st_done[mem_rsp_lsu_idx])
	       begin
		  r_dbg_st_done[mem_rsp_lsu_idx] <= 1'b1;
		  r_dbg_st_done_cyc[mem_rsp_lsu_idx] <= r_cycle;
	       end
	     if((mem_rsp_valid && mem_rsp_partial) || mem_blk_valid)
	       begin
		  if(r_dbg_st_done[mem_rsp_lsu_idx] && r_mem_sched_st[mem_rsp_lsu_idx])
		    begin
		       $display("[stdone] cyc %0d: slot %0d (aid %0d, pass done at %0d) gets %s code %0d: ret %b cmt %b issued %b sp %b ph %b xa %b",
				r_cycle, mem_rsp_lsu_idx, r_mem_sched_aid[mem_rsp_lsu_idx], r_dbg_st_done_cyc[mem_rsp_lsu_idx],
				mem_blk_valid ? "a block" : "a partial", mem_blk_code,
				r_mem_sched_ret[mem_rsp_lsu_idx], r_mem_sched_cmt[mem_rsp_lsu_idx],
				r_mem_sched_issued[mem_rsp_lsu_idx], r_mem_sched_sp[mem_rsp_lsu_idx],
				r_mem_sched_ph[mem_rsp_lsu_idx], r_mem_sched_xa[mem_rsp_lsu_idx]);
		    end
	       end
	     if(t_mem_issue_addr && r_dbg_st_done[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] &&
		!r_mem_sched_xa[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]])
	       begin
		  $display("[stdone] cyc %0d: slot %0d (aid %0d) issues another address pass: ret %b cmt %b",
			   r_cycle, t_mem_sched_select_ptr, r_mem_sched_aid[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]],
			   r_mem_sched_ret[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]],
			   r_mem_sched_cmt[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]]);
	       end
	     if(t_pop_mem_uq)
	       begin
		  r_dbg_st_done[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= 1'b0;
	       end
	  end
     end // always_ff@ (posedge clk)
`endif

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mq_wait <= 'd0;
	     r_uq_wait <= 'd0;
	     r_fp_uq_wait <= 'd0;
	  end
	else if(restart_complete)
	  begin
	     r_mq_wait <= 'd0;
	     r_uq_wait <= 'd0;
	     r_fp_uq_wait <= 'd0;
	  end
	else
	  begin
	     //mem port
	     if(t_push_two_mem)
	       begin
		  r_mq_wait[uq_uop_two.rob_ptr] <= 1'b1;
		  r_mq_wait[uq_uop.rob_ptr] <= 1'b1;
	       end
	     else if(t_push_one_mem)
	       begin
		  r_mq_wait[uq_uop.is_mem ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1; 
	       end
	     if(t_mem_issue_addr)
	       begin
		  r_mq_wait[t_picked_mem_uop.rob_ptr] <= 1'b0;
		  r_memop_pc[t_picked_mem_uop.rob_ptr] <= t_picked_mem_uop.pc[31:0];
	       end
	     /* r_mq_wait = "this op is back in the LSU and will not complete if the
	      * machine flushes now" (t_clr_mask drops its ROB inflight bit).  Only an
	      * LSU-owned block puts it back (it is re-picked, which clears the bit); a
	      * cache-owned block (BLK_MISS/BLK_ST_CONFLICT) stays in the l1d and is
	      * ANSWERED, never re-picked, so setting the bit there leaked it to the next
	      * op in the ROB slot -- a multiply then lost its inflight bit at a flush, the
	      * restart did not wait for it, and its completion landed on a new op. */
	     if(mem_rsp_valid)
	       begin
		  r_mq_wait[mem_rsp_rob_ptr] <= 1'b0;
	       end
	     if(mem_blk_valid && mem_blk_code[2])
	       begin
		  r_mq_wait[mem_rsp_rob_ptr] <= 1'b1;
	       end
	     
	     //int port
	     if(t_push_two_int)
	       begin
		  r_uq_wait[uq_uop.rob_ptr] <= 1'b1;
		  r_uq_wait[uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     else if(t_push_one_int)
	       begin
		  r_uq_wait[uq_uop.is_int ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1; 
	       end
	     
	     if(r_start_int)
	       begin
		  r_uq_wait[int_uop.rob_ptr] <= 1'b0;
	       end
`ifdef SECOND_EXEC_PORT
	     if(r_start_int2)
	       begin
		  r_uq_wait[int_uop2.rob_ptr] <= 1'b0;
	       end
`endif

	     //fp port (mirrors mipscore r_fq_wait: track ops sitting in fp_uq so a
	     // fault-drain can flash-clear their r_rob_inflight via t_clr_mask).
	     if(t_push_two_fp)
	       begin
		  r_fp_uq_wait[uq_uop.rob_ptr] <= 1'b1;
		  r_fp_uq_wait[uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     else if(t_push_one_fp)
	       begin
		  r_fp_uq_wait[uq_uop.is_fp ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     if(t_pop_fp_uq)
	       begin
		  r_fp_uq_wait[fp_uq.rob_ptr] <= 1'b0;
	       end

	  end // else: !if(reset)
     end // always_ff@ (posedge clk)

   
   always_ff@(posedge clk)
     begin
	ea_complete_ptr <= int_uop.rob_ptr;
     end

   /* a store with update (ea_upd) goes into both queues.  Its mem copy is a
    * plain store (no dst: the ack completes the ROB entry); its int copy is
    * rA = rA + (rB | d), not waiting on the store data (srcB) */
   function automatic uop_t mem_copy(input uop_t u);
      begin
	 mem_copy = u;
	 if(u.ea_upd)
	   begin
	      mem_copy.dst_valid = u.ppc[`PPC_RESV];   /* stwcx.: the l1d's answer */
	      mem_copy.flags_dst_valid = 1'b0;
	      mem_copy.is_int = 1'b0;
	      mem_copy.ea_upd = 1'b0;
	   end
      end
   endfunction // mem_copy
   function automatic uop_t int_copy(input uop_t u);
      begin
	 int_copy = u;
	 if(u.ea_upd)
	   begin
	      int_copy.op = u.ppc[`PPC_RESV] ? P_STWCX : S_ADD;
	      int_copy.srcB = u.srcC;
	      int_copy.srcB_valid = u.srcC_valid;
	      int_copy.fp_srcB_valid = 1'b0;   /* stfdu / stfsu: the store data is FP */
	      int_copy.srcC_valid = 1'b0;
	      int_copy.is_mem = 1'b0;
	      int_copy.is_store = 1'b0;
	      if(u.ppc[`PPC_RESV])
		begin
		   /* waits for the l1d's answer (the mem half's register) and
		    * writes only CR0 */
		   int_copy.srcA = u.dst;
		   int_copy.srcA_valid = 1'b1;
		   int_copy.srcB_valid = 1'b0;
		   int_copy.dst = 'd0;
		end
	   end
      end
   endfunction // int_copy

   always_ff@(posedge clk)
     begin
	if(t_push_two_mem)
	  begin
	     //$display("cycle %d : pushing mem ops for rob slots %d & %d", r_cycle, uq_uop_two.rob_ptr, uq_uop.rob_ptr);
	     r_mem_uq[r_mem_uq_next_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= mem_copy(uq_uop_two);
	     r_mem_uq[r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= mem_copy(uq_uop);
	  end
	else if(t_push_one_mem)
	  begin
	     //$display("cycle %d : pushing mem ops for rob slots %d", r_cycle, uq_uop.rob_ptr);
	     r_mem_uq[r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= mem_copy(uq_uop.is_mem ? uq_uop : uq_uop_two);
	  end	
     end // always_ff@ (posedge clk)


   
   

   
   always_comb
     begin
	n_uq_head_ptr = r_uq_head_ptr;
	n_uq_tail_ptr = r_uq_tail_ptr;
	n_uq_next_head_ptr = r_uq_next_head_ptr;
	n_uq_next_tail_ptr = r_uq_next_tail_ptr;
	
	
	t_uq_empty = (r_uq_head_ptr == r_uq_tail_ptr);
	t_uq_full = (r_uq_head_ptr != r_uq_tail_ptr) && 
		    (r_uq_head_ptr[`LG_UQ_ENTRIES-1:0] == r_uq_tail_ptr[`LG_UQ_ENTRIES-1:0]);
	
	t_uq_next_full = (r_uq_head_ptr != r_uq_next_tail_ptr) && 
			 (r_uq_head_ptr[`LG_UQ_ENTRIES-1:0] == r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:0]);

	t_push_two_int = uq_push && uq_push_two && uq_uop.is_int && uq_uop_two.is_int;
	t_push_one_int = ((uq_push && uq_uop.is_int) || (uq_push_two && uq_uop_two.is_int)) && !t_push_two_int;
	
	t_uq_even_rdata = r_uq_even[r_uq_even_raddr];
	t_uq_odd_rdata = r_uq_odd[r_uq_odd_raddr];
	t_uq_head = r_uq_head_ptr[0] ? t_uq_odd_rdata : t_uq_even_rdata;
	t_uq_next = r_uq_head_ptr[0] ? t_uq_even_rdata : t_uq_odd_rdata;
	
	if(t_push_two_int)
	  begin	     
	     n_uq_tail_ptr = r_uq_tail_ptr + 'd2;
	     n_uq_next_tail_ptr = r_uq_next_tail_ptr + 'd2;
	  end
	else if(uq_push_two && uq_uop_two.is_int || uq_push && uq_uop.is_int)
	  begin	     
	     n_uq_tail_ptr = r_uq_tail_ptr + 'd1;
	     n_uq_next_tail_ptr = r_uq_next_tail_ptr + 'd1;
	  end

	
	if(t_pop_uq2)
	  begin
	     n_uq_head_ptr = r_uq_head_ptr + 'd2;
	     n_uq_next_head_ptr = r_uq_next_head_ptr + 'd2;
	  end
	else if(t_pop_uq)
	  begin
	     n_uq_head_ptr = r_uq_head_ptr + 'd1;
	     n_uq_next_head_ptr = r_uq_next_head_ptr + 'd1;
	  end
     end // always_comb

   always_comb
     begin
	uq = t_uq_swz ? t_uq_next : t_uq_head;
	uq2 = t_uq_swz ? t_uq_head : t_uq_next;
     end // always_comb

   /* bank write ports: a push-two writes uq_uop at tail and uq_uop_two at tail+1;
    * a push-one writes whichever of the two is the int op at tail. */
   always_comb
     begin
	t_uq_even_waddr = r_uq_tail_ptr[0] ? r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_tail_ptr[`LG_UQ_ENTRIES-1:1];
	t_uq_odd_waddr = r_uq_tail_ptr[0] ? r_uq_tail_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:1];
	t_uq_even_we = t_push_two_int | (t_push_one_int & !r_uq_tail_ptr[0]);
	t_uq_odd_we = t_push_two_int | (t_push_one_int & r_uq_tail_ptr[0]);
	t_uq_even_wdata = int_copy(((t_push_two_int & r_uq_tail_ptr[0]) | (t_push_one_int & !uq_uop.is_int)) ? uq_uop_two : uq_uop);
	t_uq_odd_wdata = int_copy(((t_push_two_int & !r_uq_tail_ptr[0]) | (t_push_one_int & !uq_uop.is_int)) ? uq_uop_two : uq_uop);
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_uq_even_we)
	  begin
	     r_uq_even[t_uq_even_waddr] <= t_uq_even_wdata;
	  end
	if(t_uq_odd_we)
	  begin
	     r_uq_odd[t_uq_odd_waddr] <= t_uq_odd_wdata;
	  end
     end // always_ff@ (posedge clk)

   /* bank read addresses are registered from the next head pointers so the LUTRAM
    * address comes straight from a flop (no parity mux in front of the read) */
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_uq_even_raddr <= 'd0;
	     r_uq_odd_raddr <= 'd0;
	  end
	else
	  begin
	     r_uq_even_raddr <= n_uq_head_ptr[0] ? n_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1] : n_uq_head_ptr[`LG_UQ_ENTRIES-1:1];
	     r_uq_odd_raddr <= n_uq_head_ptr[0] ? n_uq_head_ptr[`LG_UQ_ENTRIES-1:1] : n_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1];
	  end
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     assert(r_uq_next_head_ptr == r_uq_head_ptr + 'd1);
	     assert(r_uq_next_tail_ptr == r_uq_tail_ptr + 'd1);
	     assert(r_uq_even_raddr == (r_uq_head_ptr[0] ? r_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_head_ptr[`LG_UQ_ENTRIES-1:1]));
	     assert(r_uq_odd_raddr == (r_uq_head_ptr[0] ? r_uq_head_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1]));
	  end
     end
`endif
   
   logic [63:0]        r_cycle;
   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : r_cycle + 'd1;
	
     end

   


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_wb_bitvec <= 'd0;
	  end
	else
	  begin
	     r_wb_bitvec <= n_wb_bitvec;
	  end
     end // always_ff@ (posedge clk)

   always_comb
     begin
	for(integer i = (`MAX_LAT-1); i > -1; i = i-1)
	  begin
	     n_wb_bitvec[i] = r_wb_bitvec[i+1];	     
	  end
	n_wb_bitvec[`DIV32_LAT] = t_start_div & r_start_int;
	
	if(t_start_mul&r_start_int)
	  begin
	     n_wb_bitvec[`MUL_LAT] = 1'b1;
	  end
     end // always_comb

   
   always_comb
     begin
	/* forwarded operands come from the data captured WITH the flag (see the
	 * r_fwd_*_data declarations), never from the free-running result registers */
	t_srcA = r_fwd_int_srcA ? r_fwd_srcA_data :
		 r_fwd_mem_srcA ? r_fwd_srcA_data :
		 w_srcA;
	
	t_srcB = r_fwd_int_srcB ? r_fwd_srcB_data :
		 r_fwd_mem_srcB ? r_fwd_srcB_data :
		 w_srcB;

	t_mem_srcA = r_fwd_int_mem_srcA ? r_fwd_mem_srcA_data :
		     r_fwd_mem_mem_srcA ? r_fwd_mem_srcA_data :
		     w_mem_srcA;

	t_mem_srcC = r_fwd_int_mem_srcC ? r_fwd_mem_srcC_data :
		     r_fwd_mem_mem_srcC ? r_fwd_mem_srcC_data :
		     w_mem_srcC;
`ifdef SECOND_EXEC_PORT
	/* forwarded from the cheap ALU (data captured into the same registers) */
	t_srcA = r_fwd_int2_srcA ? r_fwd_srcA_data : t_srcA;
	t_srcB = r_fwd_int2_srcB ? r_fwd_srcB_data : t_srcB;
	t_mem_srcA = r_fwd_int2_mem_srcA ? r_fwd_mem_srcA_data : t_mem_srcA;
	t_mem_srcC = r_fwd_int2_mem_srcC ? r_fwd_mem_srcC_data : t_mem_srcC;
`endif

     end // always_comb




   //does this scheduler entry contain a valid uop?
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_sched_valid;
   logic [`LG_INT_SCHED_ENTRIES:0] t_alu_sched_alloc_ptr;
   logic 			  t_alu_sched_full;
   /* ENABLE_SCHED_BYPASS: uq head issues straight to the ALU this cycle */
   logic 			  t_uq_bypass;
   logic [`LG_INT_SCHED_ENTRIES:0] t_alu_sched_alloc2_ptr;
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_alloc2_entry;
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_sched_free2;
   logic t_alu_alloc2_srcA_match,
	 t_alu_alloc2_srcB_match;
   
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_alloc_entry, t_alu_select_entry;

   uop_t r_alu_sched_uops[N_INT_SCHED_ENTRIES-1:0];
   uop_t t_picked_uop;

   
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_entry_rdy;
   /* t_alu_srcs_rdy = an entry's operand/ordering readiness (t_alu_entry_rdy without the
    * unit-availability gate); t_alu_div_req = a valid divide that is srcs-ready, i.e. the
    * int side WANTS the divider (feeds only the divider-turn flop below) */
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_srcs_rdy, t_alu_div_req;
   /* the int and FP divides share d0, one op in flight.  r_div_turn says which side may
    * START a divide this cycle -- exclusive, so the two never collide -- and it is a flop,
    * so neither side's select waits on the other's same-cycle wakeup (the FP side's
    * t_fdiv_pop used to be in every int ALU entry's ready).  See the update after the
    * FP-queue pop logic. */
   localparam logic DIV_TURN_INT = 1'b0;
   localparam logic DIV_TURN_FP = 1'b1;
   logic r_div_turn, n_div_turn;
   logic [`LG_INT_SCHED_ENTRIES:0]  t_alu_sched_select_ptr;
   
	
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_srcA_rdy,
				   r_alu_srcB_rdy;
   /* srcC (movn/movz rt) ready, or no srcC */
   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_srcC_ok;
`ifdef ENABLE_INT_SRCC
   /* movn/movz: rt is only a condition, "is its physical register zero" -- one
    * flag bit per int physical register, written with every int PRF write (never
    * physreg 0, which rf4r2w does not write either: its flag stays 1), and a
    * third ready bit that wakes on the same producers as srcA/srcB.  A consumer
    * selected on a writeback match executes the next cycle, after the flag write. */
   logic [N_INT_PRF_ENTRIES-1:0]   r_prf_zero;
   localparam N_ICC_PRF_ENTRIES = (1<<`LG_ICC_PRF_ENTRIES);
   logic [3:0] 			   r_icc_prf[N_ICC_PRF_ENTRIES-1:0];   /* {N, Z, V, C}, by icc version */
   logic [N_ICC_PRF_ENTRIES-1:0]   r_icc_inflight, n_icc_inflight;
   /* somerset: XER's renamed files (core.sv), CA and {SO, OV}, written by the
    * ALU writeback only; readers wake on it as on the icc */
   localparam N_XER_PRF_ENTRIES = (1 << `LG_XER_PRF_ENTRIES);
   logic 			   r_xca_prf[N_XER_PRF_ENTRIES-1:0];
   logic [1:0] 			   r_xso_prf[N_XER_PRF_ENTRIES-1:0];   /* {SO, OV} */
   logic [N_XER_PRF_ENTRIES-1:0]   r_x_inflight[1:0], n_x_inflight[1:0];
   logic [1:0] 			   t_iwb_x;   /* the ALU writeback writes XCA / XSO */
   logic 			   t_xca_out;
   logic [1:0] 			   t_xso_out;
`ifdef VERILATOR
   /* the co-sim checker's mirror of the flag registers (top.cc) */
   import "DPI-C" function void flag_prf_wr(input int ptr, input int data);
   import "DPI-C" function void xer_prf_wr(input int file, input int ptr, input int data);
   /* checkpoint resume (top.cc): the CR fields (ids 64-71, flag regs 0-7 under
    * the reset map), CA (72), {SO, OV} (73) and the FPSCR (74) */
   import "DPI-C" function int have_checkpoint();
   import "DPI-C" function int ckpt_reg(input int id);
`endif
   logic [3:0] 			   t_icc_out;
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_srcC_rdy, t_alu_srcC_match;
   logic 			   t_alu_alloc_srcC_match, t_alu_alloc2_srcC_match;
`endif

   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_srcA_match,
				   t_alu_srcB_match;
   /* icc readers (flags_src_valid): the icc version they read is written */
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_icc_rdy, t_alu_icc_match;
   logic 			   t_alu_alloc_icc_match, t_alu_alloc2_icc_match;
   /* XER readers (xsrc_valid): likewise, per file */
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_xca_rdy, t_alu_xca_match, r_alu_xso_rdy, t_alu_xso_match;
   logic [1:0] 			   t_alu_alloc_x_match, t_alu_alloc2_x_match;
   logic [1:0] 			   t_uq_x_rdy, t_uq2_x_rdy;



   logic t_alu_alloc_srcA_match,
	 t_alu_alloc_srcB_match;
   
   wire [N_INT_SCHED_ENTRIES-1:0] w_alu_sched_oldest_ready;
   
   find_lowest_set_bit#(`LG_INT_SCHED_ENTRIES) ffs_int_sched_alloc( .in(~r_alu_sched_valid & INT_SCHED_USABLE),
							      .y(t_alu_sched_alloc_ptr));

   find_lowest_set_bit#(`LG_INT_SCHED_ENTRIES) ffs_int_sched_alloc2( .in(t_alu_sched_free2),
							       .y(t_alu_sched_alloc2_ptr));

   find_lowest_set_bit#(`LG_INT_SCHED_ENTRIES) ffs_int_sched_select( .in(w_alu_sched_oldest_ready),
								.y(t_alu_sched_select_ptr));

   
   
   always_comb
     begin
	t_alu_alloc_entry = 'd0;
	t_alu_alloc2_entry = 'd0;
	t_alu_select_entry = 'd0;
	if(t_s1_alloc)
	  begin
	     t_alu_alloc_entry[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_s1_alloc2)
	  begin
	     t_alu_alloc2_entry[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_alu_entry_rdy != 'd0)
	  begin
	     t_alu_select_entry[t_alu_sched_select_ptr[`LG_INT_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
     end // always_comb




   always_comb
     begin
	t_picked_uop = t_uq_bypass ? uq : r_alu_sched_uops[t_alu_sched_select_ptr[`LG_INT_SCHED_ENTRIES-1:0]];
	/* r_start_int's next state (see its always_ff) and the picked uop is a divide */
	t_div_start_next = (((t_alu_entry_rdy != 'd0) | t_uq_bypass) & !ds_done) & is_div(t_picked_uop.op);
     end
   
   always_ff@(posedge clk)
     begin
	int_uop <= t_picked_uop;
     end

   /* Wide-immediate table (r9999 f939744): the ALU's pc and jmp_imm (on SPARC the
    * high bits of the simm13 / sethi imm22<<10 / branch and call displacement, which
    * sit in {jmp_imm[15:0], imm}) live in a ROB-indexed LUTRAM instead of riding in
    * every uop-queue and scheduler entry.  Written when the uop is pushed to the issue
    * queues; read with the picked uop's rob_ptr into r_int_pc/r_int_jmp_imm, which line
    * up with int_uop.  The two uops pushed in one cycle hold adjacent ROB slots, so
    * banking by rob_ptr[0] gives each bank one write port.  uop_t is unchanged:
    * synthesis drops the now-unread pc/jmp_imm bits from the queue and the ALU
    * scheduler (the FP and memory paths read jmp_imm from their own queues). */
   localparam N_WIT_BANK = N_ROB_ENTRIES/2;
   (* ram_style = "distributed" *) logic [`M_WIDTH-1:0] r_wit_pc_even[N_WIT_BANK];
   (* ram_style = "distributed" *) logic [`M_WIDTH-1:0] r_wit_pc_odd[N_WIT_BANK];
   (* ram_style = "distributed" *) logic [`M_WIDTH-17:0] r_wit_jmp_even[N_WIT_BANK];
   (* ram_style = "distributed" *) logic [`M_WIDTH-17:0] r_wit_jmp_odd[N_WIT_BANK];
   logic [`M_WIDTH-1:0]  r_int_pc;
   logic [`M_WIDTH-17:0] r_int_jmp_imm;
   logic t_wit_even_we, t_wit_odd_we, t_wit_even_two, t_wit_odd_two;
   uop_t t_wit_even_uop, t_wit_odd_uop;
   logic [`LG_ROB_ENTRIES-2:0] t_wit_raddr;

   always_comb
     begin
	t_wit_even_two = uq_push_two & !uq_uop_two.rob_ptr[0];
	t_wit_odd_two = uq_push_two & uq_uop_two.rob_ptr[0];
	t_wit_even_we = (uq_push & !uq_uop.rob_ptr[0]) | t_wit_even_two;
	t_wit_odd_we = (uq_push & uq_uop.rob_ptr[0]) | t_wit_odd_two;
	t_wit_even_uop = t_wit_even_two ? uq_uop_two : uq_uop;
	t_wit_odd_uop = t_wit_odd_two ? uq_uop_two : uq_uop;
	t_wit_raddr = t_picked_uop.rob_ptr[`LG_ROB_ENTRIES-1:1];
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_wit_even_we)
	  begin
	     r_wit_pc_even[t_wit_even_uop.rob_ptr[`LG_ROB_ENTRIES-1:1]] <= t_wit_even_uop.pc;
	     r_wit_jmp_even[t_wit_even_uop.rob_ptr[`LG_ROB_ENTRIES-1:1]] <= t_wit_even_uop.jmp_imm;
	  end
	if(t_wit_odd_we)
	  begin
	     r_wit_pc_odd[t_wit_odd_uop.rob_ptr[`LG_ROB_ENTRIES-1:1]] <= t_wit_odd_uop.pc;
	     r_wit_jmp_odd[t_wit_odd_uop.rob_ptr[`LG_ROB_ENTRIES-1:1]] <= t_wit_odd_uop.jmp_imm;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	r_int_pc <= t_picked_uop.rob_ptr[0] ? r_wit_pc_odd[t_wit_raddr] : r_wit_pc_even[t_wit_raddr];
	r_int_jmp_imm <= t_picked_uop.rob_ptr[0] ? r_wit_jmp_odd[t_wit_raddr] : r_wit_jmp_even[t_wit_raddr];
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && uq_push && uq_push_two && (uq_uop.rob_ptr[0] == uq_uop_two.rob_ptr[0]))
	  begin
	     $display("WIT: two pushes to the same bank, rob_ptr %d and %d", uq_uop.rob_ptr, uq_uop_two.rob_ptr);
	     $stop;
	  end
	if(!reset && r_start_int && ((r_int_pc != int_uop.pc) || (r_int_jmp_imm != int_uop.jmp_imm)))
	  begin
	     $display("WIT: table mismatch at rob_ptr %d: pc %x vs %x, jmp_imm %x vs %x",
		      int_uop.rob_ptr, r_int_pc, int_uop.pc, r_int_jmp_imm, int_uop.jmp_imm);
	     $stop;
	  end
     end // always_ff@ (posedge clk)
`endif

`ifdef TOPDOWN
   /* per-uop stage stamps (see core.sv TOPDOWN): 1 = enters the ALU scheduler,
    * 2 = ALU execute starts, 3 = memory uop dispatched to address generation */
   import "DPI-C" function void topdown_uop(input int ev, input int rob_ptr);
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(t_s1_alloc || t_uq_bypass)
	       begin
		  topdown_uop(1, {{(32-`LG_ROB_ENTRIES){1'b0}}, uq.rob_ptr});
	       end
	     if(t_s1_alloc2 || t_s2_alloc)
	       begin
		  topdown_uop(1, {{(32-`LG_ROB_ENTRIES){1'b0}}, uq2.rob_ptr});
	       end
	     if(r_start_int)
	       begin
		  topdown_uop(2, {{(32-`LG_ROB_ENTRIES){1'b0}}, int_uop.rob_ptr});
	       end
`ifdef SECOND_EXEC_PORT
	     if(r_start_int2)
	       begin
		  topdown_uop(2, {{(32-`LG_ROB_ENTRIES){1'b0}}, int_uop2.rob_ptr});
	       end
`endif
	     if(t_mem_issue_addr)
	       begin
		  topdown_uop(3, {{(32-`LG_ROB_ENTRIES){1'b0}}, t_picked_mem_uop.rob_ptr});
	       end
	  end
     end // always_ff
`endif

`ifdef PIPETRACE
   /* pipetrace stage events (letters in gen_html.cc), joined by rob index in top.cc */
   import "DPI-C" function void pt_event(input int rob_ptr, input int letter, input longint cycle);
   function int pt_rob(logic [`LG_ROB_ENTRIES-1:0] p);
      return {{(32-`LG_ROB_ENTRIES){1'b0}}, p};
   endfunction
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(r_start_int)
	       begin
		  pt_event(pt_rob(int_uop.rob_ptr), "S", r_cycle);
	       end
`ifdef SECOND_EXEC_PORT
	     if(r_start_int2)
	       begin
		  pt_event(pt_rob(int_uop2.rob_ptr), "S", r_cycle);
	       end
`endif
	     if(t_pop_mem_uq)
	       begin
		  pt_event(pt_rob(t_mem_uq.rob_ptr), "Q", r_cycle);
	       end
	     if(t_mem_issue_addr)
	       begin
		  pt_event(pt_rob(t_picked_mem_uop.rob_ptr), "S", r_cycle);
	       end
	     if(mem_blk_valid)
	       begin
		  pt_event(pt_rob(mem_rsp_rob_ptr),
			   (mem_blk_code == BLK_MISS) ? "B" :
			   (mem_blk_code == BLK_ST_CONFLICT) ? "X" :
			   (mem_blk_code == BLK_SB_CONFLICT) ? "W" :
			   (mem_blk_code == BLK_UNCACHEABLE) ? "U" : "D", r_cycle);
	       end
	     if(mem_wake_valid && r_mem_sched_valid[mem_rsp_lsu_idx])
	       begin
		  pt_event(pt_rob(r_mem_sched_uops[mem_rsp_lsu_idx].rob_ptr), "K", r_cycle);
	       end
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  if(t_blk_release[i] && r_mem_sched_valid[i])
		    begin
		       pt_event(pt_rob(r_mem_sched_uops[i].rob_ptr), "K", r_cycle);
		    end
	       end
	     if(r_sd_go)
	       begin
		  pt_event(pt_rob(r_sd_rob), "Z", r_cycle);
	       end
	  end
     end // always_ff@ (negedge clk)
`endif

   always_ff@(posedge clk)
     begin
	r_start_int <= reset ? 1'b0 : (((t_alu_entry_rdy != 'd0) | t_uq_bypass) & !ds_done);
     end // always_comb

   
   
   always_comb
     begin
	//allocation forwarding
	t_alu_alloc_srcA_match = uq.srcA_valid && (
						   (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq.srcA)) ||
						   (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq.srcA)) ||
						   (w_alu2_wb & (w_alu2_dst == uq.srcA))
						   );
	t_alu_alloc_srcB_match = uq.srcB_valid && (
						   (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq.srcB)) ||
						   (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq.srcB)) ||
						   (w_alu2_wb & (w_alu2_dst == uq.srcB))
						   );

	t_alu_alloc2_srcA_match = uq2.srcA_valid && (
						     (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq2.srcA)) ||
						     (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq2.srcA)) ||
						   (w_alu2_wb & (w_alu2_dst == uq2.srcA))
						     );
	t_alu_alloc2_srcB_match = uq2.srcB_valid && (
						     (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq2.srcB)) ||
						     (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq2.srcB)) ||
						   (w_alu2_wb & (w_alu2_dst == uq2.srcB))
						     );
	t_alu_alloc_icc_match = uq.flags_src_valid &&
				((t_iwb & t_iwb_flags & (t_iwb_icc_dst == uq.icc_src)) |
				 (w_alu2_flags & (w_alu2_icc_dst == uq.icc_src)) |
				 (w_fcc_wb & (r_cvt_icc_dst == uq.icc_src)));
	t_alu_alloc2_icc_match = uq2.flags_src_valid &&
				 ((t_iwb & t_iwb_flags & (t_iwb_icc_dst == uq2.icc_src)) |
				 (w_alu2_flags & (w_alu2_icc_dst == uq2.icc_src)) |
				  (w_fcc_wb & (r_cvt_icc_dst == uq2.icc_src)));
	for(integer x = 0; x < 2; x = x + 1)
	  begin
	     t_alu_alloc_x_match[x] = uq.xsrc_valid[x] && t_iwb_x[x] && (int_uop.xdst[x] == uq.xsrc[x]);
	     t_alu_alloc2_x_match[x] = uq2.xsrc_valid[x] && t_iwb_x[x] && (int_uop.xdst[x] == uq2.xsrc[x]);
	     /* an XER source ready as the uop enters the scheduler */
	     t_uq_x_rdy[x] = uq.xsrc_valid[x] ? (!r_x_inflight[x][uq.xsrc[x]] | t_alu_alloc_x_match[x]) : 1'b1;
	     t_uq2_x_rdy[x] = uq2.xsrc_valid[x] ? (!r_x_inflight[x][uq2.xsrc[x]] | t_alu_alloc2_x_match[x]) : 1'b1;
	  end
`ifdef ENABLE_INT_SRCC
	t_alu_alloc_srcC_match = uq.srcC_valid && (
						   (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq.srcC)) ||
						   (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq.srcC)) ||
						   (w_alu2_wb & (w_alu2_dst == uq.srcC))
						   );
	t_alu_alloc2_srcC_match = uq2.srcC_valid && (
						     (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == uq2.srcC)) ||
						     (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == uq2.srcC)) ||
						   (w_alu2_wb & (w_alu2_dst == uq2.srcC))
						     );
`endif

     end // always_comb
  

   logic [N_INT_SCHED_ENTRIES-1:0] t_alu_sched_mask_valid;
   logic [N_INT_SCHED_ENTRIES-1:0] r_alu_sched_matrix [N_INT_SCHED_ENTRIES-1:0];

   
   always_comb
     begin
	t_alu_sched_mask_valid = r_alu_sched_valid & (~t_alu_select_entry);
     end

   generate
      for(genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
	begin
	   assign w_alu_sched_oldest_ready[i] = t_alu_entry_rdy[i] & (~(|(t_alu_entry_rdy & r_alu_sched_matrix[i])));
	   always_ff@(posedge clk)
	     begin
		if(reset || t_flash_clear)
		  begin
		     r_alu_sched_matrix[i] <= 'd0;
		  end
		else if(t_alu_alloc_entry[i])
		  begin
		     r_alu_sched_matrix[i] <= t_alu_sched_mask_valid;
		  end
		else if(t_alu_alloc2_entry[i])
		  begin
		     r_alu_sched_matrix[i] <= t_alu_sched_mask_valid | t_alu_alloc_entry;
		  end
		else if(t_alu_entry_rdy != 'd0)
		  begin
		     r_alu_sched_matrix[i] <= r_alu_sched_matrix[i] & (~t_alu_select_entry);
		  end
	     end
	end // for (genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
   endgenerate

   //always_ff@(negedge clk)
   //begin
   //if(t_alu_entry_rdy != 'd0)
   //	  $display("w_alu_sched_oldest = %b, w_alu_sched_oldest_ready = %b, t_alu_entry_rdy = %b", 
   //w_alu_sched_oldest, w_alu_sched_oldest_ready, t_alu_entry_rdy);
   //end
   
   generate
      for(genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
	begin
	   always_comb
	     begin
		t_alu_srcA_match[i] = r_alu_sched_uops[i].srcA_valid && (
									 (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == r_alu_sched_uops[i].srcA)) ||
									 (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == r_alu_sched_uops[i].srcA)) ||
						   (w_alu2_wb & (w_alu2_dst == r_alu_sched_uops[i].srcA))
									 );
		t_alu_srcB_match[i] = r_alu_sched_uops[i].srcB_valid && (
									 (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == r_alu_sched_uops[i].srcB)) ||
									 (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == r_alu_sched_uops[i].srcB)) ||
						   (w_alu2_wb & (w_alu2_dst == r_alu_sched_uops[i].srcB))
									 );

		t_alu_icc_match[i] = r_alu_sched_uops[i].flags_src_valid &&
				     ((t_iwb & t_iwb_flags & (t_iwb_icc_dst == r_alu_sched_uops[i].icc_src)) |
				 (w_alu2_flags & (w_alu2_icc_dst == r_alu_sched_uops[i].icc_src)) |
				      (w_fcc_wb & (r_cvt_icc_dst == r_alu_sched_uops[i].icc_src)));
		t_alu_xca_match[i] = r_alu_sched_uops[i].xsrc_valid[`XCA] && t_iwb_x[`XCA] &&
				     (int_uop.xdst[`XCA] == r_alu_sched_uops[i].xsrc[`XCA]);
		t_alu_xso_match[i] = r_alu_sched_uops[i].xsrc_valid[`XSO] && t_iwb_x[`XSO] &&
				     (int_uop.xdst[`XSO] == r_alu_sched_uops[i].xsrc[`XSO]);
`ifdef ENABLE_INT_SRCC
		t_alu_srcC_match[i] = r_alu_sched_uops[i].srcC_valid && (
									 (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == r_alu_sched_uops[i].srcC)) ||
									 (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == r_alu_sched_uops[i].srcC)) ||
						   (w_alu2_wb & (w_alu2_dst == r_alu_sched_uops[i].srcC))
									 );
		t_alu_srcC_ok[i] = t_alu_srcC_match[i] | r_alu_srcC_rdy[i];
`else
		t_alu_srcC_ok[i] = 1'b1;
`endif
	

		//is_mult(r_alu_sched_uops[i].op);
		
		t_alu_srcs_rdy[i] = (
					(t_alu_srcA_match[i] |r_alu_srcA_rdy[i]) &
					(t_alu_srcB_match[i] |r_alu_srcB_rdy[i]) &
					(t_alu_icc_match[i] |r_alu_icc_rdy[i]) &
					(t_alu_xca_match[i] | r_alu_xca_rdy[i]) &
					(t_alu_xso_match[i] | r_alu_xso_rdy[i]) &
					t_alu_srcC_ok[i] &
					(!r_alu_sched_uops[i].oldest_first ||
					 (head_of_rob_ptr_valid &&
					  (r_alu_sched_uops[i].rob_ptr == head_of_rob_ptr))) );
		t_alu_div_req[i] = r_alu_sched_valid[i] & is_div(r_alu_sched_uops[i].op) & t_alu_srcs_rdy[i];
		t_alu_entry_rdy[i] = r_alu_sched_valid[i] &&
				     (is_div(r_alu_sched_uops[i].op) ?  (w_div_ok & (r_div_turn == DIV_TURN_INT) & !r_wb_bitvec[1]) :  (is_mult(r_alu_sched_uops[i].op) ?  !r_wb_bitvec[`MUL_LAT+2] : !r_wb_bitvec[1]))
				     ? t_alu_srcs_rdy[i] : 1'b0;
	     end // always_comb
	   
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alu_srcA_rdy[i] <= 1'b0;
		     r_alu_srcB_rdy[i] <= 1'b0;
		     r_alu_icc_rdy[i] <= 1'b0;
		     r_alu_xca_rdy[i] <= 1'b0;
		     r_alu_xso_rdy[i] <= 1'b0;
		  end
		else
		  begin
		     if(t_alu_alloc_entry[i])
		       begin //allocating to this entry
			  r_alu_xca_rdy[i] <= t_uq_x_rdy[`XCA];
			  r_alu_xso_rdy[i] <= t_uq_x_rdy[`XSO];
			  r_alu_srcA_rdy[i] <= uq.srcA_valid ? (!r_prf_inflight[uq.srcA] | t_alu_alloc_srcA_match) : 1'b1;
			  r_alu_srcB_rdy[i] <= uq.srcB_valid ? (!r_prf_inflight[uq.srcB] | t_alu_alloc_srcB_match) : 1'b1;
			  r_alu_icc_rdy[i] <= uq.flags_src_valid ? (!r_icc_inflight[uq.icc_src] | t_alu_alloc_icc_match) : 1'b1;
		       end
		     else if(t_alu_alloc2_entry[i])
		       begin
			  r_alu_xca_rdy[i] <= t_uq2_x_rdy[`XCA];
			  r_alu_xso_rdy[i] <= t_uq2_x_rdy[`XSO];
			  r_alu_srcA_rdy[i] <= uq2.srcA_valid ? (!r_prf_inflight[uq2.srcA] | t_alu_alloc2_srcA_match) : 1'b1;
			  r_alu_srcB_rdy[i] <= uq2.srcB_valid ? (!r_prf_inflight[uq2.srcB] | t_alu_alloc2_srcB_match) : 1'b1;
			  r_alu_icc_rdy[i] <= uq2.flags_src_valid ? (!r_icc_inflight[uq2.icc_src] | t_alu_alloc2_icc_match) : 1'b1;
		       end
		     else if(t_alu_select_entry[i])
		       begin
			  r_alu_srcA_rdy[i] <= 1'b0;
			  r_alu_srcB_rdy[i] <= 1'b0;
			  r_alu_icc_rdy[i] <= 1'b0;
			  r_alu_xca_rdy[i] <= 1'b0;
			  r_alu_xso_rdy[i] <= 1'b0;
		       end
		     else if(r_alu_sched_valid[i])
		       begin
			  r_alu_xca_rdy[i] <= r_alu_xca_rdy[i] | t_alu_xca_match[i];
			  r_alu_xso_rdy[i] <= r_alu_xso_rdy[i] | t_alu_xso_match[i];
			  r_alu_srcA_rdy[i] <= r_alu_srcA_rdy[i] | t_alu_srcA_match[i];
			  r_alu_srcB_rdy[i] <= r_alu_srcB_rdy[i] | t_alu_srcB_match[i];
			  r_alu_icc_rdy[i] <= r_alu_icc_rdy[i] | t_alu_icc_match[i];
		       end // else: !if(t_pop_uq&&(t_alu_sched_alloc_ptr == i))
		     
		  end // else: !if(reset)
	     end // always_ff@ (posedge clk)
`ifdef ENABLE_INT_SRCC
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alu_srcC_rdy[i] <= 1'b0;
		  end
		else if(t_alu_alloc_entry[i])
		  begin
		     r_alu_srcC_rdy[i] <= uq.srcC_valid ? (!r_prf_inflight[uq.srcC] | t_alu_alloc_srcC_match) : 1'b1;
		  end
		else if(t_alu_alloc2_entry[i])
		  begin
		     r_alu_srcC_rdy[i] <= uq2.srcC_valid ? (!r_prf_inflight[uq2.srcC] | t_alu_alloc2_srcC_match) : 1'b1;
		  end
		else if(t_alu_select_entry[i])
		  begin
		     r_alu_srcC_rdy[i] <= 1'b0;
		  end
		else if(r_alu_sched_valid[i])
		  begin
		     r_alu_srcC_rdy[i] <= r_alu_srcC_rdy[i] | t_alu_srcC_match[i];
		  end
	     end // always_ff@ (posedge clk)
`endif
	end // for (genvar i = 0; i < LG_INT_SCHED_ENTRIES; i=i+1)
   endgenerate
   
   
   
   /* second free entry: any free entry other than the first allocation's */
   always_comb
     begin
	t_alu_sched_free2 = ~r_alu_sched_valid & INT_SCHED_USABLE;
	t_alu_sched_free2[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] = 1'b0;
     end

   always_comb
     begin
	t_pop_uq = 1'b0;
	t_uq_bypass = 1'b0;
	t_alu_sched_full = (&(r_alu_sched_valid | ~INT_SCHED_USABLE));
`ifdef ENABLE_SCHED_BYPASS
	/* An entry written into the scheduler is not selectable until the next
	 * cycle, so a uq-head uop whose operands are already ready would wait a
	 * cycle for nothing.  When no scheduler entry is ready (so oldest-ready
	 * priority is unaffected), issue the uq head directly.  Readiness is the
	 * same !inflight|alloc-match test used when the uop is written into an
	 * entry; the operand read and the r_fwd_* capture follow t_picked_uop.
	 * div/mult/oldest_first keep the normal path. */
	t_uq_bypass = !(t_flash_clear || t_uq_empty) && (t_alu_entry_rdy == 'd0) &&
		      !is_div(uq.op) && !is_mult(uq.op) && !uq.oldest_first && !r_wb_bitvec[1] &&
		      (uq.srcA_valid ? (!r_prf_inflight[uq.srcA] | t_alu_alloc_srcA_match) : 1'b1) &&
		      (uq.srcB_valid ? (!r_prf_inflight[uq.srcB] | t_alu_alloc_srcB_match) : 1'b1) &&
		      (uq.flags_src_valid ? (!r_icc_inflight[uq.icc_src] | t_alu_alloc_icc_match) : 1'b1) &&
		      t_uq_x_rdy[`XCA] && t_uq_x_rdy[`XSO]
`ifdef ENABLE_INT_SRCC
		      && (uq.srcC_valid ? (!r_prf_inflight[uq.srcC] | t_alu_alloc_srcC_match) : 1'b1)
`endif
		      ;
`endif
	t_pop_uq = !(t_flash_clear || t_uq_empty ||t_alu_sched_full) || t_uq_bypass;
	t_pop_uq2 = 1'b0;
`ifdef ENABLE_UQ_DUAL_POP
	/* The uq pops one uop per cycle but allocation pushes up to two, so
	 * back-to-back int pairs queue here.  Pop the second uq entry into a
	 * second free scheduler entry.  Both uops were pushed in earlier cycles,
	 * so their inflight bits already reflect each other (no pair hazard). */
	t_pop_uq2 = t_pop_uq && (r_uq_next_head_ptr != r_uq_tail_ptr) && (t_alu_sched_free2 != 'd0);
`endif
	t_s1_alloc = t_pop_uq && !t_uq_bypass;
	t_s1_alloc2 = t_pop_uq2;
	t_s2_alloc = 1'b0;
	t_uq_swz = 1'b0;
`ifdef SECOND_EXEC_PORT
	/* rv64core steering: a cheap uop goes to the cheap ALU's scheduler whenever it
	 * has room; two uops pop together when one of them is cheap and each scheduler
	 * takes one (swizzled so uq -> s1, uq2 -> s2).  No bypass, no dual pop into s1.
	 * The two were pushed in earlier cycles, so their inflight bits already reflect
	 * each other (no pair hazard). */
	t_head_cheap = is_cheap_int(t_uq_head);
	t_next_cheap = is_cheap_int(t_uq_next);
	t_s1_ok = !(t_flash_clear || t_uq_empty || t_alu_sched_full);
	t_s2_ok = !(t_flash_clear || t_uq_empty || t_alu_sched2_full);
	t_sched_two = t_s1_ok && t_s2_ok && (r_uq_next_head_ptr != r_uq_tail_ptr) &&
		      (t_head_cheap || t_next_cheap);
	t_head_to_s2 = !t_sched_two && t_s2_ok && t_head_cheap;
	t_uq_swz = (t_sched_two && t_head_cheap && !t_next_cheap) || t_head_to_s2;
	t_s1_alloc = t_sched_two || (!t_head_to_s2 && t_s1_ok);
	t_s1_alloc2 = 1'b0;
	t_s2_alloc = t_sched_two || t_head_to_s2;
	t_pop_uq = t_s1_alloc || t_s2_alloc;
	t_pop_uq2 = t_sched_two;
`endif
     end
   
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_alu_sched_valid <= 'd0;
	  end
	else
	  begin
	     if(t_s1_alloc)
	       begin
		  /* USABLE, not 1: unusable entries' valid bits are then a constant 0 */
		  r_alu_sched_valid[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= INT_SCHED_USABLE[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]];
		  r_alu_sched_uops[t_alu_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= uq;
	       end
	     if(t_s1_alloc2)
	       begin
		  r_alu_sched_valid[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= INT_SCHED_USABLE[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]];
		  r_alu_sched_uops[t_alu_sched_alloc2_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= uq2;
	       end
	     if(t_alu_entry_rdy != 'd0)
	       begin
		  r_alu_sched_valid[t_alu_sched_select_ptr[`LG_INT_SCHED_ENTRIES-1:0]] <= 1'b0;
	       end
	  end // else: !if(reset)
     end

   mul #(.W(`M_WIDTH)) m(
			 .clk(clk),
			 .reset(reset),
			 .is_signed((int_uop.op == P_MULLW) || (int_uop.op == P_MULHW)),
			 .go(t_start_mul&r_start_int),
			 .src_A(t_srcA),
			 .src_B(w_s_op2),
			 .rob_ptr_in(int_uop.rob_ptr),
			 .dst_ptr_in(int_uop.dst),
			 .dst_val_in(int_uop.dst_valid),
			 .cc_in(int_uop.flags_dst_valid),
			 .icc_ptr_in(int_uop.icc_dst),
			 .hi_in((int_uop.op == P_MULHW) || (int_uop.op == P_MULHWU)),
			 .y(t_mul_result),
			 .complete(t_mul_complete),
			 .rob_ptr_out(t_rob_ptr_out),
			 .dst_ptr_out(w_mul_dst),
			 .dst_val_out(w_mul_dst_val),
			 .cc_out(w_mul_cc),
			 .icc_ptr_out(w_mul_icc_dst),
			 .hi_out(w_mul_hi)
	 );

   /* ---- multiply / divide writeback ----
    * mullw/mulhw/mulhwu: rd at the multiplier's completion.  divw/divwu: rd =
    * the quotient of {w_div_hi, rA} / rB.  One divide is in flight
    * (uni_divider): its rd and saturation rules are held here from its start. */
   logic [`LG_PRF_ENTRIES-1:0] r_div_dst;
   logic [`LG_ICC_PRF_ENTRIES-1:0] r_div_icc_dst;
   logic 		       r_div_dst_val, r_div_cc, r_div_signed, r_div_min_m1;
   /* somerset divw/divwu: the dividend's high word is rA's sign (or 0) */
   wire 		       w_div_ppc = (int_uop.op == P_DIVW) | (int_uop.op == P_DIVWU);
   wire [31:0] 		       w_div_hi = (int_uop.op == P_DIVW) ? {32{t_srcA[31]}} : 32'd0;
   logic 		       r_div_ppc;
   always_ff@(posedge clk)
     begin
	if(t_start_div)
	  begin
	     r_div_dst <= int_uop.dst;
	     r_div_dst_val <= int_uop.dst_valid;
	     r_div_cc <= int_uop.flags_dst_valid;
	     r_div_icc_dst <= int_uop.icc_dst;
	     r_div_signed <= t_signed_div;
	     r_div_ppc <= w_div_ppc;
	     /* INT64_MIN / -1: the only quotient past int64 (interpret.cc); divw:
	      * INT_MIN / -1 */
	     r_div_min_m1 <= (w_div_ppc ? ({w_div_hi, t_srcA[31:0]} == 64'hffffffff80000000) :
			      ({w_div_hi, t_srcA[31:0]} == 64'h8000000000000000)) &&
			     (w_s_op2 == 32'hffffffff);
	  end
     end // always_ff@ (posedge clk)
   wire [63:0] w_div_q = w_div_y[63:0];
   wire        w_div_ovf = r_div_signed ? (r_div_min_m1 | (w_div_q[63:31] != {33{w_div_q[63]}})) :
		 (w_div_q[63:32] != 32'd0);
   wire [31:0] w_div_rd = r_div_ppc ? (r_div_min_m1 ? 32'd0 : w_div_q[31:0]) :   /* divw: undefined -> 0 */
		 !w_div_ovf ? w_div_q[31:0] :
		 !r_div_signed ? 32'hffffffff :
		 (r_div_min_m1 | !w_div_q[63]) ? 32'h7fffffff :
		 32'h80000000;
   wire        w_mul_wb = t_mul_complete & w_mul_dst_val;
   wire        w_div_wb = t_div_complete & r_div_dst_val;

   /* integer writeback port 0 (and its wakeup / forwarding): the ALU, or a
    * multiply or divide completing.  They are exclusive -- r_wb_bitvec reserves
    * the multiplier's slot, and uni_divider drains only into a free one. */
   always_comb
     begin
	t_iwb = (r_start_int & t_wr_int_prf) | w_mul_wb | w_div_wb;
	t_iwb_dst = w_mul_wb ? w_mul_dst : w_div_wb ? r_div_dst : int_uop.dst;
	t_iwb_data = w_mul_wb ? (w_mul_hi ? `M_WIDTH'(t_mul_result[63:32]) : t_mul_result[`M_WIDTH-1:0]) :
		     w_div_wb ? w_div_rd : t_result;
	t_iwb_flags = w_mul_wb ? w_mul_cc : w_div_wb ? r_div_cc : int_uop.flags_dst_valid;
	t_iwb_icc_dst = w_mul_wb ? w_mul_icc_dst : w_div_wb ? r_div_icc_dst : int_uop.icc_dst;
	t_iwb_icc = w_mul_wb ? {t_mul_result[31], (t_mul_result[31:0] == 32'd0), 2'b00} :
		    w_div_wb ? {w_div_rd[31], (w_div_rd == 32'd0), w_div_ovf, 1'b0} :
		    t_icc_out;
	t_iwb_x = (r_start_int & t_wr_int_prf & !w_mul_wb & !w_div_wb) ? int_uop.xdst_valid : 2'b00;
     end // always_comb
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && ((r_start_int & t_alu_valid & (t_mul_complete | t_div_complete)) ||
		      (t_mul_complete & t_div_complete)))
	  begin
	     $display("[IWB] cyc=%0d writeback collision: alu %b mul %b div %b",
		      r_cycle, r_start_int & t_alu_valid, t_mul_complete, t_div_complete);
	     $stop;
	  end
     end
`endif

   /* CLZ-accelerated divider (ported from rv64core/nu_divider). It finishes
    * early and holds the result until an int writeback slot is free (the other
    * writers are the multiplier and the ALU). The DIV32/64_LAT reservation above
    * is the backstop that guarantees a free slot by the worst-case latency. */
   /* 64 bits wide whatever M_WIDTH is: the FP divides need it */
   uni_divider #(.LG_W(6))
   d0 (
       .clk(clk),
       .reset(reset),
       /* ds_done: a restart's flush is under way, so an op still in d0 is dead */
       .flush(ds_done),
       /* defer the divide's WB drain for ANY int completion: the divide shares the ROB completion port complete_bundle_1 with plain
	* ALU ops (r_start_int & t_alu_valid), and div wins that mux -- so draining in
	* the same cycle an ALU op completes DROPS the ALU op's completion -> its ROB
	* entry never completes -> head wedge (rv64core's `r_start_int | t_mul_complete`
	* guard). */
       .wb_slot_used(t_mul_complete | r_start_int),
       .is_32b(1'b0),
       /* {w_div_hi, rA} by operand 2, sign- or zero-extended */
       .srcA({w_div_hi, t_srcA[31:0]}),
       .srcB(t_signed_div ? {{32{w_s_op2[31]}}, w_s_op2} : {32'd0, w_s_op2}),
       .rob_ptr_in(int_uop.rob_ptr),
       .is_signed_div(t_signed_div),
       .start_div(t_start_div),
       .start_div_next(t_div_start_next),
       .fp_start_next(t_fdiv_pop),
       .y(w_div_y),
       .rob_ptr_out(t_div_rob_ptr_out),
       .complete(t_div_complete),
       .ready(t_div_ready),
       .div_ok(w_div_ok),
       /* somerset: fdiv / fsqrt / fres run as the double ops (fp_sgl rounds to single) */
       .fp_opcode(((r_fp_iss_uop.op == PF_DIV) || (r_fp_iss_uop.op == PF_RES)) ? DP_DIV :
		  (r_fp_iss_uop.op == PF_SQRT) ? DP_SQRT : r_fp_iss_uop.op),
       .fp_start(t_fdiv_start),
`ifdef ENABLE_MIPS4
       /* recip = 1.0 / fs: the constant dividend, fs as the divisor */
       .fp_src_a(((r_fp_iss_uop.op == SP_RECIP) || (r_fp_iss_uop.op == DP_RECIP)) ?
		 ((r_fp_iss_uop.op == DP_RECIP) ? 64'h3ff0000000000000 : 64'h000000003f800000) : w_fp_srcA),
       .fp_src_b(((r_fp_iss_uop.op == SP_RECIP) || (r_fp_iss_uop.op == DP_RECIP)) ? w_fp_srcA : w_fp_srcB),
`else
       /* fres = 1.0 / frB (srcA) */
       .fp_src_a((r_fp_iss_uop.op == PF_RES) ? 64'h3ff0000000000000 : w_fp_srcA),
       .fp_src_b((r_fp_iss_uop.op == PF_RES) ? w_fp_srcA : w_fp_srcB),
`endif
       .fp_rm(w_fsr_rd),
       .fp_ns(w_fsr_ns),
       .fp_sgl(r_fp_iss_uop.ppc[`PPC_FSGL]),
       .fp_rob_ptr_in(r_fp_iss_uop.rob_ptr),
       .fp_dst_ptr_in(r_fp_iss_uop.dst),
       .fp_wb_slot_used(t_fdiv_wb_used),
       .fp_ready(w_fdiv_ready),
       .fp_complete(w_fdiv_complete),
       .fp_y(w_fdiv_y),
       .fp_fflags(w_fdiv_fflags),
       .fp_fr(w_fdiv_fr),
       .fp_denorm(w_fdiv_denorm),
       .fp_rob_ptr_out(w_fdiv_rob_ptr),
       .fp_dst_ptr_out(w_fdiv_dst_ptr)
       );
   
   assign divide_ready = t_div_ready;
`ifdef VERILATOR
   /* div_ok must never claim a free divider that is busy (that would start two ops on
    * d0).  It may be pessimistic: besides a flush cycle, a SPARC divide by zero issues
    * (t_div_start_next) but traps instead of starting the divider (t_start_div has
    * !t_trap, from the divisor read at execute), so div_ok is 0 for that one cycle while
    * ready is 1 -- and the trap flushes next anyway.  MIPS divides cannot trap, so r9999
    * checks equality. */
   always_ff@(posedge clk)
     begin
	if(!reset && !ds_done && w_div_ok && !t_div_ready)
	  begin
	     $display("exec: div_ok %b != divider ready %b", w_div_ok, t_div_ready);
	     $stop;
	  end
	/* r_div_turn is exclusive: an int and a FP divide never both start next cycle */
	if(!reset && t_div_start_next && t_fdiv_pop)
	  begin
	     $display("exec: int and FP divide picked for d0 in the same cycle (turn %b)", r_div_turn);
	     $stop;
	  end
     end
`endif




   
   always_comb
     begin
	n_mq_head_ptr = r_mq_head_ptr;
	n_mq_tail_ptr = r_mq_tail_ptr;
	n_mq_next_tail_ptr = r_mq_next_tail_ptr;
	
`ifdef ENABLE_L1D_SKID
	/* skid: enqueue a fresh request only if it was NOT bypassed-and-accepted this
	 * cycle; advance head only for requests that actually came from the FIFO. */
	if(r_mem_ready & !(w_skid_bypass & mem_req_ack))
	  begin
	     n_mq_tail_ptr = r_mq_tail_ptr + 'd1;
	     n_mq_next_tail_ptr = r_mq_next_tail_ptr + 'd1;
	  end
	if(mem_req_ack & !w_skid_bypass)
	  begin
	     n_mq_head_ptr = r_mq_head_ptr + 'd1;
	  end
`else
	if(r_mem_ready)
	  begin
	     n_mq_tail_ptr = r_mq_tail_ptr + 'd1;
	     n_mq_next_tail_ptr = r_mq_next_tail_ptr + 'd1;
	  end
	if(mem_req_ack)
	  begin
	     n_mq_head_ptr = r_mq_head_ptr + 'd1;
	  end
`endif
	
	t_mem_head = r_mem_q[r_mq_head_ptr[`LG_MQ_ENTRIES-1:0]];
	
	mem_q_empty = (r_mq_head_ptr == r_mq_tail_ptr);
	
	mem_q_full = (r_mq_head_ptr != r_mq_tail_ptr) &&
		     (r_mq_head_ptr[`LG_MQ_ENTRIES-1:0] == r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]);

	mem_q_next_full = (r_mq_head_ptr != r_mq_next_tail_ptr) &&
			  (r_mq_head_ptr[`LG_MQ_ENTRIES-1:0] == r_mq_next_tail_ptr[`LG_MQ_ENTRIES-1:0]);
	
     end // always_comb
   
   always_ff@(posedge clk)
     begin
`ifdef ENABLE_L1D_SKID
	if(r_mem_ready & !(w_skid_bypass & mem_req_ack))
	  begin
	     r_mem_q[r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]] <= t_mem_tail;
	  end
`else
	if(r_mem_ready)
	  begin
	     r_mem_q[r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]] <= t_mem_tail;
	  end
`endif
     end


   
   

   
`ifdef ENABLE_L1D_SKID
   /* bypass the FIFO when it is empty and a fresh AGU'd request is ready this
    * cycle: drive t_mem_tail straight to the L1D (which accepts combinationally
    * and registers into r_req2), saving the enqueue->dequeue cycle. */
   assign w_skid_bypass = (r_mq_head_ptr == r_mq_tail_ptr) & r_mem_ready;
   assign mem_req       = w_skid_bypass ? t_mem_tail : t_mem_head;
   assign mem_req_valid = !mem_q_empty | r_mem_ready;
`else
   assign mem_req = t_mem_head;
   assign mem_req_valid = !mem_q_empty;
`endif
   assign uq_wait = r_uq_wait;
   assign mq_wait = r_mq_wait;
   assign dbg_memop_pc = r_memop_pc[dbg_memop_idx];
   assign fp_uq_wait = r_fp_uq_wait;
   assign br_uq_wait = r_br_uq_wait;
   
   
   always_ff@(posedge clk)
     begin
	r_mq_head_ptr <= reset ? 'd0 : n_mq_head_ptr;
	r_mq_tail_ptr <= reset ? 'd0 : n_mq_tail_ptr;
	r_mq_next_tail_ptr <= reset ? 'd1 : n_mq_next_tail_ptr;
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_prf_inflight <= 'd0;
	     r_fp_prf_inflight <= 'd0;
	  end
	else
	  begin
	     r_prf_inflight <= ds_done ? 'd0 : n_prf_inflight;
	     r_fp_prf_inflight <= ds_done ? 'd0 : n_fp_prf_inflight;
	  end
     end // always_ff@ (posedge clk)

   /* FP register file -- clustered/banked (Henry Wong scheme), like the int PRF.
    * Bank by physical-ptr MSB: bank 0 (fpu-arith results, write port 0) / bank 1
    * (mem-pipe FP results = loads + mtc1, write port 1).  The free-list allocates
    * fp dsts into the bank matching their producing write port (core.sv), so the
    * MSB is meaningful.  4 synchronous read ports: rd0/rd1 = fpu operands (address
    * = combinational FP-UQ head; consumed a cycle later in the FP read stage),
    * rd2/rd3 = mem-pipe reads (mfc1 source / FP store data), aligned with mem_uq /
    * mem_dq exactly as before.  read-before-write on a same-cycle collision is a
    * non-issue: inflight pop-gating never lets a source be read the cycle it is
    * written. */
`ifdef NO_FPU
   assign w_fp_rawA = 'd0;
   assign w_fp_rawB = 'd0;
   assign w_fp_srcC = 'd0;
   assign r_fp_rd_srcB = 'd0;
   assign r_fp_rd_dq = 'd0;
`else
   fp_regfile #(.WIDTH(`FP_WIDTH), .LG_DEPTH(`LG_FP_PRF_ENTRIES))
   fpprf (.clk(clk),
	  .reset(reset),
	  .rdptr0(fp_uq.srcA[`LG_FP_PRF_ENTRIES-1:0]),
	  .rdptr1(fp_uq.srcB[`LG_FP_PRF_ENTRIES-1:0]),
	  .rdptr2(t_picked_mem_uop.srcB[`LG_FP_PRF_ENTRIES-1:0]),
	  .rdptr3(t_sd_src[`LG_FP_PRF_ENTRIES-1:0]),
	  .rdptr4(fp_uq.srcC[`LG_FP_PRF_ENTRIES-1:0]),
	  /* bank0 write port shared by fpu-arith result and single-cycle convert
	   * (mutually exclusive by r_fp_wb_bitvec) */
	  .wrptr0(w_fp_wb0_ptr[`LG_FP_PRF_ENTRIES-1:0]),
	  .wrptr1(mem_rsp_dst_ptr[`LG_FP_PRF_ENTRIES-1:0]),
	  .wen0(w_fdiv_complete | w_fpu_result_valid | (r_cvt_valid & r_cvt_fpd)),
	  .wen1(mem_rsp_dst_valid & mem_rsp_fp_dst),
	  .wr0(w_fp_wb0_data),
	  /* FR=0 lwc1 merge: splice the loaded 32 into the fp_hi half, keep fp_pres. */
	  .wr1(mem_rsp_fp_sgl ? ppc_sgl_to_dbl(mem_rsp_load_data[31:0]) : mem_rsp_load_data),
	  .rd0(w_fp_rawA),
	  .rd1(w_fp_rawB),
	  .rd2(r_fp_rd_srcB),
	  .rd3(r_fp_rd_dq),
	  .rd4(w_fp_srcC)
	  );
`endif

   
   always_comb
     begin
	n_prf_inflight = r_prf_inflight;
	n_fp_prf_inflight = r_fp_prf_inflight;


	if(uq_push && uq_uop.dst_valid)
	  begin
	     n_prf_inflight[uq_uop.dst] = 1'b1;
	  end
	if(uq_push_two && uq_uop_two.dst_valid)
	  begin
	     n_prf_inflight[uq_uop_two.dst] = 1'b1;
	  end
	/* FP dst allocation marks the FP physical reg inflight */
	if(uq_push && uq_uop.fp_dst_valid)
	  n_fp_prf_inflight[uq_uop.dst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;
	if(uq_push_two && uq_uop_two.fp_dst_valid)
	  n_fp_prf_inflight[uq_uop_two.dst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b1;

	if(mem_rsp_dst_valid)
	  begin
	     if(mem_rsp_fp_dst)
	       n_fp_prf_inflight[mem_rsp_dst_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	     else
	       n_prf_inflight[mem_rsp_dst_ptr] = 1'b0;
	  end

	/* the unified divider's FP result clears its FP-dst inflight bit */
	if(w_fdiv_complete)
	  n_fp_prf_inflight[w_fdiv_dst_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	/* FP arithmetic result clears the FP-dst inflight bit */
	if(w_fpu_result_valid)
	  n_fp_prf_inflight[w_fpu_dst_ptr[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	/* single-cycle convert result clears its FP-dst inflight bit */
	if(r_cvt_valid & r_cvt_fpd)
	  n_fp_prf_inflight[r_cvt_dst[`LG_FP_PRF_ENTRIES-1:0]] = 1'b0;
	if(t_iwb)
	  begin
	     n_prf_inflight[t_iwb_dst] = 1'b0;
	  end
	if(w_alu2_wb)
	  begin
	     n_prf_inflight[w_alu2_dst] = 1'b0;
	  end
     end // always_comb

   // =================================================================
   // FP execution pipe (mirrors mipscore: in-order FP UQ -> fpu -> port 2)
   // =================================================================
   localparam N_FP_UQ_ENTRIES   = (1<<`LG_FP_UQ_ENTRIES);

   /* FP issue queue: a normal circular queue, issued strictly in-order (no
    * scheduler) -- exactly like mipscore.  Sources wake on r_fp_prf_inflight;
    * the fpu is fixed-latency so FP completes 1/cycle on its
    * own ROB port (complete_bundle_2) with no shared writeback-bitvec. */
   uop_t r_fp_uq[N_FP_UQ_ENTRIES];
   uop_t fp_uq;
   logic [`LG_FP_UQ_ENTRIES:0] r_fp_uq_head_ptr, n_fp_uq_head_ptr;
   logic [`LG_FP_UQ_ENTRIES:0] r_fp_uq_tail_ptr, n_fp_uq_tail_ptr;
   logic [`LG_FP_UQ_ENTRIES:0] r_fp_uq_next_tail_ptr, n_fp_uq_next_tail_ptr;


   /* fpu outputs */
   wire [63:0] w_fpu_result;
   wire [4:0]  w_fpu_fflags;
   wire        w_fpu_denorm;
   wire        w_fpu_fr;
   /* the completing FP op's result and side table entry, after the PowerPC rules
    * (fp_ppc.vh; see the r_fp_pre table) */
   logic [63:0] t_fp_y;
   logic [`FPF_W-1:0] t_fpf;
   wire [`LG_ROB_ENTRIES-1:0]     w_fpu_rob_ptr;

   /* single-cycle FP convert (fpu_f2i / fpu_i2f) -- shares the bank0 write port +
    * complete_bundle_2 with the multi-cycle fpu, arbitrated by r_fp_wb_bitvec.
    * Latency from pop: convert = 2 (read stage + 1), fpu = FPU_LAT+1; reserve each
    * op's writeback slot at pop, gate the head on the matching slot. */
`ifdef ENABLE_MIPS4
   /* madd/msub/nmadd/nmsub: a mul pass then an add pass in fpu0 -> 2*FPU_LAT+1 from pop.
    * Its add pass re-enters fpu0's head FPU_LAT cycles after its own start, so that
    * start slot is reserved too (r_fp_st_bitvec, same dist conventions: an fpu op
    * popped now starts at dist 1, a madd's add pass at dist FPU_LAT+1). */
   localparam FP_WB_BITS = 2*`FPU_LAT + 2;
   localparam FP_ST_BITS = `FPU_LAT + 2;
   logic [FP_ST_BITS-1:0] r_fp_st_bitvec, n_fp_st_bitvec;
`else
   localparam FP_WB_BITS = `FPU_LAT + 2;
`endif
   logic [FP_WB_BITS-1:0] r_fp_wb_bitvec, n_fp_wb_bitvec;
   wire [63:0] w_f2i_out, w_i2f_out, w_f2f_out;
   wire [4:0]  w_f2i_fflags, w_i2f_fflags, w_f2f_fflags;
   wire        w_f2f_denorm;
   wire        w_f2i_fr;
   logic        r_cvt_fr;
   /* a float -> integer convert in fpu_f2i's second cycle */
   logic        r_f2i_valid, r_f2i_fctiw, r_f2i_fpd;
   logic [`LG_PRF_ENTRIES-1:0] r_f2i_dst;
   logic [`LG_ROB_ENTRIES-1:0] r_f2i_rob;
   logic [`FPF_W-1:0] r_cvt_fcmp_fpf;
   logic [`LG_ROB_ENTRIES-1:0] r_cvt_rob;
   logic [63:0] r_cvt_result;
   logic [4:0]  r_cvt_fflags;
   logic        r_cvt_denorm;   /* CVT.S.D narrow underflow / denorm operand -> E-trap */
   /* head-op (fp_uq) and issue-op (r_fp_iss_uop) convert classification */
   wire w_head_is_cvt = (fp_uq.op == TRUNC_W_S) || (fp_uq.op == TRUNC_W_D) ||
			(fp_uq.op == CVT_S_W)   || (fp_uq.op == CVT_D_W)   ||
			(fp_uq.op == CVT_S_D)   || (fp_uq.op == CVT_D_S)   ||
			(fp_uq.op == CVT_W_S)   || (fp_uq.op == CVT_W_D)   ||
			(fp_uq.op == CVT_L_S)   || (fp_uq.op == CVT_L_D)   ||
			(fp_uq.op == CVT_S_L)   || (fp_uq.op == CVT_D_L);
   wire w_iss_is_f2f  = (r_fp_iss_uop.op == CVT_S_D)   || (r_fp_iss_uop.op == CVT_D_S);
   wire w_iss_is_f2i  = (r_fp_iss_uop.op == TRUNC_W_S) || (r_fp_iss_uop.op == TRUNC_W_D) ||
			(r_fp_iss_uop.op == CVT_W_S)   || (r_fp_iss_uop.op == CVT_W_D)   ||
			(r_fp_iss_uop.op == CVT_L_S)   || (r_fp_iss_uop.op == CVT_L_D);
   wire w_iss_is_i2f  = (r_fp_iss_uop.op == CVT_S_W)   || (r_fp_iss_uop.op == CVT_D_W)   ||
			(r_fp_iss_uop.op == CVT_S_L)   || (r_fp_iss_uop.op == CVT_D_L);
   wire w_iss_is_cvt  = w_iss_is_f2i | w_iss_is_i2f | w_iss_is_f2f;
   /* abs/neg/mov: single-cycle bit-twiddle, ride the same single-cycle path as
    * converts (bank0 writeback, complete at pop+2 via r_fp_wb_bitvec). */
   wire w_head_is_signop = (fp_uq.op == SP_ABS) || (fp_uq.op == DP_ABS) ||
			   (fp_uq.op == SP_NEG) || (fp_uq.op == DP_NEG) ||
			   (fp_uq.op == SP_MOV) || (fp_uq.op == DP_MOV) || (fp_uq.op == PF_NABS);
   wire w_iss_is_signop  = (r_fp_iss_uop.op == SP_ABS) || (r_fp_iss_uop.op == DP_ABS) ||
			   (r_fp_iss_uop.op == SP_NEG) || (r_fp_iss_uop.op == DP_NEG) ||
			   (r_fp_iss_uop.op == SP_MOV) || (r_fp_iss_uop.op == DP_MOV) ||
			   (r_fp_iss_uop.op == PF_NABS);
   /* the FPSCR ops (serializing): single-cycle too */
   wire w_head_is_fpscr = (fp_uq.op == PF_MFFS) || (fp_uq.op == PF_MTFSF) || (fp_uq.op == PF_MTFSFI) ||
			  (fp_uq.op == PF_MTFSB) || (fp_uq.op == PF_MCRFS);
   wire w_iss_is_fpscr = (r_fp_iss_uop.op == PF_MFFS) || (r_fp_iss_uop.op == PF_MTFSF) ||
			 (r_fp_iss_uop.op == PF_MTFSFI) || (r_fp_iss_uop.op == PF_MTFSB) ||
			 (r_fp_iss_uop.op == PF_MCRFS);
   /* somerset: fctiw[z], fsel and frsqrte are single-cycle too; frsp runs on the
    * fma (fpu.sv: frB * 1.0, single); fdiv, fsqrt and fres run on the divider */
   wire w_head_is_pfsc = (fp_uq.op == PF_FCTIW) || (fp_uq.op == PF_FSEL) ||
			 (fp_uq.op == PF_FCMP) || (fp_uq.op == PF_RSQE);
   wire w_iss_is_pfsc = (r_fp_iss_uop.op == PF_FCTIW) ||
			(r_fp_iss_uop.op == PF_FSEL) || (r_fp_iss_uop.op == PF_FCMP) ||
			(r_fp_iss_uop.op == PF_RSQE);
   wire w_head_is_pds = (fp_uq.op == PF_DIV) || (fp_uq.op == PF_SQRT) || (fp_uq.op == PF_RES);
   wire w_iss_is_pds = (r_fp_iss_uop.op == PF_DIV) || (r_fp_iss_uop.op == PF_SQRT) ||
		       (r_fp_iss_uop.op == PF_RES);
   /* float -> integer takes one more cycle than the other single-cycle ops
    * (fpu_f2i's stage register; r_f2i_*) */
   wire w_head_is_f2i = (fp_uq.op == TRUNC_W_S) || (fp_uq.op == TRUNC_W_D) ||
			(fp_uq.op == CVT_W_S)   || (fp_uq.op == CVT_W_D)   ||
			(fp_uq.op == CVT_L_S)   || (fp_uq.op == CVT_L_D)   || (fp_uq.op == PF_FCTIW);
   /* convert and signop are single-cycle (bitvec dist 2, fpu bypassed) */
   wire w_head_is_sc = w_head_is_cvt | w_head_is_signop | w_head_is_fpscr | w_head_is_pfsc;
`ifdef ENABLE_MIPS4
   /* recip/rsqrt run on the divider too (uni_divider: 1.0 / fs, and its two-pass rsqrt) */
   wire w_head_is_ds = (fp_uq.op == SP_DIV) || (fp_uq.op == DP_DIV) ||
		       (fp_uq.op == SP_SQRT) || (fp_uq.op == DP_SQRT) ||
		       (fp_uq.op == SP_RECIP) || (fp_uq.op == DP_RECIP) ||
		       (fp_uq.op == SP_RSQRT) || (fp_uq.op == DP_RSQRT) || w_head_is_pds;
   wire w_iss_is_ds  = (r_fp_iss_uop.op == SP_DIV) || (r_fp_iss_uop.op == DP_DIV) ||
		       (r_fp_iss_uop.op == SP_SQRT) || (r_fp_iss_uop.op == DP_SQRT) ||
		       (r_fp_iss_uop.op == SP_RECIP) || (r_fp_iss_uop.op == DP_RECIP) ||
		       (r_fp_iss_uop.op == SP_RSQRT) || (r_fp_iss_uop.op == DP_RSQRT) || w_iss_is_pds;
   wire w_head_is_madd = (fp_uq.op == SP_MADD) || (fp_uq.op == DP_MADD) ||
			 (fp_uq.op == SP_MSUB) || (fp_uq.op == DP_MSUB) ||
			 (fp_uq.op == SP_NMADD) || (fp_uq.op == DP_NMADD) ||
			 (fp_uq.op == SP_NMSUB) || (fp_uq.op == DP_NMSUB);
`else
   wire w_head_is_ds = (fp_uq.op == SP_DIV) || (fp_uq.op == DP_DIV) ||
		       (fp_uq.op == SP_SQRT) || (fp_uq.op == DP_SQRT) || w_head_is_pds;
   wire w_iss_is_ds  = (r_fp_iss_uop.op == SP_DIV) || (r_fp_iss_uop.op == DP_DIV) ||
		       (r_fp_iss_uop.op == SP_SQRT) || (r_fp_iss_uop.op == DP_SQRT) || w_iss_is_pds;
   wire w_head_is_madd = 1'b0;
`endif
   /* writeback distance from pop: float -> integer 3, the other single-cycle ops 2, fpu FPU_LAT+1, madd 2*FPU_LAT+1 */
   localparam LG_FP_WB = $clog2(FP_WB_BITS);
   wire [LG_FP_WB-1:0] w_head_wb_dist = w_head_is_f2i ? LG_FP_WB'(3) : w_head_is_sc ? LG_FP_WB'(2) :
				       w_head_is_madd ? LG_FP_WB'(2*`FPU_LAT+1) : LG_FP_WB'(`FPU_LAT+1);
   wire w_iss_is_sc  = w_iss_is_cvt  | w_iss_is_signop | w_iss_is_fpscr | w_iss_is_pfsc;
   /* abs.* clears the sign, neg.* flips it, mov.* copies; single zero-extends low 32 */
   wire w_signop_dbl = (r_fp_iss_uop.op == DP_ABS) || (r_fp_iss_uop.op == DP_NEG) || (r_fp_iss_uop.op == DP_MOV) ||
		       (r_fp_iss_uop.op == PF_NABS);
   wire w_signop_abs = (r_fp_iss_uop.op == SP_ABS) || (r_fp_iss_uop.op == DP_ABS);
   wire w_signop_neg = (r_fp_iss_uop.op == SP_NEG) || (r_fp_iss_uop.op == DP_NEG);
   wire [63:0] w_signop_out = w_signop_dbl ?
       ((r_fp_iss_uop.op == PF_NABS) ? {1'b1, w_fp_srcA[62:0]} :
	w_signop_abs ? {1'b0,           w_fp_srcA[62:0]} :
        w_signop_neg ? {~w_fp_srcA[63], w_fp_srcA[62:0]} : w_fp_srcA) :
       {32'd0, (w_signop_abs ? {1'b0,           w_fp_srcA[30:0]} :
                w_signop_neg ? {~w_fp_srcA[31], w_fp_srcA[30:0]} : w_fp_srcA[31:0])};

   logic t_fpu_srcA_rdy, t_fpu_srcB_rdy, t_fpu_srcs_rdy;
   /* registered FP read/issue stage: the cycle after a head pops, the fp_regfile
    * presents its operands (w_fp_srcA/B) and these carry the issued uop's metadata,
    * so the fpu sees registered operands + metadata together (synchronous RF read
    * costs +1 FP issue latency; inflight gating keeps it correct, no bypass). */
   uop_t       r_fp_iss_uop;
   logic       r_fp_iss_valid;

   /* SPARC FP registers are 64-bit pairs (decode_sparc.sv fidx): d[2k] is the
    * whole pair, f[2k] its high word, f[2k+1] its low word.  An operand's part
    * (decode's fsel, jmp_imm[2:1] for srcA, [4:3] for srcB) is picked here; a
    * single goes to the units low-justified, as they expect. */
   function automatic logic [63:0] fp_part(input logic [63:0] pair, input logic [1:0] sel);
      begin
	 fp_part = (sel == 2'd1) ? {32'd0, pair[31:0]} :
		   (sel == 2'd2) ? {32'd0, pair[63:32]} : pair;
      end
   endfunction // fp_part
   assign w_fp_srcA = fp_part(w_fp_rawA, r_fp_iss_uop.jmp_imm[2:1]);
   assign w_fp_srcB = fp_part(w_fp_rawB, r_fp_iss_uop.jmp_imm[4:3]);

   /* A single destination writes half its pair: at issue, keep the other half of
    * the old pair (srcC) by the destination register; the bank0 writeback (fpu,
    * divider or the single-cycle path, any latency) merges the result into it. */
   logic [N_INT_PRF_ENTRIES-1:0] r_fp_mrg_v;
   logic [N_INT_PRF_ENTRIES-1:0] r_fp_mrg_hi;
   logic [31:0] 	     r_fp_mrg_keep[N_INT_PRF_ENTRIES-1:0];
   always_ff@(posedge clk)
     begin
	if(r_fp_iss_valid)
	  begin
	     r_fp_mrg_v[r_fp_iss_uop.dst] <= r_fp_iss_uop.jmp_imm[5];
	     r_fp_mrg_hi[r_fp_iss_uop.dst] <= r_fp_iss_uop.jmp_imm[0];
	     r_fp_mrg_keep[r_fp_iss_uop.dst] <= r_fp_iss_uop.jmp_imm[0] ? w_fp_srcC[31:0] : w_fp_srcC[63:32];
	  end
     end // always_ff@ (posedge clk)
   wire [`LG_PRF_ENTRIES-1:0] w_fp_wb0_ptr = w_fdiv_complete ? w_fdiv_dst_ptr : w_fpu_result_valid ? w_fpu_dst_ptr : r_cvt_dst;
   wire [63:0] w_fp_wb0_res = t_fp_y;
   assign w_fp_wb0_data = !r_fp_mrg_v[w_fp_wb0_ptr] ? w_fp_wb0_res :
			       r_fp_mrg_hi[w_fp_wb0_ptr] ? {w_fp_wb0_res[31:0], r_fp_mrg_keep[w_fp_wb0_ptr]} :
			       {r_fp_mrg_keep[w_fp_wb0_ptr], w_fp_wb0_res[31:0]};

   // ---- FP UQ pointers / full-empty / push-pop bookkeeping ----
   always_comb
     begin
	n_fp_uq_head_ptr = r_fp_uq_head_ptr;
	n_fp_uq_tail_ptr = r_fp_uq_tail_ptr;
	n_fp_uq_next_tail_ptr = r_fp_uq_next_tail_ptr;
	t_fp_uq_empty = (r_fp_uq_head_ptr == r_fp_uq_tail_ptr);
	t_fp_uq_full = (r_fp_uq_head_ptr != r_fp_uq_tail_ptr) &&
		       (r_fp_uq_head_ptr[`LG_FP_UQ_ENTRIES-1:0] == r_fp_uq_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]);
	t_fp_uq_next_full = (r_fp_uq_head_ptr != r_fp_uq_next_tail_ptr) &&
			    (r_fp_uq_head_ptr[`LG_FP_UQ_ENTRIES-1:0] == r_fp_uq_next_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]);
	fp_uq = r_fp_uq[r_fp_uq_head_ptr[`LG_FP_UQ_ENTRIES-1:0]];

`ifdef NO_FPU
	/* no FPU: PSR.EF is hard 0, so decode never produces an FP uop */
	t_push_two_fp = 1'b0;
	t_push_one_fp = 1'b0;
`else
	t_push_two_fp = uq_push && uq_push_two && uq_uop.is_fp && uq_uop_two.is_fp;
	t_push_one_fp = ((uq_push && uq_uop.is_fp) || (uq_push_two && uq_uop_two.is_fp)) && !t_push_two_fp;
`endif

	if(t_push_two_fp)
	  begin
	     n_fp_uq_tail_ptr = r_fp_uq_tail_ptr + 'd2;
	     n_fp_uq_next_tail_ptr = r_fp_uq_next_tail_ptr + 'd2;
	  end
	else if((uq_push_two && uq_uop_two.is_fp) || (uq_push && uq_uop.is_fp))
	  begin
	     n_fp_uq_tail_ptr = r_fp_uq_tail_ptr + 'd1;
	     n_fp_uq_next_tail_ptr = r_fp_uq_next_tail_ptr + 'd1;
	  end
	if(t_pop_fp_uq)
	  n_fp_uq_head_ptr = r_fp_uq_head_ptr + 'd1;
     end

   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_fp_uq_head_ptr <= 'd0;
	     r_fp_uq_tail_ptr <= 'd0;
	     r_fp_uq_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_fp_uq_head_ptr <= n_fp_uq_head_ptr;
	     r_fp_uq_tail_ptr <= n_fp_uq_tail_ptr;
	     r_fp_uq_next_tail_ptr <= n_fp_uq_next_tail_ptr;
	  end
     end
   always_ff@(posedge clk)
     begin
	if(t_push_two_fp)
	  begin
	     r_fp_uq[r_fp_uq_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]] <= uq_uop;
	     r_fp_uq[r_fp_uq_next_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]] <= uq_uop_two;
	  end
	else if(t_push_one_fp)
	  r_fp_uq[r_fp_uq_tail_ptr[`LG_FP_UQ_ENTRIES-1:0]] <= uq_uop.is_fp ? uq_uop : uq_uop_two;
     end

   // ---- in-order issue: wake on source inflight bits, pop when ready ----
   always_comb
     begin
	t_fpu_srcA_rdy = fp_uq.fp_srcA_valid ? !r_fp_prf_inflight[fp_uq.srcA[`LG_FP_PRF_ENTRIES-1:0]] : 1'b1;
	t_fpu_srcB_rdy = fp_uq.fp_srcB_valid ? !r_fp_prf_inflight[fp_uq.srcB[`LG_FP_PRF_ENTRIES-1:0]] : 1'b1;
	t_fpu_srcs_rdy = t_fpu_srcA_rdy && t_fpu_srcB_rdy;
	/* a single destination's old pair (and madd's fr) */
	if(fp_uq.fp_srcC_valid && r_fp_prf_inflight[fp_uq.srcC[`LG_FP_PRF_ENTRIES-1:0]])
	  begin
	     t_fpu_srcs_rdy = 1'b0;
	  end
`ifdef ENABLE_MIPS4
	/* movz/movn.fmt: GPR rt (srcC) must be written, so its zero flag is valid */
	if(fp_uq.srcC_valid && r_prf_inflight[fp_uq.srcC])
	  begin
	     t_fpu_srcs_rdy = 1'b0;
	  end
`endif
	/* writeback slot for the head op (convert=2, fpu arith/compare=FPU_LAT+1 from pop)
	 * must be free, else stall a cycle (mixed-latency shared FP writeback port). */
	/* div.s/div.d/sqrt.s/sqrt.d run on the unified divider (d0), not fpu0.
	 * Variable latency, one op in flight, shared with the INTEGER divides: the
	 * head pops only when d0 is free (w_fdiv_ready), starts from the issue stage
	 * the next cycle, and drains into the FP writeback port / complete_bundle_2
	 * in the first cycle neither fpu0 nor the convert path is using them -- so it
	 * takes no r_fp_wb_bitvec reservation. */
	t_pop_fp_uq = !t_fp_uq_empty && !t_flash_clear && t_fpu_srcs_rdy &&
		      (w_head_is_ds ? (w_fdiv_ready & (r_div_turn == DIV_TURN_FP))
				    : !r_fp_wb_bitvec[w_head_wb_dist]);
`ifdef ENABLE_MIPS4
	/* an fpu op (not convert/signop/cmov, not divider) starts fpu0 next cycle: not in
	 * the slot a madd's add pass has reserved */
	if(!w_head_is_sc && !w_head_is_ds && r_fp_st_bitvec[1])
	  begin
	     t_pop_fp_uq = 1'b0;
	  end
`endif
	t_fdiv_pop     = t_pop_fp_uq & w_head_is_ds;
	t_fdiv_start   = r_fp_iss_valid & w_iss_is_ds;
	t_fdiv_wb_used = w_fpu_result_valid | w_fpu_cmp_valid | r_cvt_valid;
     end

   /* divider turn (see r_div_turn): the side holding it keeps it while it has a srcs-ready
    * divide that has not started; it passes to the other side once that side wants the
    * divider and the holder either just started one or has none ready.  Requests are
    * READINESS, not presence: an int divide waiting on an FP divide's result (via an FP
    * store and load) must not hold the turn.  A collision costs the loser about a cycle;
    * an uncontended divide keeps the turn from its side's last divide, or gets it the next
    * cycle. */
   logic t_fp_div_req;
   always_comb
     begin
	t_fp_div_req = !t_fp_uq_empty && !t_flash_clear && t_fpu_srcs_rdy && w_head_is_ds;
	n_div_turn = r_div_turn;
	if(r_div_turn == DIV_TURN_INT)
	  begin
	     if(t_fp_div_req && (t_div_start_next || (t_alu_div_req == 'd0)))
	       begin
		  n_div_turn = DIV_TURN_FP;
	       end
	  end
	else
	  begin
	     if((t_alu_div_req != 'd0) && (t_fdiv_pop || !t_fp_div_req))
	       begin
		  n_div_turn = DIV_TURN_INT;
	       end
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	r_div_turn <= reset ? DIV_TURN_INT : n_div_turn;
     end // always_ff

   /* FP writeback reservation: shift down each cycle; on pop, reserve dist-1 (next-cycle
    * frame). gate above reads [dist]. arith/compare fpu dist=FPU_LAT+1, convert dist=2. */
   always_comb
     begin
	integer i;
	for(i = 0; i < FP_WB_BITS-1; i = i + 1)
	  n_fp_wb_bitvec[i] = r_fp_wb_bitvec[i+1];
	n_fp_wb_bitvec[FP_WB_BITS-1] = 1'b0;
	if(t_pop_fp_uq)
	  n_fp_wb_bitvec[w_head_wb_dist - LG_FP_WB'(1)] = 1'b1;
     end
`ifdef ENABLE_MIPS4
   always_comb
     begin
	integer i;
	for(i = 0; i < FP_ST_BITS-1; i = i + 1)
	  begin
	     n_fp_st_bitvec[i] = r_fp_st_bitvec[i+1];
	  end
	n_fp_st_bitvec[FP_ST_BITS-1] = 1'b0;
	if(t_pop_fp_uq && w_head_is_madd)
	  begin
	     n_fp_st_bitvec[`FPU_LAT] = 1'b1;
	  end
     end
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fp_st_bitvec <= 'd0;
	  end
	else
	  begin
	     r_fp_st_bitvec <= n_fp_st_bitvec;
	  end
     end
`endif
   always_ff@(posedge clk)
     begin
	/* NOT flushed on t_flash_clear: an FP op already in the pipeline (popped from
	 * fp_uq) must run to completion so it clears its r_rob_inflight bit -- otherwise
	 * EXCEPTION_DRAIN (which waits for r_rob_inflight==0 with flash_clear held high
	 * the whole drain) deadlocks.  Matches mipscore (fq_wait drops the *waiting* ops;
	 * the in-flight pipe drains naturally).  fpu0's internal pipe likewise only resets. */
	if(reset)
	  r_fp_wb_bitvec <= 'd0;
	else
	  r_fp_wb_bitvec <= n_fp_wb_bitvec;
     end

   /* FP read/issue stage register: aligns with the fp_regfile rd0/rd1 latency.
    * NOT flushed on t_flash_clear -- a just-popped op must reach fpu0 and complete
    * so its r_rob_inflight clears (see r_fp_wb_bitvec note).  t_pop_fp_uq is gated by
    * !t_flash_clear, so no NEW op enters; this only lets the one caught op proceed. */
   always_ff@(posedge clk)
     begin
	if(reset)
	  r_fp_iss_valid <= 1'b0;
	else
	  r_fp_iss_valid <= t_pop_fp_uq;
     end
   always_ff@(posedge clk)
     begin
	r_fp_iss_uop <= fp_uq;
     end

`ifdef NO_FPU
   assign w_fpu_result_valid = 1'b0;
   assign w_fpu_cmp_valid = 1'b0;
   assign w_fpu_result = 'd0;
   assign w_fpu_fflags = 'd0;
   assign w_fpu_denorm = 1'b0;
   assign w_fpu_fr = 1'b0;
   assign w_fpu_rob_ptr = 'd0;
   assign w_fpu_dst_ptr = 'd0;
`else
   fpu #(.LG_PRF_WIDTH(`LG_PRF_ENTRIES),
	 .LG_ROB_WIDTH(`LG_ROB_ENTRIES),
	 .LG_FCR_WIDTH(1),   /* no FP condition-code rename: the fcr ports are unused */
	 .FPU_LAT(`FPU_LAT))
   fpu0(
	.clk(clk),
	.reset(reset),
	.pc(64'(r_fp_iss_uop.pc)),
	.opcode(r_fp_iss_uop.op),
	.start(r_fp_iss_valid & ~w_iss_is_sc & ~w_iss_is_ds),   /* converts + sign-ops bypass the fpu (single-cycle path); div/sqrt -> d0 */
	.src_a(w_fp_srcA),
	.src_b(w_fp_srcB),
	.src_c(w_fp_srcC),          /* the multiply-adds' frB */
	.src_fcr(8'd0),
	.rm(w_fsr_rd),   /* FCSR.RM */
	.ns(w_fsr_ns),
	.sgl(r_fp_iss_uop.ppc[`PPC_FSGL]),
	.rob_ptr_in(r_fp_iss_uop.rob_ptr),
	.dst_ptr_in(r_fp_iss_uop.dst),
	.fcr_ptr_in(1'b0),
	.fcr_sel(r_fp_iss_uop.imm[2:0]),
	.cmp_cond(r_fp_iss_uop.imm[6:3]),   /* C.cond predicate */
	.val(w_fpu_result_valid),
	.cmp_val(w_fpu_cmp_valid),
	.y(w_fpu_result),
	.fflags(w_fpu_fflags),
	.fr(w_fpu_fr),
	.denorm(w_fpu_denorm),
	.rob_ptr_out(w_fpu_rob_ptr),
	.dst_ptr_out(w_fpu_dst_ptr),
	.fcr_ptr_out()
	);
`endif

   /* single-cycle FP convert: combinational on the issue-stage operand (w_fp_srcA),
    * result registered one cycle -> writes bank0 / completes at pop+2.  TRUNC.W = RZ;
    * CVT.S.W/CVT.D.W use FCSR.RM.  fmt: source-double for f2i, dest-double for i2f. */
   /* TRUNC.W -> RZ; ROUND/CEIL/FLOOR.W -> fixed rm in imm[1:0]; CVT.W -> FCSR.RM
    * (imm[2]).  fmt = source-double (TRUNC_W_D / CVT_W_D). */
   wire w_f2i_src_d = (r_fp_iss_uop.op == TRUNC_W_D) || (r_fp_iss_uop.op == CVT_W_D) ||
		      (r_fp_iss_uop.op == CVT_L_D);
   wire w_f2i_dst_l = (r_fp_iss_uop.op == CVT_L_S) || (r_fp_iss_uop.op == CVT_L_D);
   wire [1:0] w_f2i_rm = ((r_fp_iss_uop.op == TRUNC_W_S) || (r_fp_iss_uop.op == TRUNC_W_D)) ? 2'b01
			 : (r_fp_iss_uop.op == PF_FCTIW) ? (r_fp_iss_uop.imm[0] ? 2'b01 : w_fsr_rd)
			 : r_fp_iss_uop.imm[2] ? w_fsr_rd
			 : r_fp_iss_uop.imm[1:0];
   fpu_f2i f2i0(.clk(clk),
		.in(w_fp_srcA),
		.fmt(w_f2i_src_d | (r_fp_iss_uop.op == PF_FCTIW)),
		.dst_long(w_f2i_dst_l),
		.rm(w_f2i_rm),
		.out(w_f2i_out), .fflags(w_f2i_fflags), .fr(w_f2i_fr));
   fpu_i2f i2f0(.in(w_fp_srcA),
		.src_long((r_fp_iss_uop.op == CVT_S_L) || (r_fp_iss_uop.op == CVT_D_L)),
		.fmt((r_fp_iss_uop.op == CVT_D_W) || (r_fp_iss_uop.op == CVT_D_L)),
		.rm(w_fsr_rd),
		.out(w_i2f_out), .fflags(w_i2f_fflags));
   /* FP<->FP convert: CVT.D.S widens (to_double=1, exact); CVT.S.D narrows (rounds
    * per FCSR.RM, E-trap via denorm on underflow / denorm operand). */
   fpu_f2f f2f0(.in(w_fp_srcA),
		.to_double(r_fp_iss_uop.op == CVT_D_S),
		.rm(w_fsr_rd),
		.ns(w_fsr_ns),
		.out(w_f2f_out), .denorm(w_f2f_denorm), .fflags(w_f2f_fflags), .fr());
   wire w_iss_f2i2 = w_iss_is_f2i | (r_fp_iss_uop.op == PF_FCTIW);
   /* fsel: frA >= 0 (-0 too; a NaN is not) picks frC */
   wire w_fsel_ge0 = !ppc_is_nan(w_fp_srcA) && (!w_fp_srcA[63] || ppc_is_zero(w_fp_srcA));
   always_ff@(posedge clk)
     begin
	/* NOT flushed on t_flash_clear: the single-cycle convert in flight must complete
	 * so its r_rob_inflight clears (see r_fp_wb_bitvec note). */
	if(reset)
	  begin
	     r_cvt_valid <= 1'b0;
	     r_cvt_fcmp <= 1'b0;
	     r_f2i_valid <= 1'b0;
	  end
	else
	  begin
	     /* (r_fp_wb_bitvec gives the two their own cycles) */
	     r_cvt_valid <= r_f2i_valid | (r_fp_iss_valid & w_iss_is_sc & ~w_iss_f2i2);
	     r_f2i_valid <= r_fp_iss_valid & w_iss_f2i2;
	     r_cvt_fcmp <= r_fp_iss_valid & (r_fp_iss_uop.op == PF_FCMP);
	  end
     end
   always_ff@(posedge clk)
     begin
	r_f2i_fctiw <= (r_fp_iss_uop.op == PF_FCTIW);
	r_f2i_dst <= r_fp_iss_uop.dst;
	r_f2i_rob <= r_fp_iss_uop.rob_ptr;
	r_f2i_fpd <= r_fp_iss_uop.fp_dst_valid;
     end // always_ff
   always_ff@(posedge clk)
     begin
	r_cvt_result <= r_f2i_valid ? (r_f2i_fctiw ? {32'hfff80000, w_f2i_out[31:0]} : w_f2i_out) :
			(r_fp_iss_uop.op == PF_MFFS) ? {32'hfff80000, r_fcsr} :
			(r_fp_iss_uop.op == PF_FSEL) ? (w_fsel_ge0 ? w_fp_srcC : w_fp_srcB) :
			(r_fp_iss_uop.op == PF_RSQE) ? ppc_rsqrte(w_fp_srcA) :
			w_iss_is_signop ? w_signop_out :
			w_iss_is_f2f    ? w_f2f_out : w_i2f_out;
	/* frsqrte: a zero divides by zero (ZX); never inexact (FR, FI clear) */
	r_cvt_fflags <= r_f2i_valid ? w_f2i_fflags :
			(w_iss_is_signop | w_iss_is_fpscr | (r_fp_iss_uop.op == PF_FSEL)) ? 5'd0 :
			(r_fp_iss_uop.op == PF_RSQE) ? {1'b0, ppc_is_zero(w_fp_srcA), 3'd0} :
			w_iss_is_f2f ? w_f2f_fflags : w_i2f_fflags;
	r_cvt_fr <= r_f2i_valid & w_f2i_fr;
	r_cvt_cc <= w_fcmp[`FPF_W+3:`FPF_W];
	r_cvt_fcmp_fpf <= w_fcmp[`FPF_W-1:0];
	r_cvt_icc_dst <= r_fp_iss_uop.icc_dst;
	r_cvt_denorm <= (w_iss_is_f2f & ~r_f2i_valid) ? w_f2f_denorm : 1'b0;
	r_cvt_dst    <= r_f2i_valid ? r_f2i_dst : r_fp_iss_uop.dst;
	r_cvt_rob    <= r_f2i_valid ? r_f2i_rob : r_fp_iss_uop.rob_ptr;
	r_cvt_fpd    <= r_f2i_valid ? r_f2i_fpd : r_fp_iss_uop.fp_dst_valid;
     end

   /* ---- the FPSCR ops (fp_iss.cc / interpret.cc exec_fp), and any serializing
    * FP op's record form: alone in the machine, in the issue stage they write
    * the committed FPSCR (t_fpscr_*) and CR field (t_cf_*) in place ---- */
   wire [31:0] w_mtfsf_m;
   generate
      for(genvar k = 0; k < 8; k = k + 1)
	begin : mtfsf_mask
	   assign w_mtfsf_m[31-4*k:28-4*k] = {4{r_fp_iss_uop.imm[7-k]}};
	end
   endgenerate
   wire [4:0]  w_fpscr_sh_fi = 5'd28 - {r_fp_iss_uop.imm[6:4], 2'b00};   /* mtfsfi's field */
   wire [4:0]  w_fpscr_sh_cr = 5'd28 - {r_fp_iss_uop.imm[5:3], 2'b00};   /* mcrfs's source field */
   wire [31:0] w_mtfsb_m = 32'h80000000 >> r_fp_iss_uop.imm[4:0];
   /* mtfsb: FEX, VX and the reserved bit 20 are not set or cleared directly */
   wire        w_mtfsb_ok = (r_fp_iss_uop.imm[4:0] != 5'd1) && (r_fp_iss_uop.imm[4:0] != 5'd2) &&
			    (r_fp_iss_uop.imm[4:0] != 5'd20);
   wire [3:0]  w_mcrfs_v = 4'(r_fcsr >> w_fpscr_sh_cr);
   /* fcmp: {the CR field, its side table entry}; VE is the committed one (only
    * a serializing op changes it) */
   assign w_fcmp = ppc_fcmp(w_fp_srcA, w_fp_srcB, r_fp_iss_uop.imm[0], r_fcsr[7]);
   always_comb
     begin
	t_fpscr_we = 1'b0;
	t_fpscr_new = r_fcsr;
	if(r_fp_iss_valid)
	  begin
	     case(r_fp_iss_uop.op)
	       PF_MTFSF:
		 begin
		    t_fpscr_we = 1'b1;
		    t_fpscr_new = fpscr_summary(((r_fcsr & ~w_mtfsf_m) | (w_fp_srcA[31:0] & w_mtfsf_m)) & ~FPSCR_RSVD);
		 end
	       PF_MTFSFI:
		 begin
		    t_fpscr_we = 1'b1;
		    t_fpscr_new = fpscr_summary(((r_fcsr & ~(32'hf << w_fpscr_sh_fi)) |
						 ({28'd0, r_fp_iss_uop.imm[3:0]} << w_fpscr_sh_fi)) & ~FPSCR_RSVD);
		 end
	       PF_MTFSB:
		 begin
		    t_fpscr_we = 1'b1;
		    if(w_mtfsb_ok)
		      begin
			 if(r_fp_iss_uop.imm[5])
			   begin
			      t_fpscr_new = r_fcsr | w_mtfsb_m;
			      if(|(w_mtfsb_m & FPSCR_EXC_ALL & ~r_fcsr))
				begin
				   t_fpscr_new[31] = 1'b1;
				end
			   end
			 else
			   begin
			      t_fpscr_new = r_fcsr & ~w_mtfsb_m;
			   end
		      end
		    t_fpscr_new = fpscr_summary(t_fpscr_new);
		 end
	       PF_MCRFS:
		 begin
		    t_fpscr_we = 1'b1;
		    t_fpscr_new = fpscr_summary(r_fcsr & ~((32'hf << w_fpscr_sh_cr) & (FPSCR_EXC_ALL | 32'h80000000)));
		 end
	       default:
		 begin
		 end
	     endcase // case (r_fp_iss_uop.op)
	  end
     end // always_comb

   /* FP exception: the single FP completion this cycle (fpu OR convert -- bitvec
    * mutually-exclusive) carries {denorm, fflags}.  An op FAULTS (R4000 FPE,
    * ExcCode 15) iff denorm (Unimplemented E, always) OR an enabled IEEE flag
    * (fflags & FCSR.Enable[11:7]).  Routed via complete_bundle_2.faulted -> the
    * ROB is_fpe bit -> ARCH_FAULT.  (convert raises no denorm.) */
   wire [4:0] w_fp_cmpl_fflags = w_fdiv_complete ? w_fdiv_fflags : (w_fpu_result_valid | w_fpu_cmp_valid) ? w_fpu_fflags : r_cvt_fflags;
   wire       w_fp_cmpl_denorm = w_fdiv_complete ? w_fdiv_denorm : (w_fpu_result_valid | w_fpu_cmp_valid) ? w_fpu_denorm : r_cvt_denorm;

   /* ---- somerset: the PowerPC rules around the units (fp_ppc.vh) ----
    * In the issue stage each FP op's pre-unit decision (a NaN operand or an
    * invalid operation makes the result) goes into a ROB-indexed table, with what
    * kind of FPSCR effect the op has; the completion, from whichever unit, reads
    * it back by its ROB pointer, overrides the unit's result if the decision was
    * made, and assembles the side table entry (rob.vh FPF_*). */
   localparam logic [1:0] PFK_NONE  = 2'd0;   /* no FPSCR effect (moves, fsel, FPSCR ops) */
   localparam logic [1:0] PFK_ARITH = 2'd1;
   localparam logic [1:0] PFK_FCTIW = 2'd2;
   localparam logic [1:0] PFK_FCMP  = 2'd3;
   logic [76:0] r_fp_pre[N_ROB_ENTRIES-1:0];
   logic [1:0] 	r_fp_kind[N_ROB_ENTRIES-1:0];
   logic 	r_fp_psgl[N_ROB_ENTRIES-1:0];
   logic 	r_fp_prc[N_ROB_ENTRIES-1:0];   /* a record form whose CR1 waits for the result */
   wire [2:0] 	w_iss_cls = (r_fp_iss_uop.op == PF_ADD) ? PPC_CLS_ADD :
			    (r_fp_iss_uop.op == PF_SUB) ? PPC_CLS_SUB :
			    (r_fp_iss_uop.op == PF_MUL) ? PPC_CLS_MUL :
			    (r_fp_iss_uop.op == PF_DIV) ? PPC_CLS_DIV :
			    ((r_fp_iss_uop.op == PF_SQRT) || (r_fp_iss_uop.op == PF_RSQE)) ? PPC_CLS_SQRT :
			    ((r_fp_iss_uop.op == PF_MADD) || (r_fp_iss_uop.op == PF_NMADD)) ? PPC_CLS_FMA :
			    ((r_fp_iss_uop.op == PF_MSUB) || (r_fp_iss_uop.op == PF_NMSUB)) ? PPC_CLS_FMS :
			    PPC_CLS_UN;
   wire 	w_iss_fma = (r_fp_iss_uop.op == PF_MADD) || (r_fp_iss_uop.op == PF_MSUB) ||
			    (r_fp_iss_uop.op == PF_NMADD) || (r_fp_iss_uop.op == PF_NMSUB);
   wire 	w_iss_arith = (r_fp_iss_uop.op == PF_ADD) || (r_fp_iss_uop.op == PF_SUB) ||
			      (r_fp_iss_uop.op == PF_MUL) || w_iss_fma || w_iss_is_pds ||
			      (r_fp_iss_uop.op == PF_FRSP) || (r_fp_iss_uop.op == PF_RSQE);
   wire [1:0] 	w_iss_kind = w_iss_arith ? PFK_ARITH : (r_fp_iss_uop.op == PF_FCTIW) ? PFK_FCTIW :
			     (r_fp_iss_uop.op == PF_FCMP) ? PFK_FCMP : PFK_NONE;
   always_ff@(posedge clk)
     begin
	if(r_fp_iss_valid)
	  begin
	     r_fp_pre[r_fp_iss_uop.rob_ptr] <= ppc_fp_pre(w_iss_cls, r_fp_iss_uop.ppc[`PPC_FSGL], w_fp_srcA, w_fp_srcB,
								      w_fp_srcC);
	     r_fp_kind[r_fp_iss_uop.rob_ptr] <= w_iss_kind;
	     r_fp_psgl[r_fp_iss_uop.rob_ptr] <= r_fp_iss_uop.ppc[`PPC_FSGL];
	     r_fp_prc[r_fp_iss_uop.rob_ptr] <= r_fp_iss_uop.ppc[`PPC_RC] && (w_iss_kind != PFK_NONE);
	  end
     end // always_ff@ (posedge clk)
   wire [`LG_ROB_ENTRIES-1:0] w_fp_cmpl_rob = w_fdiv_complete ? w_fdiv_rob_ptr :
					      (w_fpu_result_valid || w_fpu_cmp_valid) ? w_fpu_rob_ptr : r_cvt_rob;
   wire [76:0] w_fpc_pre = r_fp_pre[w_fp_cmpl_rob];
   wire [1:0]  w_fpc_kind = r_fp_kind[w_fp_cmpl_rob];
   wire        w_fpc_sgl = r_fp_psgl[w_fp_cmpl_rob];
   wire        w_fpc_rc = r_fp_prc[w_fp_cmpl_rob];
   wire [63:0] w_fp_cmpl_raw = w_fdiv_complete ? w_fdiv_y : (w_fpu_result_valid || w_fpu_cmp_valid) ? w_fpu_result : r_cvt_result;
   wire        w_fp_cmpl_fr = w_fdiv_complete ? w_fdiv_fr : (w_fpu_result_valid || w_fpu_cmp_valid) ? w_fpu_fr : r_cvt_fr;
   always_comb
     begin
	t_fp_y = w_fp_cmpl_raw;
	t_fpf = '0;
	t_fpf[`FPF_UNIMPL] = w_fp_cmpl_denorm;
	case(w_fpc_kind)
	  PFK_ARITH:
	    begin
	       if(w_fpc_pre[76])
		 begin
		    t_fp_y = w_fpc_pre[63:0];
		 end
	       t_fpf = ppc_fp_post(w_fpc_pre, t_fp_y, w_fpc_sgl, w_fp_cmpl_fflags, w_fp_cmpl_fr,
				   w_fp_cmpl_denorm, r_fcsr);
	    end
	  PFK_FCTIW:
	    begin
	       /* a NaN: 0x80000000, VXCVI (and VXSNAN); out of range saturates, VXCVI;
		* FPRF is left alone */
	       t_fpf = '0;
	       t_fpf[`FPF_WFRFI] = 1'b1;
	       if(w_fpc_pre[76])
		 begin
		    t_fp_y = 64'hfff8000080000000;
		    t_fpf[`FPF_EXC] = {4'd0, w_fpc_pre[71], 6'd0, 1'b1};
		 end
	       else
		 begin
		    t_fpf[`FPF_EXC] = {3'd0, w_fp_cmpl_fflags[0], 7'd0, w_fp_cmpl_fflags[4]};
		    t_fpf[`FPF_FR] = w_fp_cmpl_fr;
		    t_fpf[`FPF_FI] = w_fp_cmpl_fflags[0];
		 end
	       t_fpf[`FPF_UNIMPL] = r_fcsr[7] & (|t_fpf[7:0]);
	    end
	  PFK_FCMP:
	    begin
	       t_fpf = r_cvt_fcmp_fpf;
	    end
	  default:
	    begin
	    end
	endcase // case (w_fpc_kind)
     end // always_comb
   /* a record form's CR1: the FPSCR this op leaves (it serializes: nothing older
    * is left to retire) */
   wire [31:0] w_fpc_fpscr = fpscr_apply(r_fcsr, t_fpf);
   wire       w_fp_fault = t_fpf[`FPF_UNIMPL];
   assign w_fcc_wb = r_cvt_valid & r_cvt_fcmp;

   /* ---- branch queue (somerset) ----
    * b and bc with no link and no CTR decrement (uop.is_bru) read only a CR field,
    * so they skip the single integer ALU: an in-order queue whose head pops when its
    * CR field is written (r_icc_inflight) and ROB port 2 is free of an FP completion.
    * A mispredict is reported like the ALU's (faulted + restart_pc), recovered at
    * the ROB head. */
   localparam N_BR_UQ_ENTRIES = (1<<`LG_BR_UQ_ENTRIES);
   uop_t r_br_uq[N_BR_UQ_ENTRIES];
   uop_t br_uq;
   logic [`LG_BR_UQ_ENTRIES:0] r_br_uq_head_ptr, n_br_uq_head_ptr;
   logic [`LG_BR_UQ_ENTRIES:0] r_br_uq_tail_ptr, n_br_uq_tail_ptr;
   wire w_fp_cmpl_valid = w_fpu_result_valid || w_fpu_cmp_valid || r_cvt_valid || w_fdiv_complete;

   always_comb
     begin
	n_br_uq_head_ptr = r_br_uq_head_ptr;
	n_br_uq_tail_ptr = r_br_uq_tail_ptr;
	t_br_uq_empty = (r_br_uq_head_ptr == r_br_uq_tail_ptr);
	t_br_uq_full = (r_br_uq_head_ptr != r_br_uq_tail_ptr) &&
		       (r_br_uq_head_ptr[`LG_BR_UQ_ENTRIES-1:0] == r_br_uq_tail_ptr[`LG_BR_UQ_ENTRIES-1:0]);
	br_uq = r_br_uq[r_br_uq_head_ptr[`LG_BR_UQ_ENTRIES-1:0]];
	t_push_br = (uq_push && uq_uop.is_bru) || (uq_push_two && uq_uop_two.is_bru);
	/* a CTR branch (srcA_valid) also waits for its CTR, and pops into r_brc; the
	 * queue holds while r_brc is busy */
	t_pop_br_uq = !t_br_uq_empty && !t_flash_clear && !w_fp_cmpl_valid && !r_brc_valid &&
		      (!br_uq.flags_src_valid || !r_icc_inflight[br_uq.icc_src]) &&
		      (!br_uq.srcA_valid || !r_prf_inflight[br_uq.srcA]);
	/* r_brc resolves (w_brc_rd holds its CTR) and completes when the MEM bank's
	 * write port and ROB port 2 are free.  Not stopped by t_flash_clear: like a
	 * popped FP op it must complete for the drain */
	t_brc_fire = r_brc_valid && !mem_rsp_dst_valid_in && !w_fp_cmpl_valid;
	if(t_push_br)
	  begin
	     n_br_uq_tail_ptr = r_br_uq_tail_ptr + 'd1;
	  end
	if(t_pop_br_uq)
	  begin
	     n_br_uq_head_ptr = r_br_uq_head_ptr + 'd1;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_br_uq_head_ptr <= 'd0;
	     r_br_uq_tail_ptr <= 'd0;
	  end
	else
	  begin
	     r_br_uq_head_ptr <= n_br_uq_head_ptr;
	     r_br_uq_tail_ptr <= n_br_uq_tail_ptr;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_push_br)
	  begin
	     r_br_uq[r_br_uq_tail_ptr[`LG_BR_UQ_ENTRIES-1:0]] <= (uq_push && uq_uop.is_bru) ? uq_uop : uq_uop_two;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_brc_valid <= 1'b0;
	  end
	else if(t_pop_br_uq && br_uq.srcA_valid)
	  begin
	     r_brc_valid <= 1'b1;
	  end
	else if(t_brc_fire)
	  begin
	     r_brc_valid <= 1'b0;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_pop_br_uq && br_uq.srcA_valid)
	  begin
	     r_brc <= br_uq;
	  end
     end // always_ff@ (posedge clk)

   /* ops sitting in the queue, for the core's fault-drain flash clear (t_clr_mask) */
   always_ff@(posedge clk)
     begin
	if(reset || restart_complete)
	  begin
	     r_br_uq_wait <= 'd0;
	  end
	else
	  begin
	     if(t_push_br)
	       begin
		  r_br_uq_wait[(uq_push && uq_uop.is_bru) ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     if(t_pop_br_uq)
	       begin
		  r_br_uq_wait[br_uq.rob_ptr] <= 1'b0;
	       end
	  end
     end // always_ff@ (posedge clk)

   /* resolve: BO[4:1] in cond as in the ALU (cond[3] ignores the CR bit, [2] is its
    * taken value); b is always taken */
   wire [3:0]  w_br_icc = r_icc_prf[br_uq.icc_src];
   wire        w_br_cr_ok = br_uq.cond[3] | (w_br_icc[2'd3 - br_uq.ppc[`PPC_BI]] == br_uq.cond[2]);
   wire        w_br_take = (br_uq.op == P_B) | w_br_cr_ok;
   wire [31:0] w_br_imm = {br_uq.jmp_imm[15:0], br_uq.imm};
   wire [31:0] w_br_pc4 = br_uq.pc[31:0] + 32'd4;
   wire [31:0] w_br_target = (br_uq.ppc[`PPC_AA] ? 32'd0 : br_uq.pc[31:0]) + w_br_imm;
   /* a CTR branch in r_brc: as the ALU's P_BC (w_p_ctr_ok, w_p_cr_ok) */
   wire [3:0]  w_brc_icc = r_icc_prf[r_brc.icc_src];
   wire        w_brc_cr_ok = r_brc.cond[3] | (w_brc_icc[2'd3 - r_brc.ppc[`PPC_BI]] == r_brc.cond[2]);
   wire        w_brc_ctr_ok = r_brc.cond[1] | ((w_brc_ctr != 32'd0) ^ r_brc.cond[0]);
   wire        w_brc_take = w_brc_ctr_ok & w_brc_cr_ok;
   wire [31:0] w_brc_imm = {r_brc.jmp_imm[15:0], r_brc.imm};
   wire [31:0] w_brc_pc4 = r_brc.pc[31:0] + 32'd4;
   wire [31:0] w_brc_target = (r_brc.ppc[`PPC_AA] ? 32'd0 : r_brc.pc[31:0]) + w_brc_imm;
   wire        w_br_cmpl = t_pop_br_uq && !br_uq.srcA_valid;

   // ---- FP completion, else the branch queue -> ROB port 2 ----
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     complete_valid_2 <= 1'b0;
	  end
	else
	  begin
	     /* NOT gated by !ds_done: an in-flight FP op must be allowed to COMPLETE during
	      * DRAIN (ds_done held high the whole drain) so it clears its
	      * r_rob_inflight bit -- otherwise the drain's r_rob_inflight==0 exit never fires
	      * and the machine deadlocks.  Matches mipscore (FP complete has no ds_done gate).
	      * The branch queue does not pop during a drain (t_flash_clear). */
	     complete_valid_2 <= w_fp_cmpl_valid || w_br_cmpl || t_brc_fire;
	  end
     end // always_ff@ (posedge clk)
   always_ff@(posedge clk)
     begin
	if(t_brc_fire)
	  begin
	     complete_bundle_2.rob_ptr <= r_brc.rob_ptr;
	     complete_bundle_2.complete <= 1'b1;
	     complete_bundle_2.faulted <= (r_brc.br_pred != w_brc_take);
	     complete_bundle_2.restart_pc <= `M_WIDTH'(w_brc_take ? w_brc_target : w_brc_pc4);
	     complete_bundle_2.take_br <= w_brc_take;
	     complete_bundle_2.br_unit <= 1'b1;
	     complete_bundle_2.fp_flags <= '0;
	     complete_bundle_2.data <= 64'(w_brc_ctr);   /* the new CTR (the retire check) */
	  end
	else if(w_br_cmpl)
	  begin
	     complete_bundle_2.rob_ptr <= br_uq.rob_ptr;
	     complete_bundle_2.complete <= 1'b1;
	     complete_bundle_2.faulted <= (br_uq.br_pred != w_br_take);
	     complete_bundle_2.restart_pc <= `M_WIDTH'(w_br_take ? w_br_target : w_br_pc4);
	     complete_bundle_2.take_br <= w_br_take;
	     complete_bundle_2.br_unit <= 1'b1;
	     complete_bundle_2.fp_flags <= '0;
	     complete_bundle_2.data <= 'd0;
	  end
	else
	  begin
	     /* port-2 source mux: fpu arith/compare, else the single-cycle convert.
	      * r_fp_wb_bitvec guarantees these never assert in the same cycle. */
	     complete_bundle_2.rob_ptr <= w_fdiv_complete ? w_fdiv_rob_ptr : (w_fpu_result_valid || w_fpu_cmp_valid) ? w_fpu_rob_ptr : r_cvt_rob;
	     complete_bundle_2.complete <= 1'b1;
	     complete_bundle_2.faulted <= w_fp_fault;   /* FP exception (denorm/enabled IEEE) -> is_fpe -> ExcCode 15 */
	     complete_bundle_2.restart_pc <= 'd0;
	     complete_bundle_2.take_br <= 1'b0;
	     complete_bundle_2.br_unit <= 1'b0;
	     complete_bundle_2.fp_flags <= t_fpf;
	     complete_bundle_2.data <= t_fp_y;
	  end
	complete_bundle_2.is_ii <= 1'b0;
	complete_bundle_2.overflow <= 1'b0;
	complete_bundle_2.trap <= 1'b0;
	complete_bundle_2.fwd_sel <= 2'b00;   /* no int srcA mux on port 2 */
	complete_bundle_2.fwd_selB <= 2'b00;
	complete_bundle_2.srcB_val <= 32'd0;
	complete_bundle_2.hi_nzA <= 1'b0;
	complete_bundle_2.hi_nzB <= 1'b0;
     end // always_ff@ (posedge clk)


   

   
`ifdef VERILATOR
   logic t_blocked_by_store;
   always_comb
     begin
	t_blocked_by_store = t_mem_uq_empty ? 1'b0 : !t_pop_mem_uq  & is_store(mem_uq.op) & 
			     !r_prf_inflight[mem_uq.srcA] &
			     !mem_q_full;
     end
   always_ff@(negedge clk)
     begin
	report_exec(t_uq_empty ? 32'd0 : 32'd1,
		    t_pop_uq ? 32'd1 : 32'd0,
		    t_mem_uq_empty ? 32'd0 : 32'd1,
		    t_pop_mem_uq ? 32'd1 : 32'd0,
		    32'd1,
		    32'd0,
		    t_uq_full ? 32'd1 : 32'd0,
		    t_mem_uq_full ? 32'd1 : 32'd0,
		    32'd0,
		    t_blocked_by_store ? 32'd1 : 32'd0,
		    {{(32-N_INT_SCHED_ENTRIES){1'b0}}, t_alu_entry_rdy}
		    );
     end
`endif //  `ifdef VERILATOR

   /* ---- SPARC integer datapath (the S_* ops, uop.vh) ---- */
   /* operand 2: rs2, or the sign-extended immediate in {jmp_imm[15:0], imm} */
   assign w_s_op2 = int_uop.srcB_valid ? t_srcB[31:0] : {r_int_jmp_imm[15:0], int_uop.imm};
   /* the incoming icc: the icc version the reader renamed (flags_src_valid) */
   wire [3:0]  w_s_icc = r_icc_prf[int_uop.icc_src];
   wire [32:0] w_s_add = {1'b0, t_srcA[31:0]} + {1'b0, w_s_op2};
   wire        w_s_add_v = (t_srcA[31] == w_s_op2[31]) & (w_s_add[31] != t_srcA[31]);
   wire [31:0] w_s_logic = (int_uop.op == S_AND) ? (t_srcA[31:0] & w_s_op2) :
			   (int_uop.op == S_ANDN) ? (t_srcA[31:0] & ~w_s_op2) :
			   (int_uop.op == S_OR) ? (t_srcA[31:0] | w_s_op2) :
			   (int_uop.op == S_ORN) ? (t_srcA[31:0] | ~w_s_op2) :
			   (int_uop.op == S_XOR) ? (t_srcA[31:0] ^ w_s_op2) :
			   (t_srcA[31:0] ^ ~w_s_op2);

   /* ---- somerset: the committed flag registers (serializing ops) ----
    * A serializing op is alone in the machine, so the flag retire RAT names the
    * versions every later reader will see: it reads and writes those in place. */
   localparam LGI = `LG_ICC_PRF_ENTRIES;
   wire [LGI-1:0] w_frat[7:0];
   wire [3:0]	  w_cflag[7:0];
   generate
      for(genvar k = 0; k < 8; k = k + 1)
	begin : committed_flags
	   assign w_frat[k] = flag_rrat[k*LGI +: LGI];
	   assign w_cflag[k] = r_icc_prf[w_frat[k]];
	end
   endgenerate
   wire [31:0]	  w_ccr = {w_cflag[0], w_cflag[1], w_cflag[2], w_cflag[3],
			   w_cflag[4], w_cflag[5], w_cflag[6], w_cflag[7]};
   /* the in-place writes, per flag register, and of the committed {SO, OV} */
   logic [7:0]	  t_cf_we;
   logic [3:0]	  t_cf_val[7:0];
   logic	  t_cso_we;
   logic [1:0]	  t_cso_val;
   wire [1:0]	  w_cso = r_xso_prf[xso_rrat];
   /* the XER sources: CA, {SO, OV} */
   wire		  w_xca_in = r_xca_prf[int_uop.xsrc[`XCA]];
   wire [1:0]	  w_xso_in = r_xso_prf[int_uop.xsrc[`XSO]];
   /* mullwo / divwo / divwuo: OV (and CR0) when the unit completes */
   logic	  r_oe_mul, r_oe_div, r_oe_rc;

   /* ---- somerset PowerPC datapath (the P_* ops, uop.vh) ---- */
   wire [31:0] w_p_imm = {r_int_jmp_imm[15:0], int_uop.imm};
   /* add/subtract with carry: (~)srcA + operand 2 + cin */
   wire        w_p_inv = (int_uop.op == P_SUBF) | (int_uop.op == P_SUBFC) | (int_uop.op == P_SUBFE);
   wire        w_p_cin = ((int_uop.op == P_SUBF) | (int_uop.op == P_SUBFC)) ? 1'b1 :
		 ((int_uop.op == P_ADDE) | (int_uop.op == P_SUBFE)) ? w_xca_in : 1'b0;
   wire [32:0] w_p_sum = {1'b0, (w_p_inv ? ~t_srcA[31:0] : t_srcA[31:0])} + {1'b0, w_s_op2} + {32'd0, w_p_cin};
   /* the OE=1 forms: signed overflow of the sum */
   wire [31:0] w_oe_x = w_p_inv ? ~t_srcA[31:0] : t_srcA[31:0];
   wire        w_oe_ov = (int_uop.op == S_ADD) ? w_s_add_v :
	       ((~(w_oe_x[31] ^ w_s_op2[31])) & (w_oe_x[31] ^ w_p_sum[31]));
   /* shifts: the amount is operand 2's low six bits */
   wire [5:0]  w_p_sh = w_s_op2[5:0];
   wire [31:0] w_p_sraw = 32'($signed(t_srcA[31:0]) >>> w_p_sh[4:0]);
   wire [31:0] w_p_sraw_lost = t_srcA[31:0] & ~(32'hffffffff << w_p_sh[4:0]);
   /* rotate and mask: imm = {sh, mb, me}; rlwnm takes sh from operand 2 */
   wire [4:0]  w_p_rot_n = (int_uop.op == P_RLWINM && int_uop.srcB_valid) ? w_s_op2[4:0] : int_uop.imm[14:10];
   wire [4:0]  w_p_mb = int_uop.imm[9:5];
   wire [4:0]  w_p_me = int_uop.imm[4:0];
   wire [63:0] w_p_rot2 = {t_srcA[31:0], t_srcA[31:0]} << w_p_rot_n;
   wire [31:0] w_p_rot = w_p_rot2[63:32];
   wire [31:0] w_p_mask_a = 32'hffffffff >> w_p_mb;
   wire [31:0] w_p_mask_b = 32'hffffffff << (5'd31 - w_p_me);
   wire [31:0] w_p_mask = (w_p_mb <= w_p_me) ? (w_p_mask_a & w_p_mask_b) : (w_p_mask_a | w_p_mask_b);
   /* compares: the CR field {LT, GT, EQ, SO} */
   wire        w_p_slt = $signed(t_srcA[31:0]) < $signed(w_s_op2);
   wire        w_p_sgt = $signed(t_srcA[31:0]) > $signed(w_s_op2);
   wire        w_p_ult = t_srcA[31:0] < w_s_op2;
   wire        w_p_ugt = t_srcA[31:0] > w_s_op2;
   wire        w_p_eq = (t_srcA[31:0] == w_s_op2);
   /* cntlzw */
   logic [5:0] t_p_clz;
   always_comb
     begin
	t_p_clz = 6'd32;
	for(integer k = 0; k < 32; k = k + 1)
	  begin
	     if(t_srcA[k])
	       begin
		  t_p_clz = 6'(31 - k);
	       end
	  end
     end // always_comb
   /* CR logical, one field (bit i of a field is field[3 - i]): imm = {op, ba, bb, bt} */
   wire [2:0]  w_p_crop = int_uop.imm[8:6];
   wire        w_p_cra = w_s_icc[2'd3 - int_uop.imm[5:4]];
   wire        w_p_crb = w_s_icc[2'd3 - int_uop.imm[3:2]];
   wire        w_p_crr = (w_p_crop == 3'd0) ? (w_p_cra & w_p_crb) :
		 (w_p_crop == 3'd1) ? (w_p_cra | w_p_crb) :
		 (w_p_crop == 3'd2) ? (w_p_cra ^ w_p_crb) :
		 (w_p_crop == 3'd3) ? !(w_p_cra & w_p_crb) :
		 (w_p_crop == 3'd4) ? !(w_p_cra | w_p_crb) :
		 (w_p_crop == 3'd5) ? !(w_p_cra ^ w_p_crb) :
		 (w_p_crop == 3'd6) ? (w_p_cra & !w_p_crb) :
		 (w_p_cra | !w_p_crb);
   wire [3:0]  w_p_crbit = 4'b1000 >> int_uop.imm[1:0];
   /* branches: BO[4:1] in cond -- [3] ignore the CR bit, [2] its taken value,
    * [1] do not decrement CTR, [0] taken on CTR == 0 */
   wire [31:0] w_p_ctr = t_srcA[31:0] - 32'd1;
   wire        w_p_cr_ok = int_uop.cond[3] | (w_s_icc[2'd3 - int_uop.ppc[`PPC_BI]] == int_uop.cond[2]);
   wire        w_p_ctr_ok = int_uop.cond[1] | ((w_p_ctr != 32'd0) ^ int_uop.cond[0]);
   wire [31:0] w_p_pc4 = r_int_pc[31:0] + 32'd4;
   wire [31:0] w_p_target = (int_uop.ppc[`PPC_AA] ? 32'd0 : r_int_pc[31:0]) + w_p_imm;
   wire [31:0] w_p_reg_target = {t_srcA[31:2], 2'b00};

   
   always_comb
     begin
	t_pc = r_int_pc + zero_extend32(32'd4);  /* default restart = pc+4 */
	t_result = zero_extend32(32'd0);
	t_unimp_op = 1'b0;
	t_fault = 1'b0;
	t_simm = {{E_BITS{int_uop.imm[15]}},int_uop.imm};
	t_wr_int_prf = 1'b0;
	t_take_br = 1'b0;
	t_mispred_br = 1'b0;
	t_alu_valid = 1'b0;
	t_start_mul = 1'b0;
	t_signed_div = 1'b0;
	t_start_div = 1'b0;	
	t_overflow = 1'b0;
	t_trap = 1'b0;
	t_icc_out = 4'd0;
	t_xca_out = 1'b0;
	t_xso_out = 2'd0;
	
	case(int_uop.op)
	  /* Overflow-check forms: raise the trap, write NOTHING.  Deliberately no
	   * t_result and no t_wr_int_prf -- that is the whole point, see uop.vh. */
	  /* traps: B operand is the register (srcB) or, for the immediate forms
	   * (srcB_valid=0), the sign-extended immediate. */
	  /* zero-compare traps: compare against a LITERAL 0, no $zero read */
	  II:
	    begin
	       t_unimp_op = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  XFLUSH, XPG_WBINV, XPG_INV:
	    begin
	       /* injected ARM flush: nothing to compute (the core holds the page) */
	       t_alu_valid = 1'b1;
	    end
	  S_ADD:
	    begin
	       t_result = `M_WIDTH'(w_s_add[31:0]);
	       t_icc_out = {w_s_add[31], (w_s_add[31:0] == 32'd0), w_s_add_v, w_s_add[32]};
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  S_AND, S_ANDN, S_OR, S_ORN, S_XOR, S_XNOR:
	    begin
	       t_result = `M_WIDTH'(w_s_logic);
	       t_icc_out = {w_s_logic[31], (w_s_logic == 32'd0), 2'b00};
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  /* ---- somerset PowerPC ---- */
	  P_SUBF, P_ADDC, P_ADDE, P_SUBFC, P_SUBFE:
	    begin
	       t_result = `M_WIDTH'(w_p_sum[31:0]);
	       t_xca_out = w_p_sum[32];   /* CA (the XCA writers only) */
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_NAND, P_NOR, P_SLW, P_SRW, P_CNTLZW, P_EXTSB, P_EXTSH, P_RLWINM, P_RLWIMI, P_REC:
	    begin
	       case(int_uop.op)
		 P_NAND: t_result = `M_WIDTH'(~(t_srcA[31:0] & w_s_op2));
		 P_NOR: t_result = `M_WIDTH'(~(t_srcA[31:0] | w_s_op2));
		 P_SLW: t_result = w_p_sh[5] ? 'd0 : `M_WIDTH'(t_srcA[31:0] << w_p_sh[4:0]);
		 P_SRW: t_result = w_p_sh[5] ? 'd0 : `M_WIDTH'(t_srcA[31:0] >> w_p_sh[4:0]);
		 P_CNTLZW: t_result = `M_WIDTH'(t_p_clz);
		 P_EXTSB: t_result = `M_WIDTH'({{24{t_srcA[7]}}, t_srcA[7:0]});
		 P_EXTSH: t_result = `M_WIDTH'({{16{t_srcA[15]}}, t_srcA[15:0]});
		 P_RLWINM: t_result = `M_WIDTH'(w_p_rot & w_p_mask);
		 P_RLWIMI: t_result = `M_WIDTH'((w_p_rot & w_p_mask) | (w_s_op2 & ~w_p_mask));
		 default: t_result = `M_WIDTH'(t_srcA[31:0]);   /* P_REC: CR0 below */
	       endcase
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_SRAW:
	    begin
	       t_result = w_p_sh[5] ? `M_WIDTH'({32{t_srcA[31]}}) : `M_WIDTH'(w_p_sraw);
	       /* CA: a negative source shifted 1s out */
	       t_xca_out = t_srcA[31] & (w_p_sh[5] | (w_p_sraw_lost != 32'd0));
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_CMP, P_CMPL:
	    begin
	       /* SO from the XSO source */
	       t_icc_out = (int_uop.op == P_CMP) ? {w_p_slt, w_p_sgt, w_p_eq, w_xso_in[1]} :
			   {w_p_ult, w_p_ugt, w_p_eq, w_xso_in[1]};
	       t_result = 'd0;
	       t_wr_int_prf = int_uop.dst_valid;   /* the flag rides the dummy register's write */
	       t_alu_valid = 1'b1;
	    end
	  P_CRLOG:
	    begin
	       t_icc_out = w_p_crr ? (w_s_icc | w_p_crbit) : (w_s_icc & ~w_p_crbit);
	       t_result = 'd0;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_MTCRF1:
	    begin
	       /* imm[15] (mcrf): the flag source; else field imm[2:0] of srcA */
	       t_icc_out = int_uop.imm[15] ? w_s_icc : 4'(t_srcA[31:0] >> (5'd28 - {int_uop.imm[2:0], 2'b00}));
	       t_result = 'd0;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_MFCR:
	    begin
	       t_result = `M_WIDTH'(w_ccr);
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_MFOEA:
	    begin
	       t_result = (int_uop.imm[11:0] == `OEA_ID_SRIN) ? `M_WIDTH'(sr_file[t_srcB[31:28]]) :
			  `M_WIDTH'(oea_rdata);
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_MTOEA:
	    begin
	       /* the value rides the ROB data to core.sv */
	       t_result = t_srcA;
	       t_alu_valid = 1'b1;
	    end
	  P_RFI:
	    begin
	       t_alu_valid = 1'b1;
	    end
	  P_TW:
	    begin
	       /* TO: signed <, signed >, =, unsigned <, unsigned > (interpret.cc
		* trap_cond); a trap faults at the ROB head (error mode) */
	       t_trap = (int_uop.cond[4] & ($signed(t_srcA[31:0]) < $signed(w_s_op2))) |
			(int_uop.cond[3] & ($signed(t_srcA[31:0]) > $signed(w_s_op2))) |
			(int_uop.cond[2] & (t_srcA[31:0] == w_s_op2)) |
			(int_uop.cond[1] & (t_srcA[31:0] < w_s_op2)) |
			(int_uop.cond[0] & (t_srcA[31:0] > w_s_op2));
	       t_fault = t_trap;
	       t_alu_valid = 1'b1;
	    end
	  P_STWCX:
	    begin
	       /* EQ: the l1d wrote the store; a faulting one never commits this CR0 */
	       t_icc_out = {2'b00, int_uop.ea_upd & t_srcA[0], w_xso_in[1]};
	       t_result = 'd0;
	       t_wr_int_prf = int_uop.dst_valid;   /* the flag rides the dummy register's write */
	       t_alu_valid = 1'b1;
	    end
	  P_MTCRF, P_CRLOG_SER:
	    begin
	       /* everything in place (t_cf_*, below) */
	       t_alu_valid = 1'b1;
	    end
	  P_MFXER:
	    begin
	       t_result = `M_WIDTH'({w_xso_in, w_xca_in, 22'd0, t_srcA[6:0]});
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_MTXER:
	    begin
	       t_result = `M_WIDTH'({25'd0, t_srcA[6:0]});   /* the byte count */
	       t_xso_out = t_srcA[31:30];
	       t_xca_out = t_srcA[29];
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_MCRXR:
	    begin
	       t_icc_out = {w_xso_in, w_xca_in, 1'b0};   /* then SO, OV, CA = 0 */
	       t_result = 'd0;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_MULLW, P_MULHW, P_MULHWU:
	    begin
	       /* rd at the multiplier's completion (t_iwb; mulhw* take the high word) */
	       t_start_mul = r_start_int & !ds_done;
	    end
	  P_DIVW, P_DIVWU:
	    begin
	       /* x / 0 is undefined: 0 here, no divide (interpret.cc) */
	       if(w_s_op2 == 32'd0)
		 begin
		    t_result = 'd0;
		    t_wr_int_prf = int_uop.dst_valid;
		    t_alu_valid = 1'b1;
		 end
	       else
		 begin
		    t_signed_div = (int_uop.op == P_DIVW);
		    t_start_div = r_start_int & !ds_done;
		 end
	    end
	  P_B:
	    begin
	       t_take_br = 1'b1;
	       t_mispred_br = !int_uop.br_pred;
	       t_pc = `M_WIDTH'(w_p_target);
	       t_result = `M_WIDTH'(w_p_pc4);   /* LR */
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_BC:
	    begin
	       t_take_br = w_p_ctr_ok & w_p_cr_ok;
	       t_mispred_br = (int_uop.br_pred != t_take_br);
	       t_pc = `M_WIDTH'(t_take_br ? w_p_target : w_p_pc4);
	       /* the decremented CTR, or (bcl) LR */
	       t_result = int_uop.cond[1] ? `M_WIDTH'(w_p_pc4) : `M_WIDTH'(w_p_ctr);
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  P_BCLR, P_BCCTR:
	    begin
	       /* a decrementing bclr (cond[1] clear): CTR in srcA, LR in srcB,
	        * the result the decremented CTR */
	       t_take_br = w_p_ctr_ok & w_p_cr_ok;
	       t_pc = `M_WIDTH'(t_take_br ? (int_uop.cond[1] ? w_p_reg_target : {t_srcB[31:2], 2'b00}) : w_p_pc4);
	       t_mispred_br = int_uop.br_pred ? (t_pc != int_uop.pred_target) : t_take_br;
	       t_result = int_uop.cond[1] ? `M_WIDTH'(w_p_pc4) : `M_WIDTH'(w_p_ctr);   /* LR, or CTR */
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	    end
	  S_FLUSH:
	    begin
	       /* the EA, for the retire-time L1I line invalidate (core.sv) */
	       t_result = `M_WIDTH'(w_s_add[31:0]);
	       t_alu_valid = 1'b1;
	    end
	  default:
	    begin
	       /* not implemented: illegal_instruction (tt 0x02) */
	       t_unimp_op = 1'b1;
	       t_result = `M_WIDTH'(8'h02);
	       t_alu_valid = 1'b1;
	    end
	endcase // case (int_uop.op)
	/* somerset OE=1 forms in the ALU: OV, and SO |= OV */
	if(int_uop.ppc[`PPC_OE] && !int_uop.serializing_op)
	  begin
	     t_xso_out = {w_xso_in[1] | w_oe_ov, w_oe_ov};
	  end
	/* somerset record form: the flag result is CR0 of the int result, with
	 * the op's new SO (OE=1) or the XSO source's */
	if(int_uop.ppc[`PPC_REC])
	  begin
	     t_icc_out = cr0_of(t_result[31:0], (int_uop.ppc[`PPC_OE] && !int_uop.serializing_op) ?
				t_xso_out[1] : w_xso_in[1]);
	  end
	
     end // always_comb

   /* ---- somerset: the serializing ops' in-place writes of the committed flag
    * registers, at execute (or, for mullwo / divwo / divwuo, when the
    * multiplier or divider completes) ---- */
   wire [31:0]	  w_cr_ser_a = w_ccr << w_p_imm[14:10];   /* ba at bit 31 */
   wire [31:0]	  w_cr_ser_b = w_ccr << w_p_imm[9:5];
   wire [2:0]	  w_cr_ser_op = w_p_imm[17:15];
   wire		  w_cr_ser_r = (w_cr_ser_op == 3'd0) ? (w_cr_ser_a[31] & w_cr_ser_b[31]) :
		  (w_cr_ser_op == 3'd1) ? (w_cr_ser_a[31] | w_cr_ser_b[31]) :
		  (w_cr_ser_op == 3'd2) ? (w_cr_ser_a[31] ^ w_cr_ser_b[31]) :
		  (w_cr_ser_op == 3'd3) ? !(w_cr_ser_a[31] & w_cr_ser_b[31]) :
		  (w_cr_ser_op == 3'd4) ? !(w_cr_ser_a[31] | w_cr_ser_b[31]) :
		  (w_cr_ser_op == 3'd5) ? !(w_cr_ser_a[31] ^ w_cr_ser_b[31]) :
		  (w_cr_ser_op == 3'd6) ? (w_cr_ser_a[31] & !w_cr_ser_b[31]) :
		  (w_cr_ser_a[31] | !w_cr_ser_b[31]);
   wire [2:0]	  w_cr_ser_bf = w_p_imm[4:2];
   wire [3:0]	  w_cr_ser_bit = 4'b1000 >> w_p_imm[1:0];
   wire		  w_oe_div0 = ((int_uop.op == P_DIVW) | (int_uop.op == P_DIVWU)) & (w_s_op2 == 32'd0);
   wire		  w_mul_ov = (t_mul_result[63:32] != {32{t_mul_result[31]}});
   wire		  w_oe_unit_ov = (w_mul_wb & w_mul_ov) | (w_div_wb & r_div_ppc & r_div_signed & r_div_min_m1);

   /* the CR0 of a result r with SO s */
   function automatic logic [3:0] cr0_of(input logic [31:0] r, input logic so);
      begin
	 cr0_of = {r[31], !r[31] && (r != 32'd0), (r == 32'd0), so};
      end
   endfunction // cr0_of

`ifdef SECOND_EXEC_PORT
   /* ==================================================================
    * SECOND_EXEC_PORT cheap ALU (r9999 6ae156b, rv64core's second integer
    * port): its own age-matrix scheduler fed from uq2 (see the swizzle in the
    * uq pop logic), operands on RF read ports 6/7, the result on RF write port
    * 2, a CR field into the flag file, ROB completion port 3.  Executes the
    * is_cheap_int uops only (uop.vh): single cycle, no branch, trap, CA/OV, CR
    * source or serializing side, so nothing here faults or restarts.
    * ================================================================== */
   localparam N_INT_SCHED2_ENTRIES = 1 << `LG_INT_SCHED2_ENTRIES;
   uop_t r_alu_sched2_uops[N_INT_SCHED2_ENTRIES-1:0];
   logic [N_INT_SCHED2_ENTRIES-1:0] r_alu_sched2_valid;
   logic [N_INT_SCHED2_ENTRIES-1:0] r_alu2_srcA_rdy, r_alu2_srcB_rdy, r_alu2_xso_rdy;
   logic [N_INT_SCHED2_ENTRIES-1:0] t_alu2_srcA_match, t_alu2_srcB_match, t_alu2_xso_match;
   logic [N_INT_SCHED2_ENTRIES-1:0] t_alu2_entry_rdy, t_alu2_alloc_entry, t_alu2_select_entry, t_alu2_mask_valid;
   logic [N_INT_SCHED2_ENTRIES-1:0] r_alu_sched2_matrix [N_INT_SCHED2_ENTRIES-1:0];
   wire [N_INT_SCHED2_ENTRIES-1:0]  w_alu2_oldest_ready;
   logic [`LG_INT_SCHED2_ENTRIES:0] t_alu2_alloc_ptr, t_alu2_select_ptr;

   find_lowest_set_bit#(`LG_INT_SCHED2_ENTRIES) ffs_int_sched2_alloc( .in(~r_alu_sched2_valid),
								    .y(t_alu2_alloc_ptr));
   find_lowest_set_bit#(`LG_INT_SCHED2_ENTRIES) ffs_int_sched2_select( .in(w_alu2_oldest_ready),
								     .y(t_alu2_select_ptr));

   always_comb
     begin
	t_alu_sched2_full = (&r_alu_sched2_valid);
	t_alu2_alloc_entry = 'd0;
	t_alu2_select_entry = 'd0;
	if(t_s2_alloc)
	  begin
	     t_alu2_alloc_entry[t_alu2_alloc_ptr[`LG_INT_SCHED2_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_alu2_entry_rdy != 'd0)
	  begin
	     t_alu2_select_entry[t_alu2_select_ptr[`LG_INT_SCHED2_ENTRIES-1:0]] = 1'b1;
	  end
	t_alu2_mask_valid = r_alu_sched2_valid & (~t_alu2_select_entry);
	t_picked_uop2 = r_alu_sched2_uops[t_alu2_select_ptr[`LG_INT_SCHED2_ENTRIES-1:0]];
     end // always_comb

   generate
      for(genvar i = 0; i < N_INT_SCHED2_ENTRIES; i = i + 1)
	begin : alu2_sched
	   assign w_alu2_oldest_ready[i] = t_alu2_entry_rdy[i] & (~(|(t_alu2_entry_rdy & r_alu_sched2_matrix[i])));
	   always_comb
	     begin
		t_alu2_srcA_match[i] = r_alu_sched2_uops[i].srcA_valid && (
									    (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == r_alu_sched2_uops[i].srcA)) ||
									    (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == r_alu_sched2_uops[i].srcA)) ||
									    (w_alu2_wb & (w_alu2_dst == r_alu_sched2_uops[i].srcA))
									    );
		t_alu2_srcB_match[i] = r_alu_sched2_uops[i].srcB_valid && (
									    (w_mem_rsp_int_valid & (mem_rsp_dst_ptr == r_alu_sched2_uops[i].srcB)) ||
									    (t_iwb & (t_iwb_dst != 'd0) & (t_iwb_dst == r_alu_sched2_uops[i].srcB)) ||
									    (w_alu2_wb & (w_alu2_dst == r_alu_sched2_uops[i].srcB))
									    );
		/* XER[SO] (compares, record forms): only the main ALU writes it */
		t_alu2_xso_match[i] = r_alu_sched2_uops[i].xsrc_valid[`XSO] && t_iwb_x[`XSO] &&
				      (int_uop.xdst[`XSO] == r_alu_sched2_uops[i].xsrc[`XSO]);
		t_alu2_entry_rdy[i] = r_alu_sched2_valid[i] &
				      (t_alu2_srcA_match[i] | r_alu2_srcA_rdy[i]) &
				      (t_alu2_srcB_match[i] | r_alu2_srcB_rdy[i]) &
				      (t_alu2_xso_match[i] | r_alu2_xso_rdy[i]);
	     end // always_comb
	   always_ff@(posedge clk)
	     begin
		if(reset || t_flash_clear)
		  begin
		     r_alu_sched2_matrix[i] <= 'd0;
		  end
		else if(t_alu2_alloc_entry[i])
		  begin
		     r_alu_sched2_matrix[i] <= t_alu2_mask_valid;
		  end
		else if(t_alu2_entry_rdy != 'd0)
		  begin
		     r_alu_sched2_matrix[i] <= r_alu_sched2_matrix[i] & (~t_alu2_select_entry);
		  end
	     end // always_ff@ (posedge clk)
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alu2_srcA_rdy[i] <= 1'b0;
		     r_alu2_srcB_rdy[i] <= 1'b0;
		     r_alu2_xso_rdy[i] <= 1'b0;
		  end
		else if(t_alu2_alloc_entry[i])
		  begin
		     r_alu2_srcA_rdy[i] <= uq2.srcA_valid ? (!r_prf_inflight[uq2.srcA] | t_alu_alloc2_srcA_match) : 1'b1;
		     r_alu2_srcB_rdy[i] <= uq2.srcB_valid ? (!r_prf_inflight[uq2.srcB] | t_alu_alloc2_srcB_match) : 1'b1;
		     r_alu2_xso_rdy[i] <= t_uq2_x_rdy[`XSO];
		  end
		else if(t_alu2_select_entry[i])
		  begin
		     r_alu2_srcA_rdy[i] <= 1'b0;
		     r_alu2_srcB_rdy[i] <= 1'b0;
		     r_alu2_xso_rdy[i] <= 1'b0;
		  end
		else if(r_alu_sched2_valid[i])
		  begin
		     r_alu2_srcA_rdy[i] <= r_alu2_srcA_rdy[i] | t_alu2_srcA_match[i];
		     r_alu2_srcB_rdy[i] <= r_alu2_srcB_rdy[i] | t_alu2_srcB_match[i];
		     r_alu2_xso_rdy[i] <= r_alu2_xso_rdy[i] | t_alu2_xso_match[i];
		  end
	     end // always_ff@ (posedge clk)
	end // block: alu2_sched
   endgenerate

   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_alu_sched2_valid <= 'd0;
	  end
	else
	  begin
	     if(t_s2_alloc)
	       begin
		  r_alu_sched2_valid[t_alu2_alloc_ptr[`LG_INT_SCHED2_ENTRIES-1:0]] <= 1'b1;
		  r_alu_sched2_uops[t_alu2_alloc_ptr[`LG_INT_SCHED2_ENTRIES-1:0]] <= uq2;
	       end
	     if(t_alu2_entry_rdy != 'd0)
	       begin
		  r_alu_sched2_valid[t_alu2_select_ptr[`LG_INT_SCHED2_ENTRIES-1:0]] <= 1'b0;
	       end
	  end
     end // always_ff@ (posedge clk)

   /* the picked uop's high immediate: a second read of the wide-immediate table */
   logic [`M_WIDTH-17:0] r_int2_jmp_imm;
   always_ff@(posedge clk)
     begin
	int_uop2 <= t_picked_uop2;
	r_start_int2 <= reset ? 1'b0 : ((t_alu2_entry_rdy != 'd0) & !ds_done);
	r_int2_jmp_imm <= t_picked_uop2.rob_ptr[0] ? r_wit_jmp_odd[t_picked_uop2.rob_ptr[`LG_ROB_ENTRIES-1:1]] :
			  r_wit_jmp_even[t_picked_uop2.rob_ptr[`LG_ROB_ENTRIES-1:1]];
     end // always_ff@ (posedge clk)

   /* operands: RF read ports 6/7, or the value forwarded from a producer that was
    * writing back when this uop was picked (flag and data captured together) */
   logic r_fwd2_int_srcA, r_fwd2_int2_srcA, r_fwd2_mem_srcA;
   logic r_fwd2_int_srcB, r_fwd2_int2_srcB, r_fwd2_mem_srcB;
   logic [`M_WIDTH-1:0] r_fwd2_srcA_data, r_fwd2_srcB_data;
   logic [`M_WIDTH-1:0] t_srcA2, t_srcB2;
   always_comb
     begin
	t_srcA2 = (r_fwd2_int_srcA | r_fwd2_int2_srcA | r_fwd2_mem_srcA) ? r_fwd2_srcA_data : w_srcA2;
	t_srcB2 = (r_fwd2_int_srcB | r_fwd2_int2_srcB | r_fwd2_mem_srcB) ? r_fwd2_srcB_data : w_srcB2;
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_fwd2_int_srcA <= t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop2.srcA == t_iwb_dst);
	r_fwd2_int2_srcA <= w_alu2_wb && (t_picked_uop2.srcA == w_alu2_dst);
	r_fwd2_mem_srcA <= w_mem_rsp_int_valid && (t_picked_uop2.srcA == mem_rsp_dst_ptr);
	r_fwd2_int_srcB <= t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop2.srcB == t_iwb_dst);
	r_fwd2_int2_srcB <= w_alu2_wb && (t_picked_uop2.srcB == w_alu2_dst);
	r_fwd2_mem_srcB <= w_mem_rsp_int_valid && (t_picked_uop2.srcB == mem_rsp_dst_ptr);
	if(t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop2.srcA == t_iwb_dst))
	  begin
	     r_fwd2_srcA_data <= t_iwb_data;
	  end
	else if(w_alu2_wb && (t_picked_uop2.srcA == w_alu2_dst))
	  begin
	     r_fwd2_srcA_data <= w_alu2_result;
	  end
	else if(w_mem_rsp_int_valid && (t_picked_uop2.srcA == mem_rsp_dst_ptr))
	  begin
	     r_fwd2_srcA_data <= w_mem_rsp_int_data;
	  end
	if(t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop2.srcB == t_iwb_dst))
	  begin
	     r_fwd2_srcB_data <= t_iwb_data;
	  end
	else if(w_alu2_wb && (t_picked_uop2.srcB == w_alu2_dst))
	  begin
	     r_fwd2_srcB_data <= w_alu2_result;
	  end
	else if(w_mem_rsp_int_valid && (t_picked_uop2.srcB == mem_rsp_dst_ptr))
	  begin
	     r_fwd2_srcB_data <= w_mem_rsp_int_data;
	  end
     end // always_ff@ (posedge clk)

   /* execute: the main ALU's arms for the is_cheap_int uops, renamed */
   wire [31:0] w_s_op2_2 = int_uop2.srcB_valid ? t_srcB2[31:0] : {r_int2_jmp_imm[15:0], int_uop2.imm};
   wire [1:0]  w_xso_in2 = r_xso_prf[int_uop2.xsrc[`XSO]];
   wire [32:0] w_s_add2 = {1'b0, t_srcA2[31:0]} + {1'b0, w_s_op2_2};
   wire        w_s_add_v2 = (t_srcA2[31] == w_s_op2_2[31]) & (w_s_add2[31] != t_srcA2[31]);
   wire [31:0] w_p_subf2 = (~t_srcA2[31:0]) + w_s_op2_2 + 32'd1;
   wire [31:0] w_s_logic2 = (int_uop2.op == S_AND) ? (t_srcA2[31:0] & w_s_op2_2) :
			    (int_uop2.op == S_ANDN) ? (t_srcA2[31:0] & ~w_s_op2_2) :
			    (int_uop2.op == S_OR) ? (t_srcA2[31:0] | w_s_op2_2) :
			    (int_uop2.op == S_ORN) ? (t_srcA2[31:0] | ~w_s_op2_2) :
			    (int_uop2.op == S_XOR) ? (t_srcA2[31:0] ^ w_s_op2_2) :
			    (t_srcA2[31:0] ^ ~w_s_op2_2);
   wire [5:0]  w_p_sh2 = w_s_op2_2[5:0];
   wire [4:0]  w_p_rot_n2 = (int_uop2.op == P_RLWINM && int_uop2.srcB_valid) ? w_s_op2_2[4:0] : int_uop2.imm[14:10];
   wire [4:0]  w_p_mb2 = int_uop2.imm[9:5];
   wire [4:0]  w_p_me2 = int_uop2.imm[4:0];
   wire [63:0] w_p_rot2_2 = {t_srcA2[31:0], t_srcA2[31:0]} << w_p_rot_n2;
   wire [31:0] w_p_rot_2 = w_p_rot2_2[63:32];
   wire [31:0] w_p_mask_a2 = 32'hffffffff >> w_p_mb2;
   wire [31:0] w_p_mask_b2 = 32'hffffffff << (5'd31 - w_p_me2);
   wire [31:0] w_p_mask2 = (w_p_mb2 <= w_p_me2) ? (w_p_mask_a2 & w_p_mask_b2) : (w_p_mask_a2 | w_p_mask_b2);
   wire        w_p_slt2 = $signed(t_srcA2[31:0]) < $signed(w_s_op2_2);
   wire        w_p_sgt2 = $signed(t_srcA2[31:0]) > $signed(w_s_op2_2);
   wire        w_p_ult2 = t_srcA2[31:0] < w_s_op2_2;
   wire        w_p_ugt2 = t_srcA2[31:0] > w_s_op2_2;
   wire        w_p_eq2 = (t_srcA2[31:0] == w_s_op2_2);
   logic [5:0] t_p_clz2;
   always_comb
     begin
	t_p_clz2 = 6'd32;
	for(integer k = 0; k < 32; k = k + 1)
	  begin
	     if(t_srcA2[k])
	       begin
		  t_p_clz2 = 6'(31 - k);
	       end
	  end
     end // always_comb

   logic [3:0] t_icc_out2;
   always_comb
     begin
	t_result2 = 'd0;
	t_icc_out2 = 4'd0;
	t_wr_int_prf2 = 1'b0;
	t_alu_valid2 = 1'b0;
	case(int_uop2.op)
	  S_ADD:
	    begin
	       t_result2 = `M_WIDTH'(w_s_add2[31:0]);
	       t_icc_out2 = {w_s_add2[31], (w_s_add2[31:0] == 32'd0), w_s_add_v2, w_s_add2[32]};
	       t_wr_int_prf2 = int_uop2.dst_valid;
	       t_alu_valid2 = 1'b1;
	    end
	  S_AND, S_ANDN, S_OR, S_ORN, S_XOR, S_XNOR:
	    begin
	       t_result2 = `M_WIDTH'(w_s_logic2);
	       t_icc_out2 = {w_s_logic2[31], (w_s_logic2 == 32'd0), 2'b00};
	       t_wr_int_prf2 = int_uop2.dst_valid;
	       t_alu_valid2 = 1'b1;
	    end
	  P_SUBF:
	    begin
	       t_result2 = `M_WIDTH'(w_p_subf2);
	       t_wr_int_prf2 = int_uop2.dst_valid;
	       t_alu_valid2 = 1'b1;
	    end
	  P_NAND, P_NOR, P_SLW, P_SRW, P_CNTLZW, P_EXTSB, P_EXTSH, P_RLWINM, P_RLWIMI, P_REC:
	    begin
	       case(int_uop2.op)
		 P_NAND: t_result2 = `M_WIDTH'(~(t_srcA2[31:0] & w_s_op2_2));
		 P_NOR: t_result2 = `M_WIDTH'(~(t_srcA2[31:0] | w_s_op2_2));
		 P_SLW: t_result2 = w_p_sh2[5] ? 'd0 : `M_WIDTH'(t_srcA2[31:0] << w_p_sh2[4:0]);
		 P_SRW: t_result2 = w_p_sh2[5] ? 'd0 : `M_WIDTH'(t_srcA2[31:0] >> w_p_sh2[4:0]);
		 P_CNTLZW: t_result2 = `M_WIDTH'(t_p_clz2);
		 P_EXTSB: t_result2 = `M_WIDTH'({{24{t_srcA2[7]}}, t_srcA2[7:0]});
		 P_EXTSH: t_result2 = `M_WIDTH'({{16{t_srcA2[15]}}, t_srcA2[15:0]});
		 P_RLWINM: t_result2 = `M_WIDTH'(w_p_rot_2 & w_p_mask2);
		 P_RLWIMI: t_result2 = `M_WIDTH'((w_p_rot_2 & w_p_mask2) | (w_s_op2_2 & ~w_p_mask2));
		 default: t_result2 = `M_WIDTH'(t_srcA2[31:0]);   /* P_REC: CR0 below */
	       endcase
	       t_wr_int_prf2 = int_uop2.dst_valid;
	       t_alu_valid2 = 1'b1;
	    end
	  P_CMP, P_CMPL:
	    begin
	       /* SO from the XSO source */
	       t_icc_out2 = (int_uop2.op == P_CMP) ? {w_p_slt2, w_p_sgt2, w_p_eq2, w_xso_in2[1]} :
			    {w_p_ult2, w_p_ugt2, w_p_eq2, w_xso_in2[1]};
	       t_result2 = 'd0;
	       t_wr_int_prf2 = int_uop2.dst_valid;   /* the flag rides the dummy register's write */
	       t_alu_valid2 = 1'b1;
	    end
	  default:
	    begin
	    end
	endcase // case (int_uop2.op)
	/* a record form: CR0 of the result with the XSO source's SO (no OE here) */
	t_icc_out2 = int_uop2.ppc[`PPC_REC] ? cr0_of(t_result2[31:0], w_xso_in2[1]) : t_icc_out2;
     end // always_comb

   always_comb
     begin
	w_alu2_wb = r_start_int2 && t_wr_int_prf2 && (int_uop2.dst != 'd0);
	w_alu2_dst = int_uop2.dst;
	w_alu2_result = t_result2;
	w_alu2_flags = r_start_int2 && t_wr_int_prf2 && int_uop2.flags_dst_valid;
	w_alu2_icc_dst = int_uop2.icc_dst;
	w_alu2_icc = t_icc_out2;
     end // always_comb

   /* ROB completion port 3: completes only (no fault, no branch); data is the
    * result, the field port 1 writes */
   always_ff@(posedge clk)
     begin
	complete_valid_3 <= reset ? 1'b0 : (r_start_int2 && t_alu_valid2);
	complete_bundle_3 <= '0;
	complete_bundle_3.rob_ptr <= int_uop2.rob_ptr;
	complete_bundle_3.complete <= t_alu_valid2;
	complete_bundle_3.data <= `MEM_WIDTH'(t_result2);
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && r_start_int2 && !t_alu_valid2)
	  begin
	     $display("[ALU2] cyc=%0d op %0d at pc %x is not a cheap op", r_cycle, int_uop2.op, int_uop2.pc);
	     $stop;
	  end
     end
`endif
`else
   always_comb
     begin
	w_alu2_wb = 1'b0;
	w_alu2_dst = 'd0;
	w_alu2_result = 'd0;
	w_alu2_flags = 1'b0;
	w_alu2_icc_dst = 'd0;
	w_alu2_icc = 4'd0;
	complete_valid_3 = 1'b0;
	complete_bundle_3 = '0;
     end // always_comb
`endif // SECOND_EXEC_PORT

   always_comb
     begin
	t_cf_we = 8'd0;
	t_cso_we = 1'b0;
	t_cso_val = w_cso;
	for(integer k = 0; k < 8; k = k + 1)
	  begin
	     t_cf_val[k] = 4'd0;
	  end
	if(r_start_int & !ds_done & int_uop.serializing_op)
	  begin
	     case(int_uop.op)
	       P_MTCRF:
		 begin
		    for(integer k = 0; k < 8; k = k + 1)
		      begin
			 t_cf_we[k] = int_uop.imm[7-k];
			 t_cf_val[k] = 4'(t_srcA[31:0] >> (28 - 4*k));
		      end
		 end
	       P_CRLOG_SER:
		 begin
		    t_cf_we[w_cr_ser_bf] = 1'b1;
		    t_cf_val[w_cr_ser_bf] = w_cr_ser_r ? (w_cflag[w_cr_ser_bf] | w_cr_ser_bit) :
					    (w_cflag[w_cr_ser_bf] & ~w_cr_ser_bit);
		 end
	       default:
		 begin
		    /* divwo / divwuo by 0 (done in the ALU): OV, SO */
		    if(int_uop.ppc[`PPC_OE] && w_oe_div0)
		      begin
			 t_cso_we = 1'b1;
			 t_cso_val = 2'b11;
			 if(int_uop.ppc[`PPC_RC])
			   begin
			      t_cf_we[0] = 1'b1;
			      t_cf_val[0] = cr0_of(t_result[31:0], 1'b1);
			   end
		      end
		 end
	     endcase // case (int_uop.op)
	  end
	/* mullwo / divwo / divwuo completing */
	if((w_mul_wb & r_oe_mul) | (w_div_wb & r_oe_div))
	  begin
	     t_cso_we = 1'b1;
	     t_cso_val = {w_cso[1] | w_oe_unit_ov, w_oe_unit_ov};
	     if(r_oe_rc)
	       begin
		  t_cf_we[0] = 1'b1;
		  t_cf_val[0] = cr0_of(t_iwb_data[31:0], w_cso[1] | w_oe_unit_ov);
	       end
	  end
	/* somerset FP: mcrfs, and a single-cycle FP op's record form (CR1 = the
	 * new FPSCR[0:3]); both serialize */
	if(r_fp_iss_valid && (r_fp_iss_uop.op == PF_MCRFS))
	  begin
	     t_cf_we[r_fp_iss_uop.imm[2:0]] = 1'b1;
	     t_cf_val[r_fp_iss_uop.imm[2:0]] = w_mcrfs_v;
	  end
	if(r_fp_iss_valid && w_iss_is_sc && r_fp_iss_uop.serializing_op && r_fp_iss_uop.ppc[`PPC_RC] &&
	   (w_iss_kind == PFK_NONE))
	  begin
	     t_cf_we[1] = 1'b1;
	     t_cf_val[1] = t_fpscr_new[31:28];
	  end
	/* an FP op with an FPSCR effect: its record form at completion */
	if(w_fp_cmpl_valid && w_fpc_rc)
	  begin
	     t_cf_we[1] = 1'b1;
	     t_cf_val[1] = w_fpc_fpscr[31:28];
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_oe_mul <= 1'b0;
	     r_oe_div <= 1'b0;
	     r_oe_rc <= 1'b0;
	  end
	else
	  begin
	     /* a serializing mullwo / divwo / divwuo: OV at its completion */
	     if(r_start_int & !ds_done & int_uop.serializing_op & int_uop.ppc[`PPC_OE] &
		(t_start_mul | t_start_div))
	       begin
		  r_oe_mul <= t_start_mul;
		  r_oe_div <= t_start_div;
		  r_oe_rc <= int_uop.ppc[`PPC_RC];
	       end
	     else if(w_mul_wb | w_div_wb)
	       begin
		  r_oe_mul <= 1'b0;
		  r_oe_div <= 1'b0;
	       end
	  end
     end // always_ff@ (posedge clk)


   /* base + offset, where the offset is the index GPR for the ENABLE_MIPS4 indexed FP
    * loads/stores (decode_mips.sv COP1X: index in srcC, imm 0) and the sign-extended
    * immediate otherwise.  A 2:1 select on a registered bit in front of a two-input add:
    * a three-input (carry-save) add here cost ~2.7 ns in front of the DTLB match
    * (henry 5aa9462e, WNS +5.016 -> +2.309 at 50 MHz).  index = $0 -> srcC_valid = 0 ->
    * imm, which is 0 for these ops. */
`ifdef ENABLE_INT_SRCC
   wire [`M_WIDTH-1:0] w_mem_off = mem_uq.srcC_valid ? t_mem_srcC : {{E_BITS{mem_uq.imm[15]}},mem_uq.imm};
`else
   wire [`M_WIDTH-1:0] w_mem_off = {{E_BITS{mem_uq.imm[15]}},mem_uq.imm};
`endif
   wire [`M_WIDTH-1:0] w_agu_sum = t_mem_srcA + w_mem_off;
   /* dcbz: word imm[4:2] (core.sv's sequencer) of the 32-byte block; below the
    * page offset, so off the DTLB path */
   wire [`M_WIDTH-1:0] w_agu_ea = mem_uq.ppc[`PPC_DCBZ] ? {w_agu_sum[`M_WIDTH-1:5], mem_uq.imm[4:2], 2'b00} : w_agu_sum;
   /* MSR[LE] (uop.ppc PPC_LE, PEM 3.1.4): an access of n bytes goes to
    * EA ^ (8 - n), a doubleword as is; one not naturally aligned, and any access
    * of lmw/stmw or a string op (PPC_LEX), takes the alignment exception with
    * DAR = the EA as computed (interpret.cc le_ea) */
   wire w_le_b = (mem_uq.op == LB) | (mem_uq.op == LBU) | (mem_uq.op == SB);
   wire w_le_h = (mem_uq.op == LH) | (mem_uq.op == LHU) | (mem_uq.op == SH);
   wire w_le_w = (mem_uq.op == LW) | (mem_uq.op == SW) | (mem_uq.op == LWC1) | (mem_uq.op == SWC1);
   wire w_le_d = (mem_uq.op == LDC1) | (mem_uq.op == SDC1);
   wire w_le_mis = (w_le_h & w_agu_ea[0]) | (w_le_w & (w_agu_ea[1:0] != 2'd0)) | (w_le_d & (w_agu_ea[2:0] != 3'd0));
   wire w_le_fault = mem_uq.ppc[`PPC_LE] & (w_le_b | w_le_h | w_le_w | w_le_d) &
		     (w_le_mis | mem_uq.ppc[`PPC_LEX]);
   wire [2:0] w_le_x = w_le_b ? 3'd7 : w_le_h ? 3'd6 : w_le_w ? 3'd4 : 3'd0;
   wire [`M_WIDTH-1:0] w_agu = (mem_uq.ppc[`PPC_LE] & !w_le_fault) ?
			      {w_agu_ea[`M_WIDTH-1:3], w_agu_ea[2:0] ^ w_le_x} : w_agu_ea;
   /* somerset: a store that crosses the 16-byte line: two commits (the l1d's
    * split_hi), after the first drains */
   wire w_split_st = !w_le_fault & (((mem_uq.op == SW) & !mem_uq.ppc[`PPC_RESV] & (w_agu[3:0] > 4'd12)) |
				    ((mem_uq.op == SDC1) & (w_agu[3:0] > 4'd8)) |
				    ((mem_uq.op == SH) & (w_agu[3:0] == 4'd15)));


   /* mfc1's FP source is the registered FP read r_fp_rd_srcB (aligned with mem_uq).
    * mfc1 (FP src -> address/mem-pop) gates the address pop on its FP source; FP stores
    * read the FP PRF through the store-data queue instead, so they don't gate here. */


   always_comb
     begin
	/* uq -> scheduler whenever a slot is free (rv64core) */
	t_pop_mem_uq = (!t_mem_uq_empty) && ((&(r_mem_sched_valid | ~MEM_SCHED_USABLE)) == 1'b0) && !t_flash_clear;

     end


   /* ---------------- LSU ----------------
    * Entry classes (by op at allocation):
    *   simple load (r_mem_sched_ld): held from issue until its data returns; a
    *     block parks it (code in r_mem_sched_blk) until its wake condition.
    *   plain store (r_mem_sched_st): address pass at issue (translate + fault +
    *     ROB ack; PA/mask land in the l1d store buffer), data captured separately
    *     when its source is ready, held until it retires, then committed oldest
    *     store first and freed when the l1d has written it.
    *   strict (everything else: LL/SC, SWL/SWR/SDL/SDR, LWL/LWR/LDL/LDR, CACHE,
    *     TLBP, GPR<->FPR moves): issues only when every older entry is gone and
    *     leaves at issue (today's l1d paths) -- except CACHE hit ops
    *     (r_mem_sched_ser), which are fully serializing: they also hold their
    *     entry (and so everything younger) until the l1d answers that the line
    *     op is done; the l1d admits them only at the ROB head.
    * Ordering: an entry may issue only when no older entry is "pending" (a strict
    * op, or a store whose address pass has not issued), so every older store has
    * its PA in the store buffer before a load reaches the l1d, and a load never
    * passes a strict op.  Among eligible entries the oldest issues (ALU select). */
   generate
      for(genvar i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	begin : mem_rdy
	   always_comb
	     begin
		t_mem_entry_rdy[i] = r_mem_sched_valid[i] && !r_mem_sched_issued[i] && (r_mem_sched_blk[i] == BLK_NONE) &&
				     (!r_mem_sched_mg[i] || r_mem_sched_sd_ok[i]) &&
				     !(mem_q_next_full||mem_q_full) && !t_flash_clear &&
				     (r_mem_sched_uops[i].srcA_valid ?
				      (!r_prf_inflight[r_mem_sched_uops[i].srcA] |
				       (t_iwb && (t_iwb_dst != 'd0) && (r_mem_sched_uops[i].srcA == t_iwb_dst)) |
				       (w_alu2_wb && (r_mem_sched_uops[i].srcA == w_alu2_dst)) |
				       (w_mem_rsp_int_valid && (r_mem_sched_uops[i].srcA == mem_rsp_dst_ptr))) : 1'b1) &&
`ifdef ENABLE_INT_SRCC
				     /* indexed FP load/store: the index (srcC) too */
				     (r_mem_sched_uops[i].srcC_valid ?
				      (!r_prf_inflight[r_mem_sched_uops[i].srcC] |
				       (t_iwb && (t_iwb_dst != 'd0) && (r_mem_sched_uops[i].srcC == t_iwb_dst)) |
				       (w_alu2_wb && (r_mem_sched_uops[i].srcC == w_alu2_dst)) |
				       (w_mem_rsp_int_valid && (r_mem_sched_uops[i].srcC == mem_rsp_dst_ptr))) : 1'b1) &&
`endif
				     ((r_mem_sched_uops[i].fp_srcB_valid && !r_mem_sched_uops[i].is_store) ?
				      !r_fp_prf_inflight[r_mem_sched_uops[i].srcB[`LG_FP_PRF_ENTRIES-1:0]] : 1'b1);
		t_mem_elig[i] = t_mem_entry_rdy[i] &
				((t_mem_strict[i] | r_mem_sched_old1[i]) ? ((|r_mem_sched_matrix[i]) == 1'b0) :
				 ((|(r_mem_sched_matrix[i] & t_mem_pending)) == 1'b0));
		/* retired store, no older store still to commit, data in the l1d: commit
		 * it (commits stay in program order through the exec mem_q and the MQ,
		 * so they pipeline back to back) */
		t_mem_cmt_rdy[i] = t_mem_st_live[i] && r_mem_sched_ret[i] && r_mem_sched_sd_ok[i] && !r_mem_sched_cmt[i] &&
				   ((|(r_mem_sched_matrix[i] & t_mem_st_live & ~t_mem_cmt_all)) == 1'b0) &&
				   !(mem_q_next_full||mem_q_full);
		/* store data source ready (read through the store-data PRF port) */
		t_mem_sd_rdy[i] = (t_mem_st_live[i] || (r_mem_sched_valid[i] && r_mem_sched_mg[i])) &&
				  !r_mem_sched_sd_sel[i] && !t_flash_clear &&
				  (r_mem_sched_uops[i].fp_srcB_valid ? !r_fp_prf_inflight[r_mem_sched_uops[i].srcB[`LG_FP_PRF_ENTRIES-1:0]] :
				   r_mem_sched_uops[i].srcB_valid ? !r_prf_inflight[r_mem_sched_uops[i].srcB] : 1'b1);
		t_mem_st_retire[i] = t_mem_st_live[i] && r_mem_sched_issued[i] && !r_mem_sched_ret[i] &&
				     ((retired_rob_ptr_valid && (r_mem_sched_uops[i].rob_ptr == retired_rob_ptr)) ||
				      (retired_rob_ptr_two_valid && (r_mem_sched_uops[i].rob_ptr == retired_rob_ptr_two)));
		/* LSU-owned blocks release when the stores they wait on have drained (or,
		 * for BLK_SB_DATA, have their data); the wait mask drops freed slots */
		t_blk_release[i] = ((r_mem_sched_blk[i] == BLK_UNCACHEABLE) &&
				    (nonspec_rob_ptr_valid && (nonspec_rob_ptr == r_mem_sched_uops[i].rob_ptr))) ||
				   ((r_mem_sched_blk[i] == BLK_SB_CONFLICT) && ((r_mem_sched_blk_st[i] & ~t_mem_free_entry) == 'd0)) ||
				   ((r_mem_sched_blk[i] == BLK_TLB) && !mem_tlb_busy) ||
				   ((r_mem_sched_blk[i] == BLK_SB_DATA) &&
				    ((r_mem_sched_blk_st[i] & ~t_mem_free_entry & ~r_mem_sched_sd_ok) == 'd0));
	     end // always_comb
	   assign w_mem_sched_oldest_ready[i] = t_mem_elig[i] & (~(|(t_mem_elig & r_mem_sched_matrix[i])));
	end // block: mem_rdy
   endgenerate

   find_lowest_set_bit#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_alloc( .in(~r_mem_sched_valid & MEM_SCHED_USABLE),
								   .y(t_mem_sched_alloc_ptr));
   find_lowest_set_bit#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_select( .in(w_mem_sched_oldest_ready),
								    .y(t_mem_sched_pick_ptr));
   find_lowest_set_bit#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_cmt( .in(t_mem_cmt_rdy),
								      .y(t_mem_cmt_ptr));
   find_lowest_set_bit#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_sd( .in(t_mem_sd_rdy),
								     .y(t_mem_sd_ptr));

   assign lsu_st_pending = |(r_mem_sched_valid & r_mem_sched_st);

   /* restart color (rv64core's r_restart_counter, 1 bit) */
   always_ff@(posedge clk)
     begin
	r_restart_color <= reset ? 1'b0 : (restart_complete ? !r_restart_color : r_restart_color);
     end
   assign restart_color = r_restart_color;

   /* colors still on their way to the l1d: the AGU stage and the request FIFO
    * (commits are never dead, so their color does not matter) */
   always_comb
     begin
	logic [`LG_MQ_ENTRIES:0] t_cnt, t_p;
	mem_color_pending = 2'd0;
	if(r_mem_ready && !r_mem_uq_commit)
	  begin
	     mem_color_pending[r_mem_uq_color] = 1'b1;
	  end
	t_cnt = r_mq_tail_ptr - r_mq_head_ptr;
	for(integer i = 0; i < N_MQ_ENTRIES; i = i + 1)
	  begin
	     t_p = r_mq_head_ptr + i[`LG_MQ_ENTRIES:0];
	     if((i < t_cnt) && !r_mem_q[t_p[`LG_MQ_ENTRIES-1:0]].commit)
	       begin
		  mem_color_pending[r_mem_q[t_p[`LG_MQ_ENTRIES-1:0]].restart_id] = 1'b1;
	       end
	  end
     end // always_comb

   /* entry classes (registered state only) */
   always_comb
     begin
	t_mem_strict = r_mem_sched_valid & ~r_mem_sched_ld & ~r_mem_sched_st;
	t_mem_st_live = r_mem_sched_valid & r_mem_sched_st;
	t_mem_cmt_all = r_mem_sched_cmt & (~r_mem_sched_sp | r_mem_sched_ph);
	/* an old1 op (an SRMMU register access) holds back everything younger until it is answered */
	t_mem_pending = t_mem_strict | (r_mem_sched_valid & r_mem_sched_old1) | (t_mem_st_live & ~r_mem_sched_issued);
     end // always_comb

   always_comb
     begin
	/* one issue per cycle into the mem pipe: loads/address passes first (a
	 * commit is off the critical path; when the LSU fills with retired stores
	 * nothing else is ready, so commits cannot starve) */
	t_mem_issue_addr = |w_mem_sched_oldest_ready;
	t_mem_issue_cmt = (|t_mem_cmt_rdy) & !t_mem_issue_addr;
	t_mem_issue = t_mem_issue_cmt | t_mem_issue_addr;
	t_mem_sched_select_ptr = t_mem_issue_cmt ? t_mem_cmt_ptr : t_mem_sched_pick_ptr;
	t_picked_mem_uop = r_mem_sched_uops[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	/* store / merge-load data capture: the store-data PRF read port (port 3) */
	t_sd_go = |t_mem_sd_rdy;
	t_sd_src = r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].srcB;
	t_mem_alloc_entry = 'd0;
	t_mem_select_entry = 'd0;
	if(t_pop_mem_uq)
	  begin
	     t_mem_alloc_entry[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_mem_issue)
	  begin
	     t_mem_select_entry[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	/* freed: a strict op at issue, a simple load at its data response, a plain
	 * store when the l1d has written it */
	t_mem_free_entry = t_mem_select_entry & t_mem_strict & ~r_mem_sched_ser & {N_MEM_SCHED_ENTRIES{t_mem_issue_addr}};
	if(mem_rsp_valid && mem_rsp_lsu_hold && !mem_rsp_partial &&
	   (r_mem_sched_ld[mem_rsp_lsu_idx] | r_mem_sched_ser[mem_rsp_lsu_idx]))
	  begin
	     t_mem_free_entry[mem_rsp_lsu_idx] = 1'b1;
	  end
	if(mem_st_done_valid && !(r_mem_sched_sp[mem_st_done_idx] && !r_mem_sched_ph[mem_st_done_idx]))
	  begin
	     t_mem_free_entry[mem_st_done_idx] = 1'b1;
	  end
	t_mem_free_entry = t_mem_free_entry & r_mem_sched_valid;
	t_mem_sched_mask_valid = r_mem_sched_valid & (~t_mem_free_entry);
	/* merging partial loads read memory like any load; their old register is
	 * captured into the entry's store-buffer data slot before they issue.  No
	 * SPARC integer load merges (MIPS LWL/LWR did); kept for the FP singles
	 * that land in half of a 64-bit FP register. */
	t_mem_uq_merge = 1'b0;
	/* lda/sta to a non-memory ASI (SRMMU registers, flushes, module registers,
	 * cache diagnostics) go the same way: held, oldest, performed by the l1d at
	 * the ROB head (a store's data captured first) */
	t_mem_uq_mmureg = !asi_is_memory(t_mem_uq.asi);
	/* and stwcx.: the l1d decides and writes it in one pass, once every older
	 * store is written */
	t_mem_uq_stcx = t_mem_uq.ppc[`PPC_RESV] & is_lsu_store(t_mem_uq.op);
	t_mem_uq_generic_load = (t_mem_uq.op == LW) |
				(t_mem_uq.op == LB) | (t_mem_uq.op == LBU) |
				(t_mem_uq.op == LH) | (t_mem_uq.op == LHU) |
				(t_mem_uq.op == LWC1) |
				(t_mem_uq.op == LDC1) | t_mem_uq_merge | t_mem_uq_mmureg | t_mem_uq_stcx;
	t_mem_uq_plain_store = is_lsu_store(t_mem_uq.op) & !t_mem_uq_mmureg & !t_mem_uq_stcx;
	/* CACHE hit-type line ops (held until the l1d answers): none yet (the MIPS
	 * CH* ops are gone; PowerPC dcbf/dcbst/dcbi would be these) */
	t_mem_uq_serial = 1'b0;
	/* issue only as the oldest op */
	t_mem_uq_old1 = t_mem_uq_mmureg | t_mem_uq_stcx;
     end // always_comb

   /* LSU state next-values */
   always_comb
     begin
	n_mem_sched_valid = r_mem_sched_valid;
	n_mem_sched_ld = r_mem_sched_ld;
	n_mem_sched_st = r_mem_sched_st;
	n_mem_sched_ser = r_mem_sched_ser;
	n_mem_sched_old1 = r_mem_sched_old1;
	n_mem_sched_mg = r_mem_sched_mg;
	n_mem_sched_issued = r_mem_sched_issued;
	n_mem_sched_ph = r_mem_sched_ph;
	n_mem_sched_sp = r_mem_sched_sp;
	n_mem_sched_xa = r_mem_sched_xa;
	n_mem_sched_sd_sel = r_mem_sched_sd_sel;
	n_mem_sched_sd_ok = r_mem_sched_sd_ok;
	n_mem_sched_ret = r_mem_sched_ret | t_mem_st_retire;
	n_mem_sched_cmt = r_mem_sched_cmt;
	n_mem_sched_ep = r_mem_sched_ep;
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     n_mem_sched_blk[i] = t_blk_release[i] ? BLK_NONE : r_mem_sched_blk[i];
	     n_mem_sched_blk_st[i] = r_mem_sched_blk_st[i] & ~t_mem_free_entry;
	     n_mem_sched_ep_snap[i] = r_mem_sched_ep_snap[i];
	     n_mem_sched_matrix[i] = t_mem_alloc_entry[i] ? t_mem_sched_mask_valid :
				     (r_mem_sched_matrix[i] & ~t_mem_free_entry);
	  end
	if(t_pop_mem_uq)
	  begin
	     n_mem_sched_valid[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	     n_mem_sched_ld[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_generic_load;
	     n_mem_sched_st[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_plain_store;
	     n_mem_sched_ser[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_serial;
	     n_mem_sched_old1[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_old1;
	     n_mem_sched_mg[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_merge |
										    (t_mem_uq_mmureg & is_lsu_store(t_mem_uq.op)) | t_mem_uq_stcx;
	     n_mem_sched_ep[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = !r_mem_sched_ep[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	  end
	if(t_mem_issue_addr)
	  begin
	     n_mem_sched_issued[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	     n_mem_sched_ep_snap[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = r_mem_sched_ep;
	  end
	if(t_mem_issue_cmt)
	  begin
	     n_mem_sched_cmt[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_sd_go)
	  begin
	     n_mem_sched_sd_sel[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(r_sd_go)
	  begin
	     n_mem_sched_sd_ok[r_sd_idx] = 1'b1;
	  end
	/* a crossing store's address pass */
	if(r_mem_ready && !r_mem_uq_commit && w_split_st)
	  begin
	     n_mem_sched_sp[r_mem_uq_lsu_idx] = 1'b1;
	  end
	/* its first half written: commit again, as the second */
	if(mem_st_done_valid && r_mem_sched_sp[mem_st_done_idx] && !r_mem_sched_ph[mem_st_done_idx])
	  begin
	     n_mem_sched_ph[mem_st_done_idx] = 1'b1;
	     n_mem_sched_cmt[mem_st_done_idx] = 1'b0;
	  end
	/* a split load's first half answered: replay as the second half (a
	 * crossing store's first address pass: as its second, xa) */
	if(mem_rsp_valid && mem_rsp_partial)
	  begin
	     n_mem_sched_issued[mem_rsp_lsu_idx] = 1'b0;
	     if(r_mem_sched_st[mem_rsp_lsu_idx])
	       begin
		  n_mem_sched_xa[mem_rsp_lsu_idx] = 1'b1;
	       end
	     else
	       begin
		  n_mem_sched_ph[mem_rsp_lsu_idx] = 1'b1;
	       end
	     /* the first half may have been answered from the miss queue after a
	      * cache-owned block (BLK_MISS): that answer is its wake */
	     n_mem_sched_blk[mem_rsp_lsu_idx] = BLK_NONE;
	  end
	if(mem_blk_valid)
	  begin
	     n_mem_sched_issued[mem_rsp_lsu_idx] = 1'b0;
	     n_mem_sched_blk[mem_rsp_lsu_idx] = mem_blk_code;
	     /* LSU-owned: the stores to wait on, minus any drained (or slot reused)
	      * since the l1d compared */
	     n_mem_sched_blk_st[mem_rsp_lsu_idx] = mem_blk_st & t_mem_st_live & ~t_mem_free_entry &
						   r_mem_sched_matrix[mem_rsp_lsu_idx];
	  end
	if(mem_wake_valid)
	  begin
	     n_mem_sched_blk[mem_rsp_lsu_idx] = BLK_NONE;
	  end
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(t_mem_free_entry[i])
	       begin
		  n_mem_sched_valid[i] = 1'b0;
		  n_mem_sched_ld[i] = 1'b0;
		  n_mem_sched_st[i] = 1'b0;
		  n_mem_sched_ser[i] = 1'b0;
		  n_mem_sched_old1[i] = 1'b0;
		  n_mem_sched_mg[i] = 1'b0;
		  n_mem_sched_issued[i] = 1'b0;
		  n_mem_sched_ph[i] = 1'b0;
		  n_mem_sched_sp[i] = 1'b0;
		  n_mem_sched_xa[i] = 1'b0;
		  n_mem_sched_sd_sel[i] = 1'b0;
		  n_mem_sched_sd_ok[i] = 1'b0;
		  n_mem_sched_ret[i] = 1'b0;
		  n_mem_sched_cmt[i] = 1'b0;
		  n_mem_sched_blk[i] = BLK_NONE;
		  n_mem_sched_blk_st[i] = 'd0;
	       end
	  end
	/* flush: everything speculative goes; retired stores are committed state and
	 * stay (they keep draining through the flush) */
	t_mem_survive = n_mem_sched_valid & n_mem_sched_st & n_mem_sched_ret;
	if(t_flash_clear)
	  begin
	     n_mem_sched_valid = t_mem_survive;
	     n_mem_sched_ld = 'd0;
	     n_mem_sched_ser = 'd0;
	     n_mem_sched_old1 = n_mem_sched_old1 & t_mem_survive;
	     n_mem_sched_mg = 'd0;
	     n_mem_sched_st = t_mem_survive;
	     n_mem_sched_issued = n_mem_sched_issued & t_mem_survive;
	     n_mem_sched_ph = n_mem_sched_ph & t_mem_survive;
	     n_mem_sched_sp = n_mem_sched_sp & t_mem_survive;
	     n_mem_sched_xa = n_mem_sched_xa & t_mem_survive;
	     n_mem_sched_sd_sel = n_mem_sched_sd_sel & t_mem_survive;
	     n_mem_sched_sd_ok = n_mem_sched_sd_ok & t_mem_survive;
	     n_mem_sched_ret = n_mem_sched_ret & t_mem_survive;
	     n_mem_sched_cmt = n_mem_sched_cmt & t_mem_survive;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  n_mem_sched_blk[i] = BLK_NONE;
		  n_mem_sched_blk_st[i] = 'd0;
		  n_mem_sched_matrix[i] = n_mem_sched_matrix[i] & t_mem_survive;
	       end
	  end
	/* unusable slots stay invalid: a constant synthesis can see */
	n_mem_sched_valid = n_mem_sched_valid & MEM_SCHED_USABLE;
     end // always_comb

   /* somerset: a split load's first-half bytes, sent back with its second half */
   always_ff@(posedge clk)
     begin
	if(mem_rsp_valid && mem_rsp_partial)
	  begin
	     r_mem_sched_part[mem_rsp_lsu_idx] <= mem_rsp_load_data[31:0];
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mem_sched_valid <= 'd0;
	     r_mem_sched_ld <= 'd0;
	     r_mem_sched_st <= 'd0;
	     r_mem_sched_ser <= 'd0;
	     r_mem_sched_old1 <= 'd0;
	     r_mem_sched_mg <= 'd0;
	     r_mem_sched_issued <= 'd0;
	     r_mem_sched_ph <= 'd0;
	     r_mem_sched_sp <= 'd0;
	     r_mem_sched_xa <= 'd0;
	     r_mem_sched_sd_sel <= 'd0;
	     r_mem_sched_sd_ok <= 'd0;
	     r_mem_sched_ret <= 'd0;
	     r_mem_sched_cmt <= 'd0;
	     r_mem_sched_ep <= 'd0;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  r_mem_sched_blk[i] <= BLK_NONE;
		  r_mem_sched_blk_st[i] <= 'd0;
		  r_mem_sched_ep_snap[i] <= 'd0;
		  r_mem_sched_matrix[i] <= 'd0;
	       end
	  end
	else
	  begin
	     r_mem_sched_valid <= n_mem_sched_valid;
	     r_mem_sched_ld <= n_mem_sched_ld;
	     r_mem_sched_st <= n_mem_sched_st;
	     r_mem_sched_ser <= n_mem_sched_ser;
	     r_mem_sched_old1 <= n_mem_sched_old1;
	     r_mem_sched_mg <= n_mem_sched_mg;
	     r_mem_sched_issued <= n_mem_sched_issued;
	     r_mem_sched_ph <= n_mem_sched_ph;
	     r_mem_sched_sp <= n_mem_sched_sp;
	     r_mem_sched_xa <= n_mem_sched_xa;
	     r_mem_sched_sd_sel <= n_mem_sched_sd_sel;
	     r_mem_sched_sd_ok <= n_mem_sched_sd_ok;
	     r_mem_sched_ret <= n_mem_sched_ret;
	     r_mem_sched_cmt <= n_mem_sched_cmt;
	     r_mem_sched_ep <= n_mem_sched_ep;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  r_mem_sched_blk[i] <= n_mem_sched_blk[i];
		  r_mem_sched_blk_st[i] <= n_mem_sched_blk_st[i];
		  r_mem_sched_ep_snap[i] <= n_mem_sched_ep_snap[i];
		  r_mem_sched_matrix[i] <= n_mem_sched_matrix[i];
	       end
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_pop_mem_uq)
	  begin
	     r_mem_sched_uops[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= t_mem_uq;
	  end
     end // always_ff@ (posedge clk)

   /* store data capture: read at t (store-data PRF port), write the l1d store
    * buffer at t+1 -- which is also the ROB's store-data-complete (retire gate) */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_sd_go <= 1'b0;
	  end
	else
	  begin
	     r_sd_go <= t_sd_go;
	  end
	r_sd_idx <= t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0];
	r_sd_fp <= r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].fp_srcB_valid;
	/* stfs narrows the double (stfiwx, PPC_FRAW, stores the low word as is) */
	r_sd_fp_cvt <= (r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].op == SWC1) &
		       !r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].ppc[`PPC_FRAW];
	r_sd_zero <= !(r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].fp_srcB_valid |
		       r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].srcB_valid);
	r_sd_rob <= r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].rob_ptr;
	r_sd_brx <= !r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].ppc[`PPC_BRX] ? 2'd0 :
		    (r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].op == SH) ? 2'd2 : 2'd1;
     end // always_ff@ (posedge clk)

   always_comb
     begin
	lsu_sb.live = t_mem_st_live;
	lsu_sb.epoch = r_mem_sched_ep;
	lsu_sb.data_ok = r_mem_sched_sd_ok;
	for(integer j = 0; j < N_MEM_SCHED_ENTRIES; j = j + 1)
	  begin
	     lsu_sb.matrix[j*N_MEM_SCHED_ENTRIES +: N_MEM_SCHED_ENTRIES] = r_mem_sched_matrix[j];
	  end
	lsu_sb.retired_pending = |(t_mem_st_live & r_mem_sched_ret);
	lsu_sb.data_valid = r_sd_go;
	lsu_sb.data_idx = r_sd_idx;
`ifdef VERILATOR
	for(integer j = 0; j < N_MEM_SCHED_ENTRIES; j = j + 1)
	  begin
	     lsu_sb.owner[j*32 +: 32] = r_mem_sched_aid[j];
	  end
`endif
	/* stfs: the double narrowed to a single (fp_ppc.vh), placed low for MEM_SW */
	lsu_sb.data = r_sd_zero ? 64'd0 :
		      r_sd_fp ? (r_sd_fp_cvt ? {32'd0, ppc_dbl_to_sgl(r_fp_rd_dq)} : r_fp_rd_dq) :
		      (r_sd_brx == 2'd1) ? {32'd0, w_mem_srcB[7:0], w_mem_srcB[15:8], w_mem_srcB[23:16], w_mem_srcB[31:24]} :
		      (r_sd_brx == 2'd2) ? {48'd0, w_mem_srcB[7:0], w_mem_srcB[15:8]} :
		      64'(w_mem_srcB);
     end // always_comb

`ifdef LSU_TRACE
   always_ff@(negedge clk)
     begin
	if(mem_blk_valid)
	  begin
	     $display("[LSU] cyc=%0d blk idx=%0d code=%0d rob=%0d st=%b", r_cycle, mem_rsp_lsu_idx, mem_blk_code, mem_rsp_rob_ptr, mem_blk_st);
	  end
	if(mem_wake_valid)
	  begin
	     $display("[LSU] cyc=%0d wake idx=%0d", r_cycle, mem_rsp_lsu_idx);
	  end
	if(t_mem_issue)
	  begin
	     $display("[LSU] cyc=%0d %s idx=%0d rob=%0d pc=%x", r_cycle, t_mem_issue_cmt ? "commit" : "issue",
		      t_mem_sched_select_ptr, t_picked_mem_uop.rob_ptr, t_picked_mem_uop.pc);
	  end
	if(mem_st_done_valid)
	  begin
	     $display("[LSU] cyc=%0d st_done idx=%0d", r_cycle, mem_st_done_idx);
	  end
	if(r_sd_go)
	  begin
	     $display("[LSU] cyc=%0d sdata idx=%0d data=%x", r_cycle, r_sd_idx, lsu_sb.data);
	  end
     end // always_ff@ (negedge clk)
`endif

   //need another queue to hold store data
   
   always_comb
     begin
	/* store-data complete (the ROB's retire gate): an LSU data capture */
	core_store_data_ptr = r_sd_rob;
	core_store_data_ptr_valid = r_sd_go;
     end


   
   
   
   //always_ff@(negedge clk)
     //begin
   //if(r_dq_ready)
   //begin
   //$display("cycle %d : popping dq, rob ptr %d, src ptr %d, pc %x, tag %d", r_cycle, mem_dq.rob_ptr, mem_dq.src_ptr, mem_dq.pc, mem_dq.tag);
   //	  end
	//if(r_mem_ready)
	  //begin
	    // $display("cycle %d, popping aq , rob ptr %d, srcb ptr %d, srcB val %b", r_cycle, mem_uq.rob_ptr, mem_uq.srcB, mem_uq.srcB_valid);
	  //end
   //end

   //always_ff@(posedge clk)
   //begin
   //core_store_data <= t_core_store_data;
   //end
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mem_ready <= 1'b0;
	  end
	else
	  begin
	     r_mem_ready <= t_mem_issue;
	  end
     end // always_ff@ (posedge clk)

   
   //$stop();
   //end

   wire [`M_WIDTH-1:0] w_agu_la;
   wire		       w_cached, w_mapped;
   wire [1:0]	       w_seg;
   
   /* SPARC: the access goes out at its VA with its ASI; the l1d translates the
    * user/supervisor insn and data ASIs (0x8-0xb) through the SRMMU (PA = VA with
    * the MMU off).  The bypass ASIs 0x20-0x2f put PA[35:32] = ASI[3:0] and go
    * uncached (device space).  The other ASIs (MMU registers, probe/flush, cache
    * diagnostics) are not plumbed yet and go out untranslated. */
   assign w_agu_la = w_agu;
   /* somerset: a load that crosses a 16-byte line (words past offset 12,
    * halfwords at 15) */
   wire w_split_ld = !w_le_fault & (((mem_uq.op == LW) & (w_agu[3:0] > 4'd12)) |
				    ((mem_uq.op == LDC1) & (w_agu[3:0] > 4'd8)) |
				    (((mem_uq.op == LH) | (mem_uq.op == LHU)) & (w_agu[3:0] == 4'd15)));
   assign w_cached = (mem_uq.asi[7:4] != 4'h2) & asi_is_memory(mem_uq.asi);
   assign w_mapped = (mem_uq.asi[7:2] == 6'b000010);
   assign w_seg = 2'd0;
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   wire w_bad_seg_perms;
   assign w_bad_seg_perms = 1'b0;


   always_comb
     begin
	t_mem_simm = {{E_BITS{mem_uq.imm[15]}},mem_uq.imm};
	t_mem_tail.op = MEM_LW;
	t_mem_tail.addr = `REQ_ADDR_WIDTH'(w_agu_la);
	t_mem_tail.rob_ptr = mem_uq.rob_ptr;
	t_mem_tail.dst_valid = 1'b0;
	t_mem_tail.fp_dst = 1'b0;
	t_mem_tail.fp_sgl = 1'b0;
	t_mem_tail.fp_hi = 1'b0;
	t_mem_tail.fp_pres = 32'd0;
	t_mem_tail.dst_ptr = mem_uq.dst;
	t_mem_tail.dst2_ptr = 'd0;
	t_mem_tail.dst2_valid = 1'b0;
	t_mem_tail.is_store = 1'b0;
	t_mem_tail.is_atomic = 1'b0;
	t_mem_tail.data = 'd0;
	t_mem_tail.bad_addr = 1'b0;
	t_mem_tail.cached = w_cached;
	t_mem_tail.mapped = w_mapped;
	t_mem_tail.asi = mem_uq.asi;
	t_mem_tail.pc = mem_uq.pc;   /* un-guarded for synth: store-tracer PC watchpoint */
	t_mem_tail.lsu_hold = r_mem_uq_lsu_hold;
	t_mem_tail.lsu_idx = r_mem_uq_lsu_idx;
	t_mem_tail.commit = 1'b0;
	t_mem_tail.restart_id = r_mem_uq_color;
	t_mem_tail.lsu_older_st = r_mem_uq_older_st;
	t_mem_tail.lsu_older_ep = r_mem_uq_older_ep;
	t_mem_tail.split_w = 2'd0;
	t_mem_tail.split_hi = 1'b0;
	t_mem_tail.brx = !mem_uq.ppc[`PPC_BRX] ? 2'd0 : (mem_uq.op == LHU) ? 2'd2 : 2'd1;
`ifdef VERILATOR
	t_mem_tail.pc = mem_uq.pc;
	t_mem_tail.uuid = {r_mem_uq_aid, r_cycle[31:0]};   /* {slot allocation id, issue cycle} */
`endif	
	case(mem_uq.op)
	  SB:
	    begin
	       t_mem_tail.op = MEM_SB;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.bad_addr = w_bad_seg_perms;	       
	    end // case: SB
	  SH:
	    begin
	       t_mem_tail.op = MEM_SH;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	       /* somerset: any alignment (w_split_st) */
	       t_mem_tail.bad_addr = w_bad_seg_perms;
	    end // case: SW
	  SW:
	    begin
	       t_mem_tail.op = mem_uq.ppc[`PPC_RESV] ? MEM_STCX : MEM_SW;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.is_atomic = mem_uq.ppc[`PPC_RESV];
	       t_mem_tail.dst_valid = mem_uq.dst_valid & mem_uq.ppc[`PPC_RESV];
	       /* somerset: any alignment (w_split_st); --system: a misaligned
		* stwcx. takes the alignment exception */
	       t_mem_tail.bad_addr = w_bad_seg_perms | (oea & mem_uq.ppc[`PPC_RESV] & (w_agu[1:0] != 2'd0));
	    end // case: SW
	  LW:
	    begin
	       t_mem_tail.op = MEM_LW;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       /* somerset: misaligned inside the 16-byte line: one access; across
		* it, the LSU's two halves (w_split_*, below).  --system: a
		* misaligned lwarx takes the alignment exception */
	       t_mem_tail.bad_addr = w_bad_seg_perms | (oea & mem_uq.ppc[`PPC_RESV] & (w_agu[1:0] != 2'd0));
	    end // case: LW
	  LB:
	    begin
	       t_mem_tail.op = MEM_LB;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad_seg_perms;	       
	    end
	  LBU:
	    begin
	       t_mem_tail.op = MEM_LBU;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad_seg_perms;
	    end // case: LBU
	  LHU:
	    begin
	       t_mem_tail.op = MEM_LHU;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad_seg_perms;
	    end // case: LBU
	  LH:
	    begin
	       t_mem_tail.op = MEM_LH;
	       t_mem_tail.dst_valid = mem_uq.dst_valid;
	       t_mem_tail.bad_addr = w_bad_seg_perms;
	    end // case: LH
	  LWC1:
	    begin
	       /* lfs: a word load; the single widens to a double as it writes the
		* FP PRF (fp_sgl) */
	       t_mem_tail.op = MEM_LW;
	       t_mem_tail.dst_valid = 1'b1;
	       t_mem_tail.fp_dst = 1'b1;
	       t_mem_tail.fp_sgl = 1'b1;
	       t_mem_tail.bad_addr = (w_agu[1:0] != 2'd0) | w_bad_seg_perms;
	    end
	  LDC1:
	    begin
	       /* FP load (dword): normal L1D load, result writes the FP PRF */
	       t_mem_tail.op = MEM_LD;
	       t_mem_tail.dst_valid = 1'b1;
	       t_mem_tail.fp_dst = 1'b1;
	       /* the 604: an FP access only needs word alignment */
	       t_mem_tail.bad_addr = (w_agu[1:0] != 2'd0) | w_bad_seg_perms;
	    end
	  SWC1:
	    begin
	       /* FP store (word): store data comes from the FP PRF via the dq */
	       t_mem_tail.op = MEM_SW;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.bad_addr = (w_agu[1:0] != 2'd0) | w_bad_seg_perms;
	    end
	  SDC1:
	    begin
	       /* FP store (dword): store data comes from the FP PRF via the dq */
	       t_mem_tail.op = MEM_SD;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	       /* the 604: word alignment (a line-crossing one: w_split_st) */
	       t_mem_tail.bad_addr = (w_agu[1:0] != 2'd0) | w_bad_seg_perms;
	    end
	  default:
	    begin
	    end
	endcase // case (mem_uq.op)
	if(w_le_fault)
	  begin
	     t_mem_tail.bad_addr = 1'b1;
	  end
	/* somerset: a load that crosses the 16-byte line runs as two aligned-word
	 * halves from its LSU entry: LWL at EA, then (replayed with the first
	 * half's bytes) LWR at EA + 3.  A crossing halfword is the top half of
	 * that word (split_w) */
	if(w_split_ld && !r_mem_uq_commit)
	  begin
	     /* a crossing word-aligned lfd: its high word at EA, then its low word
	      * at EA + 4 (split_w 3) */
	     t_mem_tail.op = r_mem_sched_ph[r_mem_uq_lsu_idx] ? MEM_LWR : MEM_LWL;
	     t_mem_tail.addr = r_mem_sched_ph[r_mem_uq_lsu_idx] ?
			       (`REQ_ADDR_WIDTH'(w_agu_la) + ((mem_uq.op == LDC1) ? `REQ_ADDR_WIDTH'(4) : `REQ_ADDR_WIDTH'(3))) :
			       `REQ_ADDR_WIDTH'(w_agu_la);
	     t_mem_tail.data = {32'd0, r_mem_sched_part[r_mem_uq_lsu_idx]};
	     t_mem_tail.split_w = (mem_uq.op == LHU) ? 2'd1 : (mem_uq.op == LH) ? 2'd2 :
				  (mem_uq.op == LDC1) ? 2'd3 : 2'd0;
	  end
	/* a crossing store's second address pass: the next line, alone */
	if(w_split_st && r_mem_sched_xa[r_mem_uq_lsu_idx] && !r_mem_uq_commit)
	  begin
	     t_mem_tail.addr = `REQ_ADDR_WIDTH'({w_agu[31:4], 4'd0}) + `REQ_ADDR_WIDTH'(16);
	     t_mem_tail.split_hi = 1'b1;
	     /* the EA, for its ack (the ROB data, as a one-pass store acks it) */
	     t_mem_tail.data = `MEM_WIDTH'(w_agu);
	  end
	if(r_mem_uq_commit)
	  begin
	     /* retired plain store drain: the l1d rebuilds it from its store buffer
	      * (PA, data); mark it non-faulting and cached so admission never waits
	      * on the ROB head */
	     t_mem_tail.commit = 1'b1;
	     /* a crossing store's second commit: its bytes past the first line */
	     t_mem_tail.split_hi = r_mem_sched_sp[r_mem_uq_lsu_idx] & r_mem_sched_ph[r_mem_uq_lsu_idx];
	     t_mem_tail.is_store = 1'b1;
	     t_mem_tail.dst_valid = 1'b0;
	     t_mem_tail.bad_addr = 1'b0;
	     t_mem_tail.cached = 1'b1;
	     t_mem_tail.mapped = 1'b0;
	     t_mem_tail.asi = 8'h0b;
	     t_mem_tail.addr = 'd0;
	  end
     end // always_comb
   


   always_comb
     begin
	t_fwd_int_mem_srcA = t_iwb && (t_iwb_dst != 'd0) && (t_picked_mem_uop.srcA == t_iwb_dst);
	t_fwd_mem_mem_srcA = w_mem_rsp_int_valid && (t_picked_mem_uop.srcA == mem_rsp_dst_ptr);
	t_fwd_int_mem_srcC = t_iwb && (t_iwb_dst != 'd0) && (t_picked_mem_uop.srcC == t_iwb_dst);
	t_fwd_mem_mem_srcC = w_mem_rsp_int_valid && (t_picked_mem_uop.srcC == mem_rsp_dst_ptr);
	t_fwd_int2_mem_srcA = w_alu2_wb && (t_picked_mem_uop.srcA == w_alu2_dst);
	t_fwd_int2_mem_srcC = w_alu2_wb && (t_picked_mem_uop.srcC == w_alu2_dst);
     end
   
   always_ff@(posedge clk)
     begin
	r_fwd_int_mem_srcA <= t_fwd_int_mem_srcA;
	r_fwd_mem_mem_srcA <= t_fwd_mem_mem_srcA;
	if(t_fwd_int_mem_srcA)
	  begin
	     r_fwd_mem_srcA_data <= t_iwb_data;
	  end
	else if(t_fwd_mem_mem_srcA)
	  begin
	     r_fwd_mem_srcA_data <= w_mem_rsp_int_data;
	  end
	else if(t_fwd_int2_mem_srcA)
	  begin
	     r_fwd_mem_srcA_data <= w_alu2_result;
	  end
	r_fwd_int_mem_srcC <= t_fwd_int_mem_srcC;
	r_fwd_mem_mem_srcC <= t_fwd_mem_mem_srcC;
	if(t_fwd_int_mem_srcC)
	  begin
	     r_fwd_mem_srcC_data <= t_iwb_data;
	  end
	else if(t_fwd_mem_mem_srcC)
	  begin
	     r_fwd_mem_srcC_data <= w_mem_rsp_int_data;
	  end
	else if(t_fwd_int2_mem_srcC)
	  begin
	     r_fwd_mem_srcC_data <= w_alu2_result;
	  end
	
	r_fwd_int_srcA <= t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop.srcA == t_iwb_dst);
	r_fwd_int_srcB <= t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop.srcB == t_iwb_dst);
	
	r_fwd_mem_srcA <= w_mem_rsp_int_valid && (t_picked_uop.srcA == mem_rsp_dst_ptr);
	r_fwd_mem_srcB <= w_mem_rsp_int_valid && (t_picked_uop.srcB == mem_rsp_dst_ptr);

	/* capture the forwarded DATA with its flag -- int result wins if both
	 * match, mirroring the mux priority above */
	if(t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop.srcA == t_iwb_dst))
	  begin
	     r_fwd_srcA_data <= t_iwb_data;
	  end
	else if(w_mem_rsp_int_valid && (t_picked_uop.srcA == mem_rsp_dst_ptr))
	  begin
	     r_fwd_srcA_data <= w_mem_rsp_int_data;
	  end
	if(t_iwb && (t_iwb_dst != 'd0) && (t_picked_uop.srcB == t_iwb_dst))
	  begin
	     r_fwd_srcB_data <= t_iwb_data;
	  end
	else if(w_mem_rsp_int_valid && (t_picked_uop.srcB == mem_rsp_dst_ptr))
	  begin
	     r_fwd_srcB_data <= w_mem_rsp_int_data;
	  end
	/* the cheap ALU as producer: a physreg has one producer, so this never races
	 * the main-ALU / load captures above for the same operand */
	r_fwd_int2_mem_srcA <= t_fwd_int2_mem_srcA;
	r_fwd_int2_mem_srcC <= t_fwd_int2_mem_srcC;
	r_fwd_int2_srcA <= w_alu2_wb && (t_picked_uop.srcA == w_alu2_dst);
	r_fwd_int2_srcB <= w_alu2_wb && (t_picked_uop.srcB == w_alu2_dst);
	if(w_alu2_wb && (t_picked_uop.srcA == w_alu2_dst))
	  begin
	     r_fwd_srcA_data <= w_alu2_result;
	  end
	if(w_alu2_wb && (t_picked_uop.srcB == w_alu2_dst))
	  begin
	     r_fwd_srcB_data <= w_alu2_result;
	  end
     end


`ifdef ENABLE_INT_SRCC
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_prf_zero <= '1;
	  end
	else
	  begin
	     if(t_iwb && (t_iwb_dst != 'd0))
	       begin
		  r_prf_zero[t_iwb_dst] <= (t_iwb_data == 'd0);
	       end
	     if(w_alu2_wb)
	       begin
		  r_prf_zero[w_alu2_dst] <= (w_alu2_result == 'd0);
	       end
	     if(mem_rsp_dst_valid & ~mem_rsp_fp_dst & (mem_rsp_dst_ptr != 'd0))
	       begin
		  r_prf_zero[mem_rsp_dst_ptr] <= (w_mem_rsp_int_data == 'd0);
	       end
	  end
     end // always_ff@ (posedge clk)
`endif

   /* SPARC icc rename (core.sv): version icc_dst written by the icc writers' ALU
    * writeback (the ALU, or a multiply or divide completing), read by icc_src.
    * Like r_prf_zero, a reader woken by the writer's writeback executes the next
    * cycle, after this write -- no bypass.  Version 0 is the reset icc. */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_icc_prf <= '{default:4'd0};
`ifdef VERILATOR
	     if(have_checkpoint() != 0)
	       begin
		  for(integer k = 0; k < 8; k = k + 1)
		    begin
		       r_icc_prf[k] <= 4'(ckpt_reg(64 + k));
		    end
	       end
`endif
	  end
	else
	  begin
	     if(t_iwb && t_iwb_flags)
	       begin
		  r_icc_prf[t_iwb_icc_dst] <= t_iwb_icc;
`ifdef VERILATOR
		  /* somerset: the co-sim checker's mirror of the flag registers */
		  flag_prf_wr(32'(t_iwb_icc_dst), 32'(t_iwb_icc));
`endif
	       end
	     /* the cheap ALU's CR field (a compare, a record form's CR0) */
	     if(w_alu2_flags)
	       begin
		  r_icc_prf[w_alu2_icc_dst] <= w_alu2_icc;
`ifdef VERILATOR
		  flag_prf_wr(32'(w_alu2_icc_dst), 32'(w_alu2_icc));
`endif
	       end
	     /* fcmp's CR field */
	     if(w_fcc_wb)
	       begin
		  r_icc_prf[r_cvt_icc_dst] <= r_cvt_cc;
`ifdef VERILATOR
		  flag_prf_wr(32'(r_cvt_icc_dst), 32'(r_cvt_cc));
`endif
	       end
	     /* somerset: a serializing op's in-place writes of committed flags */
	     for(integer k = 0; k < 8; k = k + 1)
	       begin
		  if(t_cf_we[k])
		    begin
		       r_icc_prf[w_frat[k]] <= t_cf_val[k];
`ifdef VERILATOR
		       flag_prf_wr(32'(w_frat[k]), 32'(t_cf_val[k]));
`endif
		    end
	       end
	  end
     end // always_ff@ (posedge clk)

   /* somerset: XER's files, written by the ALU writeback (and, for a
    * serializing mullwo/divwo/divwuo, {SO, OV} in place at the committed entry) */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_xca_prf <= '{default:1'b0};
	     r_xso_prf <= '{default:2'd0};
`ifdef VERILATOR
	     if(have_checkpoint() != 0)
	       begin
		  r_xca_prf[0] <= 1'(ckpt_reg(72));
		  r_xso_prf[0] <= 2'(ckpt_reg(73));
	       end
`endif
	  end
	else
	  begin
	     if(t_iwb_x[`XCA])
	       begin
		  r_xca_prf[int_uop.xdst[`XCA]] <= t_xca_out;
`ifdef VERILATOR
		  xer_prf_wr(`XCA, 32'(int_uop.xdst[`XCA]), 32'(t_xca_out));
`endif
	       end
	     if(t_iwb_x[`XSO])
	       begin
		  r_xso_prf[int_uop.xdst[`XSO]] <= t_xso_out;
`ifdef VERILATOR
		  xer_prf_wr(`XSO, 32'(int_uop.xdst[`XSO]), 32'(t_xso_out));
`endif
	       end
	     if(t_cso_we)
	       begin
		  r_xso_prf[xso_rrat] <= t_cso_val;
`ifdef VERILATOR
		  xer_prf_wr(`XSO, 32'(xso_rrat), 32'(t_cso_val));
`endif
	       end
	  end
     end // always_ff@ (posedge clk)
   always_comb
     begin
	n_x_inflight = r_x_inflight;
	for(integer x = 0; x < 2; x = x + 1)
	  begin
	     if(uq_push && uq_uop.xdst_valid[x])
	       begin
		  n_x_inflight[x][uq_uop.xdst[x]] = 1'b1;
	       end
	     if(uq_push_two && uq_uop_two.xdst_valid[x])
	       begin
		  n_x_inflight[x][uq_uop_two.xdst[x]] = 1'b1;
	       end
	     if(t_iwb_x[x])
	       begin
		  n_x_inflight[x][int_uop.xdst[x]] = 1'b0;
	       end
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	for(integer x = 0; x < 2; x = x + 1)
	  begin
	     if(reset || t_flash_clear || ds_done)
	       begin
		  r_x_inflight[x] <= 'd0;
	       end
	     else
	       begin
		  r_x_inflight[x] <= n_x_inflight[x];
	       end
	  end
     end // always_ff@ (posedge clk)

   /* icc versions in flight: set when the writer enters the uop queue, cleared
    * at its writeback */
   always_comb
     begin
	n_icc_inflight = r_icc_inflight;
	if(uq_push && uq_uop.flags_dst_valid)
	  begin
	     n_icc_inflight[uq_uop.icc_dst] = 1'b1;
	  end
	if(uq_push_two && uq_uop_two.flags_dst_valid)
	  begin
	     n_icc_inflight[uq_uop_two.icc_dst] = 1'b1;
	  end
	if(t_iwb && t_iwb_flags)
	  begin
	     n_icc_inflight[t_iwb_icc_dst] = 1'b0;
	  end
	if(w_alu2_flags)
	  begin
	     n_icc_inflight[w_alu2_icc_dst] = 1'b0;
	  end
	if(w_fcc_wb)
	  begin
	     n_icc_inflight[r_cvt_icc_dst] = 1'b0;
	  end
     end
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_icc_inflight <= 'd0;
	  end
	else
	  begin
	     r_icc_inflight <= ds_done ? 'd0 : n_icc_inflight;
	  end
     end

`ifdef SECOND_EXEC_PORT
   rf8r3w #(.WIDTH(`M_WIDTH), .LG_DEPTH(`LG_PRF_ENTRIES))
   intprf (.clk(clk),
	   .reset(reset),
	   .rdptr0(t_picked_uop.srcA),
	   .rdptr1(t_picked_uop.srcB),
	   .rdptr2(t_picked_mem_uop.srcA),
	   .rdptr3(t_sd_src),
`ifdef ENABLE_INT_SRCC
	   .rdptr4(t_picked_mem_uop.srcC),
`else
	   .rdptr4('d0),
`endif
	   .rdptr5(r_brc_valid ? r_brc.srcA : br_uq.srcA),
	   .rdptr6(t_picked_uop2.srcA),
	   .rdptr7(t_picked_uop2.srcB),
	   .wrptr0(t_iwb_dst),
	   .wrptr1(mem_rsp_dst_ptr),
	   .wrptr2(int_uop2.dst),
	   .wen0(t_iwb),
	   .wen1(mem_rsp_dst_valid & ~mem_rsp_fp_dst),
	   .wen2(r_start_int2 & t_wr_int_prf2),
	   .wr0(t_iwb_data),
	   .wr1(w_mem_rsp_int_data),
	   .wr2(t_result2),
	   .rd0(w_srcA),
	   .rd1(w_srcB),
	   .rd2(w_mem_srcA),
	   .rd3(w_mem_srcB),
	   .rd4(w_mem_srcC),
	   .rd5(w_brc_rd),
	   .rd6(w_srcA2),
	   .rd7(w_srcB2)
	   );
`else
   rf4r2w #(.WIDTH(`M_WIDTH), .LG_DEPTH(`LG_PRF_ENTRIES))
   intprf (.clk(clk),
	   .reset(reset),
	   .rdptr0(t_picked_uop.srcA),
	   .rdptr1(t_picked_uop.srcB),
	   .rdptr2(t_picked_mem_uop.srcA),
	   .rdptr3(t_sd_src),
`ifdef ENABLE_INT_SRCC
	   .rdptr4(t_picked_mem_uop.srcC),
`else
	   .rdptr4('d0),
`endif
	   .rdptr5(r_brc_valid ? r_brc.srcA : br_uq.srcA),
	   .wrptr0(t_iwb_dst),
	   .wrptr1(mem_rsp_dst_ptr),
	   .wen0(t_iwb),
	   .wen1(mem_rsp_dst_valid & ~mem_rsp_fp_dst),
	   .wr0(t_iwb_data),
	   .wr1(w_mem_rsp_int_data),
	   .rd0(w_srcA),
	   .rd1(w_srcB),
	   .rd2(w_mem_srcA),
	   .rd3(w_mem_srcB),
	   .rd4(w_mem_srcC),
	   .rd5(w_brc_rd)
	   );
`endif

   

   /* the FPSCR: the retiring FP ops' effects in order, or a serializing FP op's
    * in-place write (alone in the machine, so never both) */
   always_comb
     begin
	n_fcsr = r_fcsr;
	if(t_fpscr_we)
	  begin
	     n_fcsr = t_fpscr_new;
	  end
	else
	  begin
	     if(core_fpf0_we)
	       begin
		  n_fcsr = fpscr_apply(n_fcsr, core_fpf0);
	       end
	     if(core_fpf1_we)
	       begin
		  n_fcsr = fpscr_apply(n_fcsr, core_fpf1);
	       end
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
`ifdef VERILATOR
	r_fcsr <= reset ? ((have_checkpoint() != 0) ? 32'(ckpt_reg(74)) : 32'd0) : n_fcsr;
`else
	r_fcsr <= reset ? 32'd0 : n_fcsr;
`endif
     end // always_ff
`ifdef VERILATOR
   /* the co-sim checker's copy of the FPSCR (top.cc) */
   import "DPI-C" function void fpscr_wr(input int v);
   always_ff@(posedge clk)
     begin
	if(!reset && (n_fcsr != r_fcsr))
	  begin
	     fpscr_wr(n_fcsr);
	  end
     end // always_ff
`endif

   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     complete_valid_1 <= 1'b0;
	     ea_complete_valid <= 1'b0;
	  end
	else
	  begin
	     complete_valid_1 <= r_start_int && t_alu_valid && !int_uop.ea_upd || t_mul_complete || t_div_complete;
	     ea_complete_valid <= r_start_int && int_uop.ea_upd && !ds_done;
	  end
     end // always_ff@ (posedge clk)

   
   always_ff@(posedge clk)
     begin
	if(t_mul_complete || t_div_complete)
	  begin
	     complete_bundle_1.rob_ptr <= t_mul_complete ? t_rob_ptr_out : t_div_rob_ptr_out;
	     complete_bundle_1.complete <= 1'b1;
	     complete_bundle_1.faulted <= 1'b0;
	     complete_bundle_1.restart_pc <= 'd0;
	     complete_bundle_1.is_ii <= 1'b0;
	     complete_bundle_1.take_br <= 1'b0;
	     complete_bundle_1.overflow <= 1'b0;
	     complete_bundle_1.trap <= 1'b0;
	     /* {Y, rd}: the core reports data[63:32] as Y (retire_y_data) */
	     /* somerset mulhw/mulhwu: the high word is the result (the checker's retire value) */
	     complete_bundle_1.data <= t_mul_complete ? (w_mul_hi ? `MEM_WIDTH'(t_mul_result[63:32]) : `MEM_WIDTH'(t_mul_result)) :
				       `MEM_WIDTH'(w_div_rd);
	     complete_bundle_1.fwd_sel <= 2'b00;
	     complete_bundle_1.fwd_selB <= 2'b00;
	     complete_bundle_1.srcB_val <= 32'd0;
	     complete_bundle_1.hi_nzA <= 1'b0;
	     complete_bundle_1.hi_nzB <= 1'b0;
	  end
	else
	  begin
	     complete_bundle_1.rob_ptr <= int_uop.rob_ptr;
	     complete_bundle_1.complete <= t_alu_valid;
	     complete_bundle_1.faulted <= t_mispred_br || t_unimp_op || t_fault;
	     complete_bundle_1.restart_pc <= t_pc;
	     complete_bundle_1.is_ii <= t_unimp_op;
	     complete_bundle_1.take_br <= t_take_br;
	     complete_bundle_1.overflow <= t_overflow;
	     complete_bundle_1.trap <= t_trap;	     
	     complete_bundle_1.data <= {32'd0, t_result};
	     /* which source fed t_srcA for this uop -- see complete_t.fwd_sel */
	     complete_bundle_1.fwd_sel <= {r_fwd_int_srcA, r_fwd_mem_srcA};
	     /* srcB operand + its mux select, same edge as take_br/data */
	     complete_bundle_1.fwd_selB <= {r_fwd_int_srcB, r_fwd_mem_srcB};
	     complete_bundle_1.srcB_val <= t_srcB[31:0];
	     complete_bundle_1.hi_nzA <= 1'b0;   /* 32-bit: no high half */
	     complete_bundle_1.hi_nzB <= 1'b0;
	  end
	//(uq.rob_ptr == 'd5) ? 1'b1 : 1'b0;
     end
   



`ifdef VERILATOR
   /* ==================================================================
    * OPERAND VALUE CHECK (sim-only).
    *
    * The invariant the silicon violated, twice, on 2026-09-02:
    *   the source operand an instruction CONSUMES must equal the value most
    *   recently written to that physical register.
    *
    * Evidence (captures/CAPTURE_fault_20260902_{0940,1949}.txt): a `lw t9`
    * wrote 0 to physreg P; a `bnez t9` reading P took its branch (so it saw
    * NON-zero -- the encoding in the guest's own libc is `bne $25,$0`, so the
    * second operand is $zero and taken REQUIRES non-zero); a `jr t9` reading
    * the same P, with no intervening write, got 0 and jumped to 0.
    *
    * Why an assertion over real workloads and NOT a directed test: the fault
    * needs a long stall (ring `gap` = 20-57 cycles) to park a consumer on a
    * missing load so that wakeup collides with writeback.  Hand-building that
    * timing is far harder than letting a real boot produce it.  Why not formal:
    * PDR does not converge at 56k latches and BMC from reset cannot reach a
    * state that needs a full cache miss to set up.
    *
    * Unlike the formal harness this shadows EVERY physreg, so every executed
    * instruction is checked.  The two same-cycle write bypasses are modelled
    * explicitly -- without them a legitimately forwarded operand reads as a
    * mismatch, which is a false positive, not a bug.
    * ================================================================== */
   logic [`M_WIDTH-1:0] r_vchk_shadow [N_INT_PRF_ENTRIES-1:0];
   logic [N_INT_PRF_ENTRIES-1:0] r_vchk_valid;
   logic [`M_WIDTH-1:0] t_vchk_expect;
   integer 		vchk_i;

   wire w_vchk_wr0 = t_iwb & (t_iwb_dst != 'd0);
   wire w_vchk_wr1 = mem_rsp_dst_valid & (~mem_rsp_fp_dst) & (mem_rsp_dst_ptr != 'd0);

   wire w_vchk_read = r_start_int & int_uop.srcA_valid & (~int_uop.fp_srcA_valid)
		    & (int_uop.srcA != 'd0) & r_vchk_valid[int_uop.srcA];

   always_comb
     begin
	/* a write landing THIS cycle is what the operand mux is supposed to
	 * forward, so it -- not the shadow -- is the correct expectation. */
	t_vchk_expect = (w_vchk_wr1 & (mem_rsp_dst_ptr == int_uop.srcA)) ? w_mem_rsp_int_data :
			(w_vchk_wr0 & (t_iwb_dst     == int_uop.srcA)) ? t_iwb_data :
			(w_alu2_wb & (w_alu2_dst == int_uop.srcA)) ? w_alu2_result :
			r_vchk_shadow[int_uop.srcA];
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_vchk_valid <= 'd0;
	  end
	else
	  begin
	     if(w_vchk_wr0)
	       begin
		  r_vchk_shadow[t_iwb_dst] <= t_iwb_data;
		  r_vchk_valid[t_iwb_dst]  <= 1'b1;
	       end
	     if(w_vchk_wr1)
	       begin
		  r_vchk_shadow[mem_rsp_dst_ptr] <= w_mem_rsp_int_data;
		  r_vchk_valid[mem_rsp_dst_ptr]  <= 1'b1;
	       end
	     if(w_alu2_wb)
	       begin
		  r_vchk_shadow[w_alu2_dst] <= w_alu2_result;
		  r_vchk_valid[w_alu2_dst]  <= 1'b1;
	       end

	     if(w_vchk_read & (t_srcA != t_vchk_expect))
	       begin
		  $display("[VALCHK] cyc=%0d pc=%x op=%0d srcA=p%0d GOT %x EXPECT %x  fwd_int=%b fwd_mem=%b",
			   r_cycle, int_uop.pc, int_uop.op, int_uop.srcA,
			   t_srcA, t_vchk_expect, r_fwd_int_srcA, r_fwd_mem_srcA);
		  $stop();
	       end
	  end
     end // always_ff
`endif



`ifdef VERILATOR
   /* ==================================================================
    * READER-AGREEMENT CHECK (sim-only).  dsheffie's formulation:
    *   every reader of a given physical register gets the SAME value, unless
    *   the register has been recycled (reallocated to a new producer).
    *
    * Strictly better than the value check above for this bug, because it never
    * models the WRITE path: the first reader of an allocation establishes the
    * reference and every later reader must match it.  Forwarding, bypass
    * timing and read-during-write are all irrelevant to whether two readers
    * AGREE -- which is precisely why the previous harnesses kept producing
    * false positives around same-cycle bypasses.
    *
    * This is exactly what silicon violated on 2026-09-02 (two captures):
    *   lw t9   -> physreg P
    *   bnez t9 -> reads P, branch TAKEN     => saw non-zero
    *   jr t9   -> reads P, target 0         => saw zero
    * with no write to P in between.  Physregs are written once per allocation,
    * so two readers disagreeing is impossible in a correct machine.
    *
    * Recycling: a physreg starts a new life when it is pushed as a dst.  An
    * older consumer of the previous allocation cannot still be pending at that
    * point -- the register is only freed once the overwriting instruction
    * retires, which is after every older reader has retired.
    * ================================================================== */
   logic [`M_WIDTH-1:0] r_rd_ref   [N_INT_PRF_ENTRIES-1:0];
   logic [N_INT_PRF_ENTRIES-1:0] r_rd_seen;

   wire w_rda_valid = r_start_int & int_uop.srcA_valid & (~int_uop.fp_srcA_valid)
		    & (int_uop.srcA != 'd0);

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rd_seen <= 'd0;
	  end
	else
	  begin
	     /* recycle: a new producer claims this physreg -> drop the reference */
	     if(uq_push && uq_uop.dst_valid)
	       begin
		  r_rd_seen[uq_uop.dst] <= 1'b0;
	       end
	     if(uq_push_two && uq_uop_two.dst_valid)
	       begin
		  r_rd_seen[uq_uop_two.dst] <= 1'b0;
	       end

	     if(w_rda_valid)
	       begin
		  if(r_rd_seen[int_uop.srcA] == 1'b0)
		    begin
		       r_rd_ref[int_uop.srcA]  <= t_srcA;
		       r_rd_seen[int_uop.srcA] <= 1'b1;
		    end
		  else if(r_rd_ref[int_uop.srcA] != t_srcA)
		    begin
		       $display("[RDAGREE] cyc=%0d pc=%x op=%0d p%0d: first reader saw %x, this reader sees %x  (fwd_int=%b fwd_mem=%b)",
				r_cycle, int_uop.pc, int_uop.op, int_uop.srcA,
				r_rd_ref[int_uop.srcA], t_srcA, r_fwd_int_srcA, r_fwd_mem_srcA);
		       $stop();
		    end
	       end
	  end
     end // always_ff
`endif



`ifdef VERILATOR
   /* debug only: a retired store must commit and free its slot (the r_graduated
    * failure mode: one store retired but never freed wedges every flush/CACHE op).
    * Per-entry age since retirement, reset when the slot is freed or reallocated. */
   logic [31:0] r_dbg_ret_age [N_MEM_SCHED_ENTRIES-1:0];
   always_ff@(posedge clk)
     begin
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(reset || !(t_mem_st_live[i] && r_mem_sched_ret[i]))
	       begin
		  r_dbg_ret_age[i] <= 32'd0;
	       end
	     else
	       begin
		  r_dbg_ret_age[i] <= r_dbg_ret_age[i] + 32'd1;
		  if(r_dbg_ret_age[i] == 32'd200000)
		    begin
		       $display("[STUCKST] cyc=%0d lsu slot %0d rob=%0d op=%0d retired 200K cycles ago, still live: cmt=%b sd_ok=%b",
				r_cycle, i, r_mem_sched_uops[i].rob_ptr, r_mem_sched_uops[i].op, r_mem_sched_cmt[i], r_mem_sched_sd_ok[i]);
		    end
	       end
	  end
     end
`endif
`ifdef STALL_SNAP
   /* debug: where is the ROB head, and what is it waiting on */
   always_comb
     begin
	logic t_hin_alu, t_hin_mem;
	logic [2:0] t_hai, t_hmi;
	uop_t t_hu;
	t_hin_alu = 1'b0; t_hin_mem = 1'b0; t_hai = 3'd0; t_hmi = 3'd0;
	for(integer i = 0; i < N_INT_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(r_alu_sched_valid[i] && (r_alu_sched_uops[i].rob_ptr == head_of_rob_ptr))
	       begin
		  t_hin_alu = 1'b1;
		  t_hai = i[2:0];
	       end
	  end
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(r_mem_sched_valid[i] && (r_mem_sched_uops[i].rob_ptr == head_of_rob_ptr))
	       begin
		  t_hin_mem = 1'b1;
		  t_hmi = i[2:0];
	       end
	  end
	t_hu = t_hin_alu ? r_alu_sched_uops[t_hai] : r_mem_sched_uops[t_hmi];
	dbg_exec_snap = '0;
	dbg_exec_snap[31:0] = {8'hE0, t_hin_alu, t_hai, r_alu_srcA_rdy[t_hai], r_alu_srcB_rdy[t_hai],
			       t_hu.srcA_valid, t_hu.srcB_valid, t_hin_mem, t_hmi, r_mem_sched_blk[t_hmi],
			       r_mem_sched_issued[t_hmi], t_uq_empty, t_uq_full, t_mem_uq_empty, t_mem_uq_full, r_mem_ready, 3'd0};
	dbg_exec_snap[63:32] = {1'b0, t_hu.srcA[6:0], 1'b0, t_hu.srcB[6:0], 1'b0, t_hu.dst[6:0], t_hu.op[7:0]};
	dbg_exec_snap[95:64] = {{(8-N_INT_SCHED_ENTRIES){1'b0}}, r_alu_sched_valid, {(8-N_INT_SCHED_ENTRIES){1'b0}}, t_alu_entry_rdy,
				r_mem_sched_valid, r_mem_sched_issued};
	dbg_exec_snap[127:96] = {r_mem_sched_ld, r_mem_sched_st, r_mem_sched_ret, r_mem_sched_cmt};
	for(integer i = 0; i < 8; i = i + 1)
	  begin
	     dbg_exec_snap[128 + 3*i +: 3] = r_mem_sched_blk[i];
	  end
	dbg_exec_snap[159:152] = {r_prf_inflight[t_hu.srcA], r_prf_inflight[t_hu.srcB], 6'd0};
	dbg_exec_snap[191:160] = {{(8-`LG_MQ_ENTRIES-1){1'b0}}, r_mq_head_ptr, {(8-`LG_MQ_ENTRIES-1){1'b0}}, r_mq_tail_ptr, r_mem_sched_sd_ok, r_mem_sched_ser};
	dbg_exec_snap[319:192] = r_prf_inflight;
     end
`else
   assign dbg_exec_snap = '0;
`endif
`ifdef RSTWIN_TRACE   /* VERILATOR-only: per-restart completion trace (verbose) */
   /* debug only: name every port-1 completion that lands near a restart, and time
    * the flush -> restart window.  r_dbg_st_* = what last STARTED at each rob slot. */
   logic [31:0] r_dbg_st_pc [N_ROB_ENTRIES-1:0];
   logic [8:0]  r_dbg_st_op [N_ROB_ENTRIES-1:0];
   logic [31:0] r_dbg_st_ep [N_ROB_ENTRIES-1:0];
   logic [3:0]  r_dbg_since_rc;
   logic        r_dbg_dsd;
   always_ff@(posedge clk)
     begin
	if(r_start_int)
	  begin
	     r_dbg_st_pc[int_uop.rob_ptr] <= int_uop.pc[31:0];
	     r_dbg_st_op[int_uop.rob_ptr] <= int_uop.op;
	     r_dbg_st_ep[int_uop.rob_ptr] <= int_uop.clear_id;
	  end
	r_dbg_since_rc <= reset ? 4'hf : (restart_complete ? 4'd0 : ((r_dbg_since_rc == 4'hf) ? 4'hf : (r_dbg_since_rc + 4'd1)));
	r_dbg_dsd <= reset ? 1'b0 : ds_done;
     end
   always_ff@(negedge clk)
     begin
	if(!reset && ds_done && !r_dbg_dsd)
	  $display("[RSTWIN] cyc=%0d flush starts (ds_done rises), clear_cnt=%0d r_start_int=%b int_rob=%0d op=%0d", r_cycle, clear_cnt, r_start_int, int_uop.rob_ptr, int_uop.op);
	if(!reset && restart_complete)
	  $display("[RSTWIN] cyc=%0d restart completes", r_cycle);
	if(!reset && complete_valid_1 && (r_dbg_since_rc < 4'd8))
	  $display("[RSTWIN] cyc=%0d port1 completion %0d cyc after restart: rob=%0d kind=%s op=%0d pc=%x ep=%0d cur=%0d",
		   r_cycle, r_dbg_since_rc, complete_bundle_1.rob_ptr,
		   r_dbg_mulc ? "MUL" : r_dbg_divc ? "DIV" : "ALU",
		   r_dbg_st_op[complete_bundle_1.rob_ptr], r_dbg_st_pc[complete_bundle_1.rob_ptr],
		   r_dbg_st_ep[complete_bundle_1.rob_ptr], clear_cnt);
     end
   logic r_dbg_mulc, r_dbg_divc;
   always_ff@(posedge clk)
     begin
	r_dbg_mulc <= t_mul_complete;
	r_dbg_divc <= !t_mul_complete & t_div_complete;
     end
`endif
`ifdef VERILATOR
   /* debug only: r_prf_inflight is wiped while ds_done is high, so a push in that
    * cycle loses its inflight set and its consumers read the register early */
   always_ff@(negedge clk)
     begin
	if(!reset && ds_done && ((uq_push && uq_uop.dst_valid) || (uq_push_two && uq_uop_two.dst_valid)))
	  $display("[PUSHDSDONE] cyc=%0d push with dst during ds_done: rob=%0d dst=p%0d pc=%x", r_cycle,
		   uq_push ? uq_uop.rob_ptr : uq_uop_two.rob_ptr, uq_push ? uq_uop.dst : uq_uop_two.dst, uq_push ? uq_uop.pc : uq_uop_two.pc);
     end
`endif
`ifdef VERILATOR
   /* debug only: after a restart, NO state may be changed by an op from a flushed
    * epoch (uop.clear_id != clear_cnt).  Every unit that can write state is checked;
    * units that only carry a rob_ptr look the epoch up in a dispatch-time table. */
   logic [31:0] r_dbg_ep [N_ROB_ENTRIES-1:0];
   logic        r_dbg_post;     /* between restart_complete and the next flush */
   always_ff@(posedge clk)
     begin
	if(uq_push)
	  begin
	     r_dbg_ep[uq_uop.rob_ptr] <= uq_uop.clear_id;
	  end
	if(uq_push_two)
	  begin
	     r_dbg_ep[uq_uop_two.rob_ptr] <= uq_uop_two.clear_id;
	  end
	r_dbg_post <= reset ? 1'b0 : (ds_done ? 1'b0 : (restart_complete ? 1'b1 : r_dbg_post));
     end
   always_ff@(negedge clk)
     begin
	if(!reset && r_dbg_post)
	  begin
	     if(r_start_int && (int_uop.clear_id != clear_cnt) &&
		(t_wr_int_prf || t_mispred_br || t_alu_valid))
	       $display("[STALEEXEC] cyc=%0d ALU op=%0d pc=%x rob=%0d ep=%0d cur=%0d wr_prf=%b mispred=%b",
			r_cycle, int_uop.op, int_uop.pc, int_uop.rob_ptr, int_uop.clear_id, clear_cnt,
			t_wr_int_prf, t_mispred_br);
	     if(t_mul_complete && (r_dbg_ep[t_rob_ptr_out] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d MUL complete rob=%0d ep=%0d cur=%0d", r_cycle, t_rob_ptr_out, r_dbg_ep[t_rob_ptr_out], clear_cnt);
	     if(t_div_complete && (r_dbg_ep[t_div_rob_ptr_out] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d DIV complete rob=%0d ep=%0d cur=%0d", r_cycle, t_div_rob_ptr_out, r_dbg_ep[t_div_rob_ptr_out], clear_cnt);
	     if((w_fpu_result_valid || w_fpu_cmp_valid) && (r_dbg_ep[w_fpu_rob_ptr] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d FPU complete rob=%0d ep=%0d cur=%0d", r_cycle, w_fpu_rob_ptr, r_dbg_ep[w_fpu_rob_ptr], clear_cnt);
	     if(r_cvt_valid && (r_dbg_ep[r_cvt_rob] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d CVT complete rob=%0d ep=%0d cur=%0d", r_cycle, r_cvt_rob, r_dbg_ep[r_cvt_rob], clear_cnt);
	     if(w_fdiv_complete && (r_dbg_ep[w_fdiv_rob_ptr] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d FDIV complete rob=%0d ep=%0d cur=%0d", r_cycle, w_fdiv_rob_ptr, r_dbg_ep[w_fdiv_rob_ptr], clear_cnt);
	     if(r_sd_go && (r_dbg_ep[r_sd_rob] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d SD capture rob=%0d ep=%0d cur=%0d", r_cycle, r_sd_rob, r_dbg_ep[r_sd_rob], clear_cnt);
	     if(mem_rsp_valid && (r_dbg_ep[mem_rsp_rob_ptr] != clear_cnt))
	       $display("[STALEEXEC] cyc=%0d MEM rsp rob=%0d ep=%0d cur=%0d dst_valid=%b", r_cycle, mem_rsp_rob_ptr, r_dbg_ep[mem_rsp_rob_ptr], clear_cnt, mem_rsp_dst_valid);
	  end
     end
`endif
endmodule
