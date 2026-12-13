`include "machine.vh"
`include "rob.vh"

`ifdef VERILATOR
/* the checker hook that mirrors a walk-time (possibly speculative) PTE R write
 * into the ISS's memory */
import "DPI-C" function void mmu_set_ref(input longint pte_pa, input int pte);
`endif

/* somerset: the 604's translation (interpret.cc xlate), one walker shared by
 * the L1I and L1D TLBs, in place of the SRMMU walker it was cut from (mmu.sv).
 *
 * A request (an L1 TLB miss) is answered with one 4KB translation, the TLBs'
 * only page size:
 *   BAT: the first IBAT/DBAT whose valid bit for the privilege (Vs, Vp) is set
 *        and whose BEPI matches outside the block-length mask; the PA passes
 *        the masked EA bits through.  Rights from PP; WIMG from the BAT.
 *   else segment: SR[EA[31:28]] gives VSID, Ks, Kp, N.  T = 1 (direct store)
 *        is not supported (a fetch takes the no-execute ISI, data the no-
 *        translation DSI).  A fetch from an N = 1 segment faults at once.
 *        Then the hashed page table: primary hash VSID[18:0] ^ EA[27:12],
 *        PTEG = HTABORG | (hash[18:10] & HTABMASK) << 16 | hash[9:0] << 6, eight
 *        PTEs read two per 16-byte line; then the secondary hash (~hash, H = 1).
 *        No match: the no-translation fault.
 *
 * TLB entries are EA-tagged and carry the page's rights for both privileges
 * (acc = {sup valid, user valid, sup write, sup read, user write, user read};
 * the I-side's read is execute), so MSR[PR] needs no flush.  A BAT valid for
 * one privilege only takes that privilege's translations, the segment's the
 * other's: the entry is then valid only for the privilege the walk was for,
 * and the other misses and walks again.  A fetch's PTE with G set never fills
 * (the no-execute ISI, or protection when the privilege has no access).
 *
 * R/C (the R/M rule of the SRMMU walker): every PTE line read asks the L2 to set
 * R -- and C for a mark walk, the L1D's request for a store at the ROB head
 * whose entry has C = 0 -- in the PTE whose word 0 is the one looked for
 * (l2.sv pte_set), inside the read.  R may thus be set by a wrong-path walk
 * (the checker is told, mmu_set_ref, so the ISS's memory matches); C only for a
 * store that executes.  The response is the line as it was.
 *
 * The TLB flush (SR, BAT and SDR1 writes, tlbie: core.sv oea_tlb_flush) also
 * marks a walk in flight stale: its answer then fills no TLB (the L1s'
 * r_walk_stale does it for their side). */
module mmu_ppc(clk,
	       reset,
	       sr,
	       bat,
	       sdr1,
	       tlb_flush,
	       l1i_req,
	       l1i_va,
	       l1i_super,
	       l1d_req,
	       l1d_va,
	       l1d_super,
	       l1d_mark,
	       page_walk_rsp,
	       l1i_rsp_valid,
	       l1d_rsp_valid,
	       mem_req_valid,
	       mem_req_addr,
	       mem_req_data,
	       mem_req_ack,
	       mem_rsp_valid,
	       mem_rsp_data);

   input logic clk;
   input logic reset;
   /* core.sv's committed OEA state */
   input logic [15:0][31:0] sr;
   input logic [15:0][31:0] bat;   /* IBAT0U, IBAT0L, ... IBAT3L, DBAT0U, ... DBAT3L */
   input logic [31:0] sdr1;
   /* the TLB flush: a walk in flight starts over with the new state */
   input logic tlb_flush;

   /* the L1 requests are pulses; each L1 holds its VA (and mark) until its
    * response.  *_super: the request's privilege (!MSR[PR]) */
   input logic l1i_req;
   input logic [31:0] l1i_va;
   input logic l1i_super;
   input logic l1d_req;
   input logic [31:0] l1d_va;
   input logic l1d_super;
   input logic l1d_mark;   /* with l1d_req: set C (and R) in the PTE */
   output page_walk_rsp_t page_walk_rsp;
   output logic l1i_rsp_valid;
   output logic l1d_rsp_valid;

   output logic mem_req_valid;
   output logic [`PA_WIDTH-1:0] mem_req_addr;   /* line aligned */
   output logic [127:0] mem_req_data;
   input logic mem_req_ack;
   input logic mem_rsp_valid;
   input logic [127:0] mem_rsp_data;

   typedef enum logic [2:0] {
			     IDLE,
			     XLATE,
			     RD,
			     RD_WAIT,
			     DONE
			     } state_t;
   state_t r_state, n_state;

   logic [31:0] r_va, n_va;
   logic r_do_l1i, n_do_l1i;
   logic r_do_mark, n_do_mark;
   logic r_super, n_super;
   logic r_l1i_req, n_l1i_req;
   logic r_l1d_req, n_l1d_req;
   logic r_mem_req, n_mem_req;
   logic r_l1i_rsp, n_l1i_rsp, r_l1d_rsp, n_l1d_rsp;
   logic r_h, n_h;              /* the secondary hash */
   logic [1:0] r_k, n_k;        /* the PTEG line being read */
   logic r_redo, n_redo;        /* a flush during this walk: start it over */
   page_walk_rsp_t r_rsp, n_rsp;

   function automatic logic [31:0] bswap(input logic [31:0] w);
      begin
	 bswap = {w[7:0], w[15:8], w[23:16], w[31:24]};
      end
   endfunction

   /* ---- BAT match (interpret.cc bat_xlate), for both privileges ---- */
   logic w_bat_s_hit, w_bat_u_hit;
   logic [1:0] w_bat_s_n, w_bat_u_n;
   always_comb
     begin
	w_bat_s_hit = 1'b0;
	w_bat_u_hit = 1'b0;
	w_bat_s_n = 2'd0;
	w_bat_u_n = 2'd0;
	for(integer n = 3; n >= 0; n = n - 1)
	  begin
	     logic [31:0] u, m;
	     u = bat[{!r_do_l1i, n[1:0], 1'b0}];
	     m = ~({4'd0, u[12:2], 17'd0}) & 32'hfffe0000;
	     if((r_va & m) == (u & m))
	       begin
		  if(u[1])
		    begin
		       w_bat_s_hit = 1'b1;
		       w_bat_s_n = n[1:0];
		    end
		  if(u[0])
		    begin
		       w_bat_u_hit = 1'b1;
		       w_bat_u_n = n[1:0];
		    end
	       end
	  end
     end // always_comb
   wire w_bat_hit = r_super ? w_bat_s_hit : w_bat_u_hit;
   wire [1:0] w_bat_n = r_super ? w_bat_s_n : w_bat_u_n;
   wire [31:0] w_bat_u = bat[{!r_do_l1i, w_bat_n, 1'b0}];
   wire [31:0] w_bat_l = bat[{!r_do_l1i, w_bat_n, 1'b1}];
   wire [31:0] w_bat_m = ~({4'd0, w_bat_u[12:2], 17'd0}) & 32'hfffe0000;
   wire [31:0] w_bat_pa = (w_bat_l & w_bat_m) | (r_va & ~w_bat_m);
   /* the other privilege uses the same BAT */
   wire w_bat_s_same = w_bat_s_hit & (w_bat_s_n == w_bat_n);
   wire w_bat_u_same = w_bat_u_hit & (w_bat_u_n == w_bat_n);

   /* ---- segment and hash ---- */
   wire [31:0] w_sr = sr[r_va[31:28]];
   wire [23:0] w_vsid = w_sr[23:0];
   wire [15:0] w_pi = r_va[27:12];
   wire [18:0] w_hash1 = w_vsid[18:0] ^ {3'd0, w_pi};
   wire [18:0] w_hash = r_h ? ~w_hash1 : w_hash1;
   wire [31:0] w_pteg = {sdr1[31:25], sdr1[24:16] | (w_hash[18:10] & sdr1[8:0]), w_hash[9:0], 6'd0};
   wire [31:0] w_want = {1'b1, w_vsid, r_h, w_pi[15:10]};
   wire [31:0] w_line = w_pteg + {26'd0, r_k, 4'd0};
   /* R, and C for a mark walk */
   wire [31:0] w_set = 32'h100 | (r_do_mark ? 32'h80 : 32'h0);

   /* the response line: which PTE (if either) is the one looked for */
   wire w_m0 = (bswap(mem_rsp_data[31:0]) == w_want);
   wire w_m1 = (bswap(mem_rsp_data[95:64]) == w_want);
   wire [31:0] w_w1 = w_m0 ? bswap(mem_rsp_data[63:32]) : bswap(mem_rsp_data[127:96]);
   /* PP under a key (interpret.cc xlate): key 0 reads everything and writes
    * PP != 3; key 1 reads PP != 0 and writes PP = 2 */
   wire [1:0] w_pp = w_w1[1:0];
   wire w_s_r = w_sr[30] ? (w_pp != 2'd0) : 1'b1;
   wire w_s_w = w_sr[30] ? (w_pp == 2'd2) : (w_pp != 2'd3);
   wire w_u_r = w_sr[29] ? (w_pp != 2'd0) : 1'b1;
   wire w_u_w = w_sr[29] ? (w_pp == 2'd2) : (w_pp != 2'd3);
   wire w_req_r = r_super ? w_s_r : w_u_r;

   assign mem_req_valid = r_mem_req;
   assign mem_req_addr = `PA_WIDTH'(w_line);
   assign mem_req_data = {bswap(w_set), bswap(w_want), bswap(w_set), bswap(w_want)};
   assign l1i_rsp_valid = r_l1i_rsp;
   assign l1d_rsp_valid = r_l1d_rsp;
   assign page_walk_rsp = r_rsp;

   always_comb
     begin
	n_state = r_state;
	n_va = r_va;
	n_do_l1i = r_do_l1i;
	n_do_mark = r_do_mark;
	n_super = r_super;
	n_l1i_req = r_l1i_req | l1i_req;
	n_l1d_req = r_l1d_req | l1d_req;
	n_mem_req = r_mem_req;
	n_l1i_rsp = 1'b0;
	n_l1d_rsp = 1'b0;
	n_h = r_h;
	n_k = r_k;
	n_rsp = r_rsp;
	n_redo = (r_redo | tlb_flush) & (r_state != IDLE);
	if(mem_req_ack)
	  begin
	     n_mem_req = 1'b0;
	  end
	case(r_state)
	  IDLE:
	    begin
	       n_h = 1'b0;
	       n_k = 2'd0;
	       n_rsp = '0;
	       n_rsp.level = 2'd3;
	       if(n_l1d_req)
		 begin
		    n_l1d_req = 1'b0;
		    n_do_mark = l1d_mark;
		    n_do_l1i = 1'b0;
		    n_super = l1d_super;
		    n_va = l1d_va;
		    n_state = XLATE;
		 end
	       else if(n_l1i_req)
		 begin
		    n_l1i_req = 1'b0;
		    n_do_mark = 1'b0;
		    n_do_l1i = 1'b1;
		    n_super = l1i_super;
		    n_va = l1i_va;
		    n_state = XLATE;
		 end
	    end
	  XLATE:
	    begin
	       n_h = 1'b0;
	       n_k = 2'd0;
	       n_redo = 1'b0;
	       n_rsp = '0;
	       n_rsp.level = 2'd3;
	       if(tlb_flush)
		 begin
		    /* SR/BAT state changing under this cycle's lookup */
		    n_state = XLATE;
		 end
	       else if(w_bat_hit)
		 begin
		    /* PP 0: no access; 1, 3: read only; 2: read/write */
		    n_rsp.ppn = {4'd0, w_bat_pa[31:12]};
		    n_rsp.c = !w_bat_l[5];
		    n_rsp.m = 1'b1;
		    n_rsp.acc = {r_super | w_bat_s_same, !r_super | w_bat_u_same,
				 w_bat_l[1:0] == 2'd2, w_bat_l[1:0] != 2'd0,
				 w_bat_l[1:0] == 2'd2, w_bat_l[1:0] != 2'd0};
		    n_state = DONE;
		 end
	       else if(w_sr[31] || (r_do_l1i && w_sr[28]))
		 begin
		    /* a direct-store segment, or a fetch from a no-execute one */
		    n_rsp.fault = 1'b1;
		    n_rsp.ft = r_do_l1i ? FT_PRIVILEGE : FT_INVALID;
		    n_state = DONE;
		 end
	       else
		 begin
		    n_state = RD;
		 end
	    end
	  RD:
	    begin
	       n_mem_req = 1'b1;
	       n_state = RD_WAIT;
	    end
	  RD_WAIT:
	    begin
	       if(mem_rsp_valid)
		 begin
		    if(r_redo || tlb_flush)
		      begin
			 n_state = XLATE;
		      end
		    else if(w_m0 || w_m1)
		      begin
			 n_rsp.ppn = {4'd0, w_w1[31:12]};
			 n_rsp.c = !w_w1[5];
			 n_rsp.m = w_w1[7] | r_do_mark;
			 /* a privilege a BAT covers is the BAT's, not this PTE's */
			 n_rsp.acc = {!w_bat_s_hit, !w_bat_u_hit, w_s_w, w_s_r, w_u_w, w_u_r};
			 if(r_do_l1i && w_w1[3])
			   begin
			      /* G: no fetch from guarded storage (after protection) */
			      n_rsp.fault = 1'b1;
			      n_rsp.ft = w_req_r ? FT_PRIVILEGE : FT_PROTECTION;
			   end
			 n_state = DONE;
		      end
		    else if(r_k != 2'd3)
		      begin
			 n_k = r_k + 2'd1;
			 n_state = RD;
		      end
		    else if(!r_h)
		      begin
			 n_h = 1'b1;
			 n_k = 2'd0;
			 n_state = RD;
		      end
		    else
		      begin
			 n_rsp.fault = 1'b1;
			 n_rsp.ft = FT_INVALID;
			 n_state = DONE;
		      end
		 end
	    end
	  DONE:
	    begin
	       if(r_redo || tlb_flush)
		 begin
		    n_state = XLATE;
		 end
	       else
		 begin
		    n_l1i_rsp = r_do_l1i;
		    n_l1d_rsp = !r_do_l1i;
		    n_state = IDLE;
		 end
	    end
	  default:
	    begin
	    end
	endcase // case (r_state)
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_state <= IDLE;
	     r_l1i_req <= 1'b0;
	     r_l1d_req <= 1'b0;
	     r_mem_req <= 1'b0;
	     r_l1i_rsp <= 1'b0;
	     r_l1d_rsp <= 1'b0;
	     r_redo <= 1'b0;
	  end
	else
	  begin
	     r_redo <= n_redo;
	     r_state <= n_state;
	     r_l1i_req <= n_l1i_req;
	     r_l1d_req <= n_l1d_req;
	     r_mem_req <= n_mem_req;
	     r_l1i_rsp <= n_l1i_rsp;
	     r_l1d_rsp <= n_l1d_rsp;
	  end
	r_va <= n_va;
	r_do_l1i <= n_do_l1i;
	r_do_mark <= n_do_mark;
	r_super <= n_super;
	r_h <= n_h;
	r_k <= n_k;
	r_rsp <= n_rsp;
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   /* the checker mirrors a walk-time R write (a mark walk is for a store the
    * ISS executes, and it sets R and C itself) */
   always_ff@(posedge clk)
     begin
	if(!reset && (r_state == RD_WAIT) && mem_rsp_valid && !r_do_mark && (w_m0 || w_m1) &&
	   ((w_w1 | w_set) != w_w1))
	  begin
	     mmu_set_ref(64'(32'(w_line + (w_m0 ? 32'd4 : 32'd12))), w_w1 | w_set);
	  end
     end // always_ff@ (posedge clk)

   /* walker accounting (sim only) */
   longint unsigned c_req_i, c_req_d, c_bat, c_rd, c_busy;
   /* the itlb thrash study: outcomes per side, restarts, flushes, and the I
    * walks' pages (page 0, a repeat of the last I walk's page; faulting ones
    * logged, capped) */
   longint unsigned c_ok_i, c_flt_i, c_ok_d, c_flt_d, c_redo, c_flush, c_pg0_i, c_rep_i, c_log;
   logic [19:0] r_last_ivpn;
   wire w_rsp_now = (r_state == DONE) && !(r_redo || tlb_flush);
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     c_req_i <= 0;
	     c_req_d <= 0;
	     c_bat <= 0;
	     c_rd <= 0;
	     c_busy <= 0;
	     c_ok_i <= 0;
	     c_flt_i <= 0;
	     c_ok_d <= 0;
	     c_flt_d <= 0;
	     c_redo <= 0;
	     c_flush <= 0;
	     c_pg0_i <= 0;
	     c_rep_i <= 0;
	     c_log <= 0;
	     r_last_ivpn <= 20'hfffff;
	  end
	else
	  begin
	     if(tlb_flush)
	       begin
		  c_flush <= c_flush + 1;
	       end
	     if(((r_state == RD_WAIT) && mem_rsp_valid && (r_redo || tlb_flush)) ||
		((r_state == DONE) && (r_redo || tlb_flush)))
	       begin
		  c_redo <= c_redo + 1;
	       end
	     if((r_state == IDLE) && (n_state != IDLE) && n_do_l1i)
	       begin
		  r_last_ivpn <= n_va[31:12];
		  if(n_va[31:12] == 20'd0)
		    begin
		       c_pg0_i <= c_pg0_i + 1;
		    end
		  if(n_va[31:12] == r_last_ivpn)
		    begin
		       c_rep_i <= c_rep_i + 1;
		    end
	       end
	     if(w_rsp_now)
	       begin
		  if(r_do_l1i && r_rsp.fault)
		    begin
		       c_flt_i <= c_flt_i + 1;
		       if(c_log < 20000)
			 begin
			    c_log <= c_log + 1;
			    $display("[IWF] va %x super %0d ft %0d", r_va, r_super, r_rsp.ft);
			 end
		    end
		  else if(r_do_l1i)
		    begin
		       c_ok_i <= c_ok_i + 1;
		    end
		  else if(r_rsp.fault)
		    begin
		       c_flt_d <= c_flt_d + 1;
		    end
		  else
		    begin
		       c_ok_d <= c_ok_d + 1;
		    end
	       end
	     if((r_state == IDLE) && (n_state != IDLE))
	       begin
		  if(n_do_l1i)
		    begin
		       c_req_i <= c_req_i + 1;
		    end
		  else
		    begin
		       c_req_d <= c_req_d + 1;
		    end
	       end
	     if((r_state == XLATE) && w_bat_hit)
	       begin
		  c_bat <= c_bat + 1;
	       end
	     if(r_state == RD)
	       begin
		  c_rd <= c_rd + 1;
	       end
	     if(r_state != IDLE)
	       begin
		  c_busy <= c_busy + 1;
	       end
	  end
     end // always_ff@ (posedge clk)
   final
     begin
	$display("[WALK] requests I %0d D %0d; BAT %0d; PTE line reads %0d; walker busy cycles %0d",
		 c_req_i, c_req_d, c_bat, c_rd, c_busy);
	$display("[WALK] I ok %0d fault %0d (page 0 %0d, repeat page %0d); D ok %0d fault %0d; restarts %0d; flushes %0d",
		 c_ok_i, c_flt_i, c_pg0_i, c_rep_i, c_ok_d, c_flt_d, c_redo, c_flush);
     end // final
`endif
endmodule // mmu_ppc
