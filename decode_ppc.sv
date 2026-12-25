`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

/* somerset: 32-bit PowerPC decode (604-level UISA, user level).  One
 * instruction -> one uop, or two (crack: uop then uop_b, uop not an
 * architectural retirement) -- see SOMERSET_PLAN.md and uop.vh's P_* notes.
 *
 * Architectural indices (interpret.hh arch_reg): 0 the zero register (the
 * "(rA|0)" operand), GPR n = 1 + n, LR 43, CTR 44.  The CR fields and XER[CA]
 * are flag registers (fsrc/fdst 0..7).  XER's CA and {SO, OV} are two more
 * renamed files (xsrc/xdst, uop.vh XCA/XSO) that a uop reads and writes beside
 * its GPRs and CR field: CA writers write XCA, the OE=1 forms read and write
 * XSO, compares and record forms read XSO for SO.  XER's byte count is the
 * integer arch register 42 (mtxer writes it, mfxer reads it).
 *
 * The case arms only set the t_* shape below; uop and uop_b are assembled from
 * it at the end.
 *
 * Anything not handled here (FP, bcctr with a CTR decrement -- an invalid
 * form) is op II.  bcl and bclrl with a decrement (they write CTR and LR) are
 * sequenced (t_dlk, core.sv's string-op sequencer, seq_k): LR's new value is
 * set by an add before the branch, which is the last step.
 *
 * The rest * is op II.  Without --system (oea)
 * an II -- sc too -- halts the core in error mode at it; with it, an II
 * carries its exception (uop.vh EXC_*) and core.sv vectors. */

module decode_ppc(
		  oea,
		  msr_pr,
		  msr_fp,
		  msr_le,
		  irq,
		  irq_ext,
		  xflush,
		  xflush_op,
		  iacc_exc,
		  iacc_mmu,
		  iacc_err,
		  insn,
		  pc,
		  insn_pred,
		  bpu_idx,
		  insn_pred_target,
`ifdef ENABLE_CYCLE_ACCOUNTING
		  fetch_cycle,
`endif
		  uop,
		  uop_b,
		  crack,
		  multi,
		  seq_k,
		  xer_bc,
		  str,
		  str_last,
		  str_drain);
   /* --system (the OEA): the supervisor ops, sc, FP unavailable and the
    * privilege checks; off, all of them are illegal (error mode).  MSR[PR]
    * and MSR[FP] are the committed bits: every MSR writer serializes */
   input logic			oea;
   input logic			msr_pr;
   input logic			msr_fp;
   input logic			msr_le;   /* MSR[LE]: uop.ppc PPC_LE / PPC_LEX */
   input logic			irq;
   input logic			irq_ext;   /* the interrupt is the external one (else the decrementer) */
   input logic			xflush;
   input opcode_t		xflush_op;
   input logic			iacc_exc;
   input 			mmu_fault_t iacc_mmu;
   input logic			iacc_err;
   input logic [31:0]		insn;
   input logic [`M_WIDTH-1:0]	pc;
   input logic			insn_pred;
   input logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;
   input logic [`M_WIDTH-1:0]	insn_pred_target;
`ifdef ENABLE_CYCLE_ACCOUNTING
   input logic [63:0]		fetch_cycle;
`endif
   output			uop_t uop;
   output			uop_t uop_b;
   output logic			crack;
   /* lmw/stmw: uop is the rD access; core.sv's sequencer repeats it for
    * rD+1 .. r31 at +4, +8, ... (only the r31 one retires the instruction) */
   output logic			multi;
   /* string ops (lswi lswx stswi stswx): seq_k is the sequencer's step; str_last
    * marks the step that retires the instruction; str_drain (lswx, stswx) asks
    * core.sv to drain the machine before step 0, so xer_bc (the committed XER
    * byte count) is the one this instruction reads */
   input logic [5:0]		seq_k;
   input logic [6:0]		xer_bc;
   output logic			str;
   output logic			str_last;
   output logic			str_drain;

   localparam LGP = `LG_PRF_ENTRIES;
   localparam logic [LGP-1:0] AR_LR = 'd43;
   localparam logic [LGP-1:0] AR_CTR = 'd44;
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   localparam logic [LGP-1:0] AR_T0 = 'd45;
   localparam logic [LGP-1:0] AR_T1 = 'd46;
   localparam logic [LGP-1:0] AR_T2 = 'd47;
   localparam logic [LGP-1:0] AR_XER = 'd42;   /* XER's byte count */

   generate
      if((1 << `LG_PRF_ENTRIES) < 48)
	begin
	   $error("decode_ppc: LG_PRF_ENTRIES too small for the arch registers");
	end
   endgenerate

   wire [5:0]			opcd = insn[31:26];
   wire [4:0]			rd = insn[25:21];   /* rD / rS / BO / crfD<<2 */
   wire [4:0]			ra = insn[20:16];   /* rA / BI */
   wire [4:0]			rb = insn[15:11];   /* rB / SH */
   wire				rc = insn[0];
   wire				oe = insn[10];
   wire [9:0]			xo = insn[10:1];
   wire [8:0]			xo9 = insn[9:1];
   wire [2:0]			crfd = insn[25:23];
   wire [2:0]			crfs = insn[20:18];

   /* GPR n's architectural index */
   wire [LGP-1:0]		w_rd = {{(LGP-5){1'b0}}, rd} + 'd1;
   wire [LGP-1:0]		w_ra = {{(LGP-5){1'b0}}, ra} + 'd1;
   wire [LGP-1:0]		w_rb = {{(LGP-5){1'b0}}, rb} + 'd1;
   /* FPR n's architectural index (the FP RAT) */
   wire [LGP-1:0]		w_frd = {{(LGP-5){1'b0}}, rd};
   wire [LGP-1:0]		w_frb = {{(LGP-5){1'b0}}, rb};
   wire [LGP-1:0]		w_fra = {{(LGP-5){1'b0}}, ra};
   wire [LGP-1:0]		w_frc = {{(LGP-5){1'b0}}, insn[10:6]};
   wire [4:0]			xo5 = insn[5:1];   /* the A-form FP ops */
   /* (rA|0) */
   wire [LGP-1:0]		w_ra0 = (ra == 5'd0) ? 'd0 : w_ra;
   wire [31:0]			w_simm = {{16{insn[15]}}, insn[15:0]};
   wire [31:0]			w_uimm = {16'd0, insn[15:0]};
   /* the alignment exception's DSISR[15:31] (PEM 6.4.6, interpret.cc align_dsisr),
    * for whichever uop of the instruction faults: the opcode bits (X-form:
    * insn[29:30], [25], [21:24]; D-form: insn[5], [1:4]), rD/rS/frD/frS and rA.
    * Graphing Calculator's misaligned lfd showed why every form needs it: with
    * the opcode bits 0, the Mac ROM's handler emulated it as an integer load. */
   wire [16:0]			w_align_dsisr = (opcd == 6'd31) ? {insn[2:1], insn[6], insn[10:7], rd, ra} :
				{2'b00, insn[26], insn[30:27], rd, ra};
   wire [31:0]			w_shimm = {insn[15:0], 16'd0};
   /* mfspr/mtspr: SPR number, halves swapped */
   wire [9:0]			w_spr = {rb, ra};
   /* the OEA SPRs (interpret.cc oea_spr): those mfspr reads, those mtspr
    * writes.  TBL/TBU read as 268/269 and write as 284/285; a PVR write is
    * ignored.  Bit 4 set: supervisor only */
   wire				w_spr_any = (w_spr == 10'd18) | (w_spr == 10'd19) | (w_spr == 10'd22) |
				(w_spr == 10'd25) | (w_spr == 10'd26) | (w_spr == 10'd27) |
				((w_spr >= 10'd272) & (w_spr <= 10'd275)) | (w_spr == 10'd282) |
				(w_spr == 10'd287) | ((w_spr >= 10'd528) & (w_spr <= 10'd543)) |
				((w_spr >= 10'd952) & (w_spr <= 10'd959)) |
				(w_spr == 10'd1008) | (w_spr == 10'd1009) | (w_spr == 10'd1010) |
				(w_spr == 10'd1013) | (w_spr == 10'd1023);
`ifdef PPC_750
   /* the 750's own: L2CR, ICTC, THRM1-3 */
   wire				w_spr_750 = (w_spr == 10'd1017) | ((w_spr >= 10'd1019) & (w_spr <= 10'd1022));
`else
   wire				w_spr_750 = 1'b0;
`endif
   wire				w_spr_mf_ok = w_spr_any | w_spr_750 | (w_spr == 10'd268) | (w_spr == 10'd269);
   wire				w_spr_mt_ok = w_spr_any | w_spr_750 | (w_spr == 10'd284) | (w_spr == 10'd285);
   /* every FP instruction, loads and stores included (interpret.cc is_fp_insn) */
   wire				w_fp_insn = ((opcd >= 6'd48) & (opcd <= 6'd55)) | (opcd == 6'd59) | (opcd == 6'd63) |
				((opcd == 6'd31) & ((xo == 10'd535) | (xo == 10'd567) | (xo == 10'd599) |
						    (xo == 10'd631) | (xo == 10'd663) | (xo == 10'd695) |
						    (xo == 10'd727) | (xo == 10'd759) | (xo == 10'd983)));
   /* update forms: rA != 0, and a load's rA != rD */
   wire				w_upd_ok_ld = (ra != 5'd0) & (ra != rd);
   wire				w_upd_ok_st = (ra != 5'd0);
   /* mullw divw divwu: the XO forms on the multiplier / divider */
   wire				w_xo_mdu = (xo9 == 9'd235) | (xo9 == 9'd491) | (xo9 == 9'd459);
   /* adde subfe addze addme subfze subfme: CA in (and out) */
   wire				w_xo_ca_in = (xo9 == 9'd138) | (xo9 == 9'd136) | (xo9 == 9'd202) |
				(xo9 == 9'd234) | (xo9 == 9'd200) | (xo9 == 9'd232);

   /* the CR logical ops' 3-bit code (P_CRLOG imm[8:6]) */
   logic [2:0]			t_crlog_code;
   logic			t_crlog;
   always_comb
     begin
	t_crlog = 1'b1;
	case(xo)
	  10'd257: t_crlog_code = 3'd0;   /* crand */
	  10'd449: t_crlog_code = 3'd1;   /* cror */
	  10'd193: t_crlog_code = 3'd2;   /* crxor */
	  10'd225: t_crlog_code = 3'd3;   /* crnand */
	  10'd33:  t_crlog_code = 3'd4;   /* crnor */
	  10'd289: t_crlog_code = 3'd5;   /* creqv */
	  10'd129: t_crlog_code = 3'd6;   /* crandc */
	  10'd417: t_crlog_code = 3'd7;   /* crorc */
	  default:
	    begin
	       t_crlog_code = 3'd0;
	       t_crlog = 1'b0;
	    end
	endcase
     end // always_comb

   /* mtcrf with exactly one FXM bit: its field */
   wire [7:0]			fxm = insn[19:12];
   wire				w_fxm_one = (fxm != 8'd0) & ((fxm & (fxm - 8'd1)) == 8'd0);
   wire [2:0]			w_fxm_field = fxm[7] ? 3'd0 : fxm[6] ? 3'd1 : fxm[5] ? 3'd2 : fxm[4] ? 3'd3 :
				fxm[3] ? 3'd4 : fxm[2] ? 3'd5 : fxm[1] ? 3'd6 : 3'd7;

   /* ---- the shape of uop (and of uop_b when cracked) ---- */
   opcode_t			t_op;
   logic [LGP-1:0]		t_srcA, t_srcB, t_srcC, t_dst;
   logic			t_srcA_v, t_srcB_v, t_srcC_v, t_dst_v;
   logic [31:0]			t_imm32;      /* operand 2 when !t_srcB_v (or the op's own field) */
   logic			t_fsrc_v, t_fdst_v;
   logic [3:0]			t_fsrc, t_fdst;
   logic [1:0]			t_xsrc_v, t_xdst_v;   /* XER files read / written, [XCA] [XSO] */
   logic			t_rec;        /* record form: CR0 from the result */
   logic			t_int, t_mem, t_store, t_br, t_ser, t_call, t_ret;
   logic			t_bru_ctr;   /* bc decrementing CTR, no link: the branch queue */
   logic [4:0]			t_cond;
   logic [13:0]			t_ppc;
   logic			t_crack;
   logic			t_ea_upd;     /* store with update: dual-dispatched (uop.ea_upd) */
   logic			t_multi;
   logic			t_str, t_str_st, t_str_x;   /* string op: store form, count from XER */
   /* decrement-and-link (bdnzl, bdnzlrl, ...): sequenced, t_dlk_last the branch step */
   logic			t_dlk;
   logic [5:0]			t_dlk_last;
   /* FP: which of srcA/srcB/srcC/dst name FPRs (arch index = the FPR number),
    * and a compute op for the FP queue */
   logic			t_fp_srcA_v, t_fp_srcB_v, t_fp_srcC_v, t_fp_dst_v, t_fp;
   /* uop_b, when cracked: an ALU op rd = srcA + operand 2 (update forms), or
    * P_REC of t_b_srcA (record forms) */
   opcode_t			t_b_op;
   logic [LGP-1:0]		t_b_srcA, t_b_srcB, t_b_dst;
   logic			t_b_srcB_v;
   logic			t_b_mem;   /* uop b is a load (t_b_op) from 0(t_b_srcA) */
   logic [31:0]			t_b_imm32;
   logic			t_b_rec;

   always_comb
     begin
	t_op = II;
	t_srcA = 'd0;
	t_srcB = 'd0;
	t_srcC = 'd0;
	t_dst = 'd0;
	t_srcA_v = 1'b0;
	t_srcB_v = 1'b0;
	t_srcC_v = 1'b0;
	t_dst_v = 1'b0;
	t_imm32 = 32'd2;   /* an II's trap type: illegal */
	t_fsrc_v = 1'b0;
	t_fdst_v = 1'b0;
	t_fsrc = 4'd0;
	t_fdst = 4'd0;
	t_rec = 1'b0;
	t_int = 1'b0;
	t_mem = 1'b0;
	t_store = 1'b0;
	t_br = 1'b0;
	t_bru_ctr = 1'b0;
	t_ser = 1'b0;
	t_call = 1'b0;
	t_ret = 1'b0;
	t_cond = 5'd0;
	t_ppc = 14'd0;
	t_crack = 1'b0;
	t_ea_upd = 1'b0;
	t_multi = 1'b0;
	t_str = 1'b0;
	t_dlk = 1'b0;
	t_dlk_last = 6'd0;
	t_str_st = 1'b0;
	t_str_x = 1'b0;
	t_fp_srcA_v = 1'b0;
	t_fp_srcB_v = 1'b0;
	t_fp_srcC_v = 1'b0;
	t_fp_dst_v = 1'b0;
	t_fp = 1'b0;
	t_b_op = S_ADD;
	t_b_srcA = 'd0;
	t_b_srcB = 'd0;
	t_b_dst = 'd0;
	t_b_srcB_v = 1'b0;
	t_b_mem = 1'b0;
	t_b_imm32 = 32'd0;
	t_b_rec = 1'b0;
	t_xsrc_v = 2'd0;
	t_xdst_v = 2'd0;

	if(irq)
	  begin
	     t_imm32 = {24'd0, irq_ext ? `EXC_EXT : `EXC_DEC};   /* the interrupt replaces the instruction */
	  end
	else if(xflush)
	  begin
	     t_op = xflush_op;
	     t_int = 1'b1;
	     t_ser = 1'b1;
	     t_srcA_v = 1'b1;
	  end
	else if(iacc_exc)
	  begin
	     t_imm32 = {24'd0, `EXC_ISI};
	  end
	else if(iacc_err)
	  begin
	     t_imm32 = 32'h21;
	  end
	else
	  begin
	     case(opcd)
	       6'd7: /* mulli */
		 begin
		    t_op = P_MULLW;
		    t_int = 1'b1;
		    t_srcA = w_ra;
		    t_srcA_v = 1'b1;
		    t_imm32 = w_simm;
		    t_dst = w_rd;
		    t_dst_v = 1'b1;
		 end
	       6'd8: /* subfic */
		 begin
		    t_op = P_SUBFC;
		    t_int = 1'b1;
		    t_srcA = w_ra;
		    t_srcA_v = 1'b1;
		    t_imm32 = w_simm;
		    t_dst = w_rd;
		    t_dst_v = 1'b1;
		    t_xdst_v[`XCA] = 1'b1;
		 end
	       6'd10, 6'd11: /* cmpli cmpi (L must be 0) */
		 begin
		    if(!insn[21])
		      begin
			 t_op = opcd[0] ? P_CMP : P_CMPL;
			 t_int = 1'b1;
			 t_srcA = w_ra;
			 t_srcA_v = 1'b1;
			 t_imm32 = opcd[0] ? w_simm : w_uimm;
			 t_dst_v = 1'b1;   /* the flag writer's dummy register */
			 t_xsrc_v[`XSO] = 1'b1;   /* SO */
			 t_fdst_v = 1'b1;
			 t_fdst = {1'b0, crfd};
		      end
		 end
	       6'd12, 6'd13: /* addic addic. */
		 begin
		    t_op = P_ADDC;
		    t_int = 1'b1;
		    t_srcA = w_ra;
		    t_srcA_v = 1'b1;
		    t_imm32 = w_simm;
		    t_dst = w_rd;
		    t_dst_v = 1'b1;
		    t_xdst_v[`XCA] = 1'b1;
		    t_rec = opcd[0];
		 end
	       6'd14, 6'd15: /* addi addis */
		 begin
		    t_op = S_ADD;
		    t_int = 1'b1;
		    t_srcA = w_ra0;
		    t_srcA_v = 1'b1;
		    t_imm32 = opcd[0] ? w_shimm : w_simm;
		    t_dst = w_rd;
		    t_dst_v = 1'b1;
		 end
	       6'd16: /* bc */
		 begin
		    if(!rd[2] & rc & (seq_k == 6'd0))
		      begin
			 /* a decrementing bcl (bdnzl, bdzl, ...), step 0: LR = pc + 4;
			  * step 1 is the decrementing bc below, with no link */
			 t_dlk = 1'b1;
			 t_dlk_last = 6'd1;
			 t_op = S_ADD;
			 t_int = 1'b1;
			 t_srcA = 'd0;   /* the zero register */
			 t_srcA_v = 1'b1;
			 t_imm32 = pc[31:0] + 32'd4;
			 t_dst = AR_LR;
			 t_dst_v = 1'b1;
		      end
		    else
		      begin
			 t_dlk = !rd[2] & rc;
			 t_dlk_last = 6'd1;
			 t_op = P_BC;
			 t_int = 1'b1;
			 t_br = 1'b1;
			 t_imm32 = {{16{insn[15]}}, insn[15:2], 2'b00};
			 t_cond = {1'b0, rd[4:1]};
			 t_ppc[`PPC_BI] = ra[1:0];
			 t_ppc[`PPC_AA] = insn[1];
			 t_ppc[`PPC_LK] = rc & rd[2];   /* a decrementing bcl linked in step 0 */
			 t_fsrc_v = !rd[4];
			 t_fsrc = {1'b0, ra[4:2]};
			 if(!rd[2])
			   begin
			      t_srcA = AR_CTR;
			      t_srcA_v = 1'b1;
			      t_dst = AR_CTR;
			      t_dst_v = 1'b1;
			      t_bru_ctr = !rc;
			   end
			 else if(rc)
			   begin
			      t_dst = AR_LR;
			      t_dst_v = 1'b1;
			      t_call = 1'b1;
			   end
		      end
		 end
	       6'd18: /* b ba bl bla */
		 begin
		    t_op = P_B;
		    t_int = 1'b1;
		    t_br = 1'b1;
		    t_imm32 = {{6{insn[25]}}, insn[25:2], 2'b00};
		    t_ppc[`PPC_AA] = insn[1];
		    t_ppc[`PPC_LK] = rc;
		    t_call = rc;
		    t_dst = AR_LR;
		    t_dst_v = rc;
		 end
	       6'd19:
		 begin
		    if(xo == 10'd0) /* mcrf: P_MTCRF1 with imm[15], from the flag source */
		      begin
			 t_op = P_MTCRF1;
			 t_int = 1'b1;
			 t_imm32 = 32'h8000;
			 t_dst_v = 1'b1;
			 t_fsrc_v = 1'b1;
			 t_fsrc = {1'b0, crfs};
			 t_fdst_v = 1'b1;
			 t_fdst = {1'b0, crfd};
		      end
		    else if((xo == 10'd16) && !rd[2] && rc && (seq_k != 6'd2))
		      begin
			 /* a decrementing bclrl (bdnzlrl, ...): step 0 T0 = LR (the
			  * target), step 1 LR = pc + 4, step 2 the decrementing bclr
			  * below with its target from T0 */
			 t_dlk = 1'b1;
			 t_dlk_last = 6'd2;
			 t_op = S_ADD;
			 t_int = 1'b1;
			 t_srcA = (seq_k == 6'd0) ? AR_LR : 'd0;
			 t_srcA_v = 1'b1;
			 t_imm32 = (seq_k == 6'd0) ? 32'd0 : (pc[31:0] + 32'd4);
			 t_dst = (seq_k == 6'd0) ? AR_T0 : AR_LR;
			 t_dst_v = 1'b1;
		      end
		    else if((((xo == 10'd16) || (xo == 10'd528)) && rd[2]) ||
			    ((xo == 10'd16) && !rd[2])) /* bclr bcctr; bclr may decrement (bdzlr, AIX strncpy) */
		      begin
			 t_op = (xo == 10'd16) ? P_BCLR : P_BCCTR;
			 t_int = 1'b1;
			 t_br = 1'b1;
			 t_imm32 = 32'd0;
			 t_cond = {1'b0, rd[4:1]};
			 t_ppc[`PPC_BI] = ra[1:0];
			 t_ppc[`PPC_LK] = rc;
			 t_srcA = (xo == 10'd16) ? AR_LR : AR_CTR;
			 t_srcA_v = 1'b1;
			 t_fsrc_v = !rd[4];
			 t_fsrc = {1'b0, ra[4:2]};
			 t_dst = AR_LR;
			 t_dst_v = rc;
			 t_call = rc;
			 if(!rd[2])
			   begin
			      /* decrementing bclr: CTR in srcA (exec's w_p_ctr), the
			       * target LR in srcB (bclrl's step 2: the old LR, in T0),
			       * the decremented CTR written back, no link */
			      t_dlk = rc;
			      t_dlk_last = 6'd2;
			      t_srcA = AR_CTR;
			      t_srcB = rc ? AR_T0 : AR_LR;
			      t_srcB_v = 1'b1;
			      t_dst = AR_CTR;
			      t_dst_v = 1'b1;
			      t_ppc[`PPC_LK] = 1'b0;
			      t_call = 1'b0;
			   end
			 /* blr: BO = 1z1zz (branch always), no link */
			 t_ret = (xo == 10'd16) & rd[4] & rd[2] & !rc;
		      end
		    else if(t_crlog && (rd[4:2] == ra[4:2]) && (rd[4:2] == rb[4:2])) /* one field only */
		      begin
			 t_op = P_CRLOG;
			 t_int = 1'b1;
			 t_imm32 = {23'd0, t_crlog_code, ra[1:0], rb[1:0], rd[1:0]};
			 t_dst_v = 1'b1;
			 t_fsrc_v = 1'b1;
			 t_fsrc = {1'b0, rd[4:2]};
			 t_fdst_v = 1'b1;
			 t_fdst = {1'b0, rd[4:2]};
		      end
		    else if(t_crlog) /* several fields: serializing, in place */
		      begin
			 t_op = P_CRLOG_SER;
			 t_int = 1'b1;
			 t_ser = 1'b1;
			 t_imm32 = {14'd0, t_crlog_code, ra, rb, rd};
		      end
		    else if(xo == 10'd150) /* isync: drain and refetch */
		      begin
			 t_op = NOP;
			 t_int = 1'b1;
			 t_ser = 1'b1;
		      end
		 end
	       6'd20, 6'd21, 6'd23: /* rlwimi rlwinm rlwnm: imm = {sh, mb, me} */
		 begin
		    t_op = (opcd == 6'd20) ? P_RLWIMI : P_RLWINM;
		    t_int = 1'b1;
		    t_srcA = w_rd;
		    t_srcA_v = 1'b1;
		    /* rlwimi: operand 2 = the old rA; rlwnm: the shift register */
		    t_srcB = (opcd == 6'd20) ? w_ra : w_rb;
		    t_srcB_v = (opcd == 6'd20) | (opcd == 6'd23);
		    t_imm32 = {17'd0, rb, insn[10:6], insn[5:1]};
		    t_dst = w_ra;
		    t_dst_v = 1'b1;
		    t_rec = rc;
		 end
	       6'd24, 6'd25, 6'd26, 6'd27: /* ori oris xori xoris */
		 begin
		    t_int = 1'b1;
		    if((opcd == 6'd24) && (insn[25:0] == 26'd0))
		      begin
			 t_op = NOP;   /* ori 0,0,0 */
		      end
		    else
		      begin
			 t_op = opcd[1] ? S_XOR : S_OR;
			 t_srcA = w_rd;
			 t_srcA_v = 1'b1;
			 t_imm32 = opcd[0] ? w_shimm : w_uimm;
			 t_dst = w_ra;
			 t_dst_v = 1'b1;
		      end
		 end
	       6'd3: /* twi: trap if the TO conditions hold for rA vs SIMM */
		 begin
		    t_op = P_TW;
		    t_int = 1'b1;
		    t_srcA = w_ra;
		    t_srcA_v = 1'b1;
		    t_imm32 = w_simm;
		    t_cond = rd;
		 end
	       6'd28, 6'd29: /* andi. andis. */
		 begin
		    t_op = S_AND;
		    t_int = 1'b1;
		    t_srcA = w_rd;
		    t_srcA_v = 1'b1;
		    t_imm32 = opcd[0] ? w_shimm : w_uimm;
		    t_dst = w_ra;
		    t_dst_v = 1'b1;
		    t_rec = 1'b1;
		 end
	       6'd31:
		 begin
		    case(xo9)
		      /* XO-form arithmetic.  OE = 1 (not mulhw/mulhwu, which have none):
		       * XSO renamed in the ALU; mullwo/divwo/divwuo serialize and
		       * write OV/SO (and CR0) in place at completion */
		      9'd266, 9'd40, 9'd104, 9'd10, 9'd8, 9'd138, 9'd136, 9'd202, 9'd234, 9'd200, 9'd232,
		      9'd235, 9'd75, 9'd11, 9'd491, 9'd459:
			begin
			   if(!oe || ((xo9 != 9'd75) && (xo9 != 9'd11)))
			     begin
				t_int = 1'b1;
				t_srcA = w_ra;
				t_srcA_v = 1'b1;
				t_srcB = w_rb;
				t_srcB_v = 1'b1;
				t_dst = w_rd;
				t_dst_v = 1'b1;
				t_rec = rc;
				case(xo9)
				  9'd266: t_op = S_ADD;
				  9'd40:  t_op = P_SUBF;
				  9'd104: t_op = P_SUBF;    /* neg: ~rA + 0 + 1 */
				  9'd10:  t_op = P_ADDC;
				  9'd8:   t_op = P_SUBFC;
				  9'd138: t_op = P_ADDE;
				  9'd136: t_op = P_SUBFE;
				  9'd202: t_op = P_ADDE;    /* addze */
				  9'd234: t_op = P_ADDE;    /* addme */
				  9'd200: t_op = P_SUBFE;   /* subfze */
				  9'd232: t_op = P_SUBFE;   /* subfme */
				  9'd235: t_op = P_MULLW;
				  9'd75:  t_op = P_MULHW;
				  9'd11:  t_op = P_MULHWU;
				  9'd491: t_op = P_DIVW;
				  default: t_op = P_DIVWU;
				endcase
				/* the forms with a constant operand 2 */
				if((xo9 == 9'd104) || (xo9 == 9'd202) || (xo9 == 9'd200))
				  begin
				     t_srcB_v = 1'b0;
				     t_imm32 = 32'd0;
				  end
				else if((xo9 == 9'd234) || (xo9 == 9'd232))
				  begin
				     t_srcB_v = 1'b0;
				     t_imm32 = 32'hffffffff;
				  end
				/* CA writers and readers; the OE=1 forms read and write {SO, OV} */
				t_xdst_v[`XCA] = (xo9 == 9'd10) | (xo9 == 9'd8) | w_xo_ca_in;
				t_xsrc_v[`XCA] = w_xo_ca_in;
				t_xdst_v[`XSO] = oe & !w_xo_mdu;
				t_xsrc_v[`XSO] = oe & !w_xo_mdu;
				t_ppc[`PPC_OE] = oe;
				if(oe && w_xo_mdu)
				  begin
				     t_ser = 1'b1;
				     t_ppc[`PPC_RC] = rc;
				     t_rec = 1'b0;
				  end
			     end
			end
		      default:
			begin
			   case(xo)
			     10'd0, 10'd32: /* cmp cmpl */
			       begin
				  if(!insn[21])
				    begin
				       t_op = (xo == 10'd0) ? P_CMP : P_CMPL;
				       t_int = 1'b1;
				       t_srcA = w_ra;
				       t_srcA_v = 1'b1;
				       t_srcB = w_rb;
				       t_srcB_v = 1'b1;
				       t_dst_v = 1'b1;
				       t_xsrc_v[`XSO] = 1'b1;   /* SO */
				       t_fdst_v = 1'b1;
				       t_fdst = {1'b0, crfd};
				    end
			       end
			     /* logical and shifts: rS in the rd field, the result in rA */
			     10'd28, 10'd60, 10'd124, 10'd284, 10'd316, 10'd412, 10'd444, 10'd476,
			     10'd24, 10'd536, 10'd792, 10'd824, 10'd26, 10'd922, 10'd954:
			       begin
				  t_int = 1'b1;
				  t_srcA = w_rd;
				  t_srcA_v = 1'b1;
				  t_srcB = w_rb;
				  t_srcB_v = 1'b1;
				  t_dst = w_ra;
				  t_dst_v = 1'b1;
				  t_rec = rc;
				  case(xo)
				    10'd28:  t_op = S_AND;
				    10'd60:  t_op = S_ANDN;
				    10'd124: t_op = P_NOR;
				    10'd284: t_op = S_XNOR;
				    10'd316: t_op = S_XOR;
				    10'd412: t_op = S_ORN;
				    10'd444: t_op = S_OR;
				    10'd476: t_op = P_NAND;
				    10'd24:  t_op = P_SLW;
				    10'd536: t_op = P_SRW;
				    10'd792: t_op = P_SRAW;
				    10'd824: t_op = P_SRAW;   /* srawi */
				    10'd26:  t_op = P_CNTLZW;
				    10'd922: t_op = P_EXTSH;
				    default: t_op = P_EXTSB;
				  endcase
				  if((xo == 10'd824) || (xo == 10'd26) || (xo == 10'd922) || (xo == 10'd954))
				    begin
				       t_srcB_v = 1'b0;
				       t_imm32 = {27'd0, rb};
				    end
				  t_xdst_v[`XCA] = (xo == 10'd792) | (xo == 10'd824);
			       end
			     10'd19: /* mfcr: serializing, the committed fields */
			       begin
				  t_op = P_MFCR;
				  t_int = 1'b1;
				  t_ser = 1'b1;
				  t_dst = w_rd;
				  t_dst_v = 1'b1;
			       end
			     10'd512: /* mcrxr: CRn = {SO, OV, CA, 0}, then SO, OV, CA = 0 */
			       begin
				  t_op = P_MCRXR;
				  t_int = 1'b1;
				  t_dst_v = 1'b1;
				  t_fdst_v = 1'b1;
				  t_fdst = {1'b0, crfd};
				  t_xsrc_v = 2'b11;
				  t_xdst_v = 2'b11;
			       end
			     10'd144: /* mtcrf: one field renamed; several serialize */
			       begin
				  if(!w_fxm_one)
				    begin
				       t_op = P_MTCRF;
				       t_int = 1'b1;
				       t_ser = 1'b1;
				       t_srcA = w_rd;
				       t_srcA_v = 1'b1;
				       t_imm32 = {24'd0, fxm};
				    end
				  else
				    begin
				       t_op = P_MTCRF1;
				       t_int = 1'b1;
				       t_srcA = w_rd;
				       t_srcA_v = 1'b1;
				       t_imm32 = {29'd0, w_fxm_field};
				       t_dst_v = 1'b1;
				       t_fdst_v = 1'b1;
				       t_fdst = {1'b0, w_fxm_field};
				    end
			       end
			     10'd339: /* mfspr: XER, LR, CTR */
			       begin
				  if((w_spr == 10'd8) || (w_spr == 10'd9))
				    begin
				       t_op = S_OR;   /* mr */
				       t_int = 1'b1;
				       t_srcA = (w_spr == 10'd8) ? AR_LR : AR_CTR;
				       t_srcA_v = 1'b1;
				       t_imm32 = 32'd0;
				       t_dst = w_rd;
				       t_dst_v = 1'b1;
				    end
				  else if(w_spr == 10'd1)
				    begin
				       t_op = P_MFXER;
				       t_int = 1'b1;
				       t_srcA = AR_XER;
				       t_srcA_v = 1'b1;
				       t_dst = w_rd;
				       t_dst_v = 1'b1;
				       t_xsrc_v = 2'b11;
				    end
			       end
			     10'd467: /* mtspr: XER, LR, CTR */
			       begin
				  if(w_spr == 10'd1)
				    begin
				       t_op = P_MTXER;
				       t_int = 1'b1;
				       t_srcA = w_rd;
				       t_srcA_v = 1'b1;
				       t_dst = AR_XER;
				       t_dst_v = 1'b1;
				       t_xdst_v = 2'b11;
				    end
				  else if((w_spr == 10'd8) || (w_spr == 10'd9))
				    begin
				       t_op = S_OR;
				       t_int = 1'b1;
				       t_srcA = w_rd;
				       t_srcA_v = 1'b1;
				       t_imm32 = 32'd0;
				       t_dst = (w_spr == 10'd8) ? AR_LR : AR_CTR;
				       t_dst_v = 1'b1;
				    end
			       end
			     /* X-form loads and stores, plain and with update */
			     10'd23, 10'd87, 10'd279, 10'd343, 10'd151, 10'd215, 10'd407,
			     10'd55, 10'd119, 10'd311, 10'd375, 10'd183, 10'd247, 10'd439,
			     10'd534, 10'd790, 10'd662, 10'd918:
			       begin
				  /* lwbrx lhbrx stwbrx sthbrx (no update forms: xo[5] = 0)
				   * are the plain ops with PPC_BRX */
				  case(xo)
				    10'd23, 10'd55, 10'd534:   t_op = LW;
				    10'd87, 10'd119:           t_op = LBU;
				    10'd279, 10'd311, 10'd790: t_op = LHU;
				    10'd343, 10'd375:          t_op = LH;
				    10'd151, 10'd183, 10'd662: t_op = SW;
				    10'd215, 10'd247:          t_op = SB;
				    default:                   t_op = SH;
				  endcase
				  t_ppc[`PPC_BRX] = (xo == 10'd534) | (xo == 10'd790) | (xo == 10'd662) | (xo == 10'd918);
				  t_store = (xo == 10'd151) | (xo == 10'd183) | (xo == 10'd215) | (xo == 10'd247) |
					    (xo == 10'd407) | (xo == 10'd439) | (xo == 10'd662) | (xo == 10'd918);
				  /* the update forms have xo[5] set */
				  if(!xo[5] || (t_store ? w_upd_ok_st : w_upd_ok_ld))
				    begin
				       t_mem = 1'b1;
				       t_srcA = xo[5] ? w_ra : w_ra0;
				       t_srcA_v = 1'b1;
				       t_srcC = w_rb;
				       t_srcC_v = 1'b1;
				       t_srcB = w_rd;
				       t_srcB_v = t_store;
				       t_dst = (t_store & xo[5]) ? w_ra : w_rd;
				       t_dst_v = !t_store | xo[5];
				       t_imm32 = 32'd0;
				       /* a store with update is one uop in both the mem and
					* the int queue: the int copy writes rA = rA + rB
					* (t_ea_upd).  A load with update cracks: then rA += rB */
				       t_ea_upd = t_store & xo[5];
				       t_int = t_store & xo[5];
				       if(xo[5] & !t_store & (w_rb == w_rd))
					 begin
					    /* rB = rD: the add would read the loaded rD, so
					     * add first (rA += rB), then load rD from 0(rA).
					     * core.sv retires the two as one (t_upd_pair): a
					     * fault on the load leaves rA as it was */
					    t_crack = 1'b1;
					    t_b_op = t_op;
					    t_b_mem = 1'b1;
					    t_b_srcA = w_ra;
					    t_b_dst = w_rd;
					    t_op = S_ADD;
					    t_mem = 1'b0;
					    t_int = 1'b1;
					    t_srcA = w_ra;
					    t_srcB = w_rb;
					    t_srcB_v = 1'b1;
					    t_srcC_v = 1'b0;
					    t_dst = w_ra;
					 end
				       else if(xo[5] & !t_store)
					 begin
					    t_crack = 1'b1;
					    t_b_op = S_ADD;
					    t_b_srcA = w_ra;
					    t_b_srcB = w_rb;
					    t_b_srcB_v = 1'b1;
					    t_b_dst = w_ra;
					 end
				    end
				  else
				    begin
				       t_op = II;
				       t_store = 1'b0;
				    end
			       end
			     /* lfsx lfsux lfdx lfdux stfsx stfsux stfdx stfdux stfiwx:
			      * xo[7] store, xo[6] double (stfiwx: the raw low word),
			      * xo[5] update */
			     10'd535, 10'd567, 10'd599, 10'd631, 10'd663, 10'd695, 10'd727, 10'd759, 10'd983:
			       begin
				  if(!xo[5] || (ra != 5'd0))
				    begin
				       t_op = xo[7] ? ((xo[6] && (xo != 10'd983)) ? SDC1 : SWC1) :
					      (xo[6] ? LDC1 : LWC1);
				       t_ppc[`PPC_FRAW] = (xo == 10'd983);
				       t_store = xo[7];
				       t_mem = 1'b1;
				       t_srcA = xo[5] ? w_ra : w_ra0;
				       t_srcA_v = 1'b1;
				       t_srcC = w_rb;
				       t_srcC_v = 1'b1;
				       t_srcB = w_frd;
				       t_fp_srcB_v = xo[7];
				       t_dst = xo[7] ? w_ra : w_frd;
				       t_dst_v = xo[7] & xo[5];
				       t_fp_dst_v = !xo[7];
				       t_imm32 = 32'd0;
				       /* as the integer forms: a store with update also runs
					* rA = rA + rB in the int queue; a load with update
					* cracks (rD is an FPR, so rB = rD is no hazard) */
				       t_ea_upd = xo[7] & xo[5];
				       t_int = xo[7] & xo[5];
				       if(xo[5] & !xo[7])
					 begin
					    t_crack = 1'b1;
					    t_b_op = S_ADD;
					    t_b_srcA = w_ra;
					    t_b_srcB = w_rb;
					    t_b_srcB_v = 1'b1;
					    t_b_dst = w_ra;
					 end
				    end
			       end
			     /* tw: trap if the TO conditions hold for rA vs rB */
			     10'd4:
			       begin
				  t_op = P_TW;
				  t_int = 1'b1;
				  t_srcA = w_ra;
				  t_srcA_v = 1'b1;
				  t_srcB = w_rb;
				  t_srcB_v = 1'b1;
				  t_cond = rd;
			       end
			     /* lwarx: a load; retiring, it sets the reservation (core.sv r_resv) */
			     10'd20:
			       begin
				  t_op = LW;
				  t_mem = 1'b1;
				  t_srcA = w_ra0;
				  t_srcA_v = 1'b1;
				  t_srcC = w_rb;
				  t_srcC_v = 1'b1;
				  t_dst = w_rd;
				  t_dst_v = 1'b1;
				  t_imm32 = 32'd0;
				  t_ppc[`PPC_RESV] = 1'b1;
			       end
			     /* stwcx.: serializing, so it allocates with r_resv final.  Held:
			      * a store with update whose int half (P_STWCX) writes a
			      * renamed CR0 (a fault must leave the old one); not held,
			      * core.sv drops the store half at allocation */
			     10'd150:
			       begin
				  t_op = SW;
				  t_mem = 1'b1;
				  t_store = 1'b1;
				  t_srcA = w_ra0;
				  t_srcA_v = 1'b1;
				  t_srcC = w_rb;
				  t_srcC_v = 1'b1;
				  t_srcB = w_rd;
				  t_srcB_v = 1'b1;
				  t_imm32 = 32'd0;
				  t_ea_upd = 1'b1;
				  t_int = 1'b1;
				  t_ser = 1'b1;
				  t_ppc[`PPC_RESV] = 1'b1;
				  t_dst_v = 1'b1;   /* the flag writer's dummy register */
				  t_xsrc_v[`XSO] = 1'b1;   /* SO */
				  t_fdst_v = 1'b1;
				  t_fdst = 4'd0;
			       end
			     /* dcbz: the lmw/stmw sequencer's eight word stores of zero (AR_ZERO)
			      * over the DCBZ_BLOCK-byte block */
			     10'd1014:
			       begin
				  t_op = SW;
				  t_mem = 1'b1;
				  t_store = 1'b1;
				  t_srcA = w_ra0;
				  t_srcA_v = 1'b1;
				  t_srcC = w_rb;
				  t_srcC_v = 1'b1;
				  t_srcB = 'd0;
				  t_srcB_v = 1'b1;
				  t_imm32 = 32'd0;
				  t_multi = 1'b1;
				  t_ppc[`PPC_DCBZ] = 1'b1;
			       end
			     /* lswx lswi stswx stswi: the step program below (w_str_*) */
			     10'd533, 10'd597, 10'd661, 10'd725:
			       begin
				  t_op = S_ADD;
				  t_int = 1'b1;
				  t_multi = 1'b1;
				  t_str = 1'b1;
				  t_str_st = (xo == 10'd661) || (xo == 10'd725);
				  t_str_x = (xo == 10'd533) || (xo == 10'd661);
			       end
			     /* cache hints and ordering: nops (TSO memory, coherent L1I) */
			     10'd54, 10'd86, 10'd246, 10'd278, 10'd982, 10'd598, 10'd854:
			       begin
				  t_op = NOP;
				  t_int = 1'b1;
			       end
			     default:
			       begin
			       end
			   endcase // case (xo)
			end
		    endcase // case (xo9)
		 end
	       /* D-form loads and stores, plain and with update (opcd[0]) */
	       6'd32, 6'd34, 6'd40, 6'd42, 6'd36, 6'd38, 6'd44,
	       6'd33, 6'd35, 6'd41, 6'd43, 6'd37, 6'd39, 6'd45:
		 begin
		    case(opcd)
		      6'd32, 6'd33: t_op = LW;
		      6'd34, 6'd35: t_op = LBU;
		      6'd40, 6'd41: t_op = LHU;
		      6'd42, 6'd43: t_op = LH;
		      6'd36, 6'd37: t_op = SW;
		      6'd38, 6'd39: t_op = SB;
		      default:      t_op = SH;
		    endcase
		    t_store = (opcd == 6'd36) | (opcd == 6'd37) | (opcd == 6'd38) | (opcd == 6'd39) |
			      (opcd == 6'd44) | (opcd == 6'd45);
		    if(!opcd[0] || (t_store ? w_upd_ok_st : w_upd_ok_ld))
		      begin
			 t_mem = 1'b1;
			 t_srcA = opcd[0] ? w_ra : w_ra0;
			 t_srcA_v = 1'b1;
			 t_srcB = w_rd;
			 t_srcB_v = t_store;
			 t_dst = (t_store & opcd[0]) ? w_ra : w_rd;
			 t_dst_v = !t_store | opcd[0];
			 t_imm32 = w_simm;
			 /* a store with update is one uop in both the mem and the int
			  * queue: the int copy writes rA = rA + d (t_ea_upd).  A load
			  * with update cracks */
			 t_ea_upd = t_store & opcd[0];
			 t_int = t_store & opcd[0];
			 if(opcd[0] & !t_store)
			   begin
			      /* then rA += d */
			      t_crack = 1'b1;
			      t_b_op = S_ADD;
			      t_b_srcA = w_ra;
			      t_b_imm32 = w_simm;
			      t_b_dst = w_ra;
			   end
		      end
		    else
		      begin
			 t_op = II;
			 t_store = 1'b0;
		      end
		 end
	       /* lfs lfsu lfd lfdu stfs stfsu stfd stfdu: opcd[2] store, [1] double,
		* [0] update (rA != 0) */
	       6'd48, 6'd49, 6'd50, 6'd51, 6'd52, 6'd53, 6'd54, 6'd55:
		 begin
		    if(!opcd[0] || (ra != 5'd0))
		      begin
			 t_op = opcd[2] ? (opcd[1] ? SDC1 : SWC1) : (opcd[1] ? LDC1 : LWC1);
			 t_store = opcd[2];
			 t_mem = 1'b1;
			 t_srcA = opcd[0] ? w_ra : w_ra0;
			 t_srcA_v = 1'b1;
			 t_srcB = w_frd;
			 t_fp_srcB_v = opcd[2];
			 t_dst = opcd[2] ? w_ra : w_frd;
			 t_dst_v = opcd[2] & opcd[0];
			 t_fp_dst_v = !opcd[2];
			 t_imm32 = w_simm;
			 t_ea_upd = opcd[2] & opcd[0];
			 t_int = opcd[2] & opcd[0];
			 if(opcd[0] & !opcd[2])
			   begin
			      t_crack = 1'b1;
			      t_b_op = S_ADD;
			      t_b_srcA = w_ra;
			      t_b_imm32 = w_simm;
			      t_b_dst = w_ra;
			   end
		      end
		 end
	       6'd59, 6'd63:
		 begin
		    /* t_imm32 stays below 64K: jmp_imm 0, so exec.sv's SPARC part
		     * selects take the whole register */
		    t_imm32 = 32'd0;
		    t_ppc[`PPC_RC] = rc;
		    /* opcode 59: rounded to single */
		    t_ppc[`PPC_FSGL] = (opcd == 6'd59);
		    /* the A-forms first (interpret.cc exec_fp); each op's operands as
		     * fp_ppc.vh's NaN rule wants them: fmul's frC is srcB, and a unary
		     * op's frB srcA */
		    case(xo5)
		      5'd18, 5'd20, 5'd21, 5'd25: /* fdiv fsub fadd fmul */
			begin
			   t_op = (xo5 == 5'd18) ? PF_DIV : (xo5 == 5'd20) ? PF_SUB :
				  (xo5 == 5'd21) ? PF_ADD : PF_MUL;
			   t_fp = 1'b1;
			   t_srcA = w_fra;
			   t_fp_srcA_v = 1'b1;
			   t_srcB = (xo5 == 5'd25) ? w_frc : w_frb;
			   t_fp_srcB_v = 1'b1;
			   t_dst = w_frd;
			   t_fp_dst_v = 1'b1;
			end
		      5'd28, 5'd29, 5'd30, 5'd31: /* fmsub fmadd fnmsub fnmadd */
			begin
			   t_op = (xo5 == 5'd28) ? PF_MSUB : (xo5 == 5'd29) ? PF_MADD :
				  (xo5 == 5'd30) ? PF_NMSUB : PF_NMADD;
			   t_fp = 1'b1;
			   t_srcA = w_fra;
			   t_fp_srcA_v = 1'b1;
			   t_srcB = w_frc;
			   t_fp_srcB_v = 1'b1;
			   t_srcC = w_frb;
			   t_fp_srcC_v = 1'b1;
			   t_dst = w_frd;
			   t_fp_dst_v = 1'b1;
			end
		      5'd22, 5'd24: /* fsqrt, fres (opcode 59 only) */
			begin
			   if((xo5 == 5'd22) || (opcd == 6'd59))
			     begin
				t_op = (xo5 == 5'd22) ? PF_SQRT : PF_RES;
				t_fp = 1'b1;
				t_srcA = w_frb;
				t_fp_srcA_v = 1'b1;
				t_dst = w_frd;
				t_fp_dst_v = 1'b1;
			     end
			end
		      5'd26: /* frsqrte (opcode 63 only) */
			begin
			   if(opcd == 6'd63)
			     begin
				t_op = PF_RSQE;
				t_fp = 1'b1;
				t_srcA = w_frb;
				t_fp_srcA_v = 1'b1;
				t_dst = w_frd;
				t_fp_dst_v = 1'b1;
			     end
			end
		      5'd23: /* fsel (opcode 63 only): no FPSCR change */
			begin
			   if(opcd == 6'd63)
			     begin
				t_op = PF_FSEL;
				t_fp = 1'b1;
				t_srcA = w_fra;
				t_fp_srcA_v = 1'b1;
				t_srcB = w_frb;
				t_fp_srcB_v = 1'b1;
				t_srcC = w_frc;
				t_fp_srcC_v = 1'b1;
				t_dst = w_frd;
				t_fp_dst_v = 1'b1;
			     end
			end
		      default:
			begin
			   /* the X-forms: opcode 63 only */
			   if(opcd == 6'd63)
			     begin
				case(xo)
				  10'd72, 10'd40, 10'd264, 10'd136: /* fmr fneg fabs fnabs */
				    begin
				       t_op = (xo == 10'd72) ? DP_MOV : (xo == 10'd40) ? DP_NEG :
					      (xo == 10'd264) ? DP_ABS : PF_NABS;
				       t_fp = 1'b1;
				       t_srcA = w_frb;
				       t_fp_srcA_v = 1'b1;
				       t_dst = w_frd;
				       t_fp_dst_v = 1'b1;
				    end
				  10'd0, 10'd32: /* fcmpu fcmpo (no Rc): a renamed CR field, no dst */
				    begin
				       t_op = PF_FCMP;
				       t_fp = 1'b1;
				       t_ppc[`PPC_RC] = 1'b0;
				       t_fdst_v = 1'b1;
				       t_fdst = {1'b0, crfd};
				       t_srcA = w_fra;
				       t_fp_srcA_v = 1'b1;
				       t_srcB = w_frb;
				       t_fp_srcB_v = 1'b1;
				       t_imm32 = {31'd0, xo[5]};
				    end
				  10'd12: /* frsp */
				    begin
				       t_op = PF_FRSP;
				       t_fp = 1'b1;
				       t_ppc[`PPC_FSGL] = 1'b1;
				       t_srcA = w_frb;
				       t_fp_srcA_v = 1'b1;
				       t_dst = w_frd;
				       t_fp_dst_v = 1'b1;
				    end
				  10'd14, 10'd15: /* fctiw fctiwz */
				    begin
				       t_op = PF_FCTIW;
				       t_fp = 1'b1;
				       t_imm32 = {31'd0, xo[0]};
				       t_srcA = w_frb;
				       t_fp_srcA_v = 1'b1;
				       t_dst = w_frd;
				       t_fp_dst_v = 1'b1;
				    end
				  10'd583: /* mffs */
				    begin
				       t_op = PF_MFFS;
				       t_fp = 1'b1;
				       t_ser = 1'b1;
				       t_dst = w_frd;
				       t_fp_dst_v = 1'b1;
				    end
				  10'd711: /* mtfsf */
				    begin
				       t_op = PF_MTFSF;
				       t_fp = 1'b1;
				       t_ser = 1'b1;
				       t_srcA = w_frb;
				       t_fp_srcA_v = 1'b1;
				       t_imm32 = {24'd0, insn[24:17]};
				    end
				  10'd134: /* mtfsfi */
				    begin
				       t_op = PF_MTFSFI;
				       t_fp = 1'b1;
				       t_ser = 1'b1;
				       t_imm32 = {25'd0, crfd, insn[15:12]};
				    end
				  10'd38, 10'd70: /* mtfsb1 mtfsb0 */
				    begin
				       t_op = PF_MTFSB;
				       t_fp = 1'b1;
				       t_ser = 1'b1;
				       t_imm32 = {26'd0, (xo == 10'd38), rd};
				    end
				  10'd64: /* mcrfs (no Rc) */
				    begin
				       t_op = PF_MCRFS;
				       t_fp = 1'b1;
				       t_ser = 1'b1;
				       t_ppc[`PPC_RC] = 1'b0;
				       t_imm32 = {26'd0, crfs, crfd};
				    end
				  default:
				    begin
				    end
				endcase // case (xo)
			     end
			end
		    endcase // case (xo5)
		    /* a record form: CR1 = FPSCR[0:3], in place, so it serializes */
		    if(t_ppc[`PPC_RC] && (t_op != II))
		      begin
			 t_ser = 1'b1;
		      end
		 end
	       6'd46, 6'd47: /* lmw (rA in rD..r31 -- rA = 0 too -- is invalid) stmw */
		 begin
		    if(opcd[0] || (ra < rd))
		      begin
			 t_op = opcd[0] ? SW : LW;
			 t_store = opcd[0];
			 t_mem = 1'b1;
			 t_srcA = w_ra0;
			 t_srcA_v = 1'b1;
			 t_srcB = w_rd;
			 t_srcB_v = opcd[0];
			 t_dst = w_rd;
			 t_dst_v = !opcd[0];
			 t_imm32 = w_simm;
			 t_multi = 1'b1;
		      end
		 end
	       default:
		 begin
		 end
	     endcase // case (opcd)
	  end
	/* sc, the OEA ops and FP unavailable, over whatever the case above made
	 * of them (II, or a NOP for dcbi/tlbie).  Each OEA op is serializing:
	 * alone in the machine, it sees the committed state (core.sv) */
	if(!irq && !xflush && !iacc_exc && !iacc_err)
	  begin
	     if((opcd == 6'd17) && insn[1])
	       begin
		  t_op = II;
		  t_imm32 = {24'd0, `EXC_SC};
	       end
	     else if(oea && w_fp_insn && !msr_fp)
	       begin
		  /* FP unavailable (an FP op the case above did not decode is
		   * illegal: t_imm32's default) */
		  t_op = II;
		  t_imm32 = {24'd0, `EXC_FPU};
	       end
	     else if(oea && (opcd == 6'd31) && ((xo == 10'd339) || (xo == 10'd467)) &&
		     (w_spr != 10'd1) && (w_spr != 10'd8) && (w_spr != 10'd9))
	       begin
		  /* mfspr/mtspr of an OEA SPR */
		  t_op = II;
		  t_imm32 = {24'd0, `EXC_ILLEGAL};
		  if(w_spr[4] && msr_pr)
		    begin
		       t_imm32 = {24'd0, `EXC_PRIV};
		    end
		  else if((xo == 10'd339) ? w_spr_mf_ok : w_spr_mt_ok)
		    begin
		       t_op = (xo == 10'd339) ? P_MFOEA : P_MTOEA;
		       t_int = 1'b1;
		       t_ser = 1'b1;
		       t_imm32 = {22'd0, w_spr};
		       t_srcA = w_rd;
		       t_srcA_v = (xo == 10'd467);
		       t_dst = w_rd;
		       t_dst_v = (xo == 10'd339);
		    end
	       end
	     else if(oea && (opcd == 6'd31) && (xo == 10'd371))
	       begin
		  /* mftb: TBL/TBU, user too */
		  t_op = II;
		  t_imm32 = {24'd0, `EXC_ILLEGAL};
		  if((w_spr == 10'd268) || (w_spr == 10'd269))
		    begin
		       t_op = P_MFOEA;
		       t_int = 1'b1;
		       t_ser = 1'b1;
		       t_imm32 = {22'd0, w_spr};
		       t_dst = w_rd;
		       t_dst_v = 1'b1;
		    end
	       end
	     else if(oea && (((opcd == 6'd31) && ((xo == 10'd83) || (xo == 10'd146) || (xo == 10'd210) ||
						  (xo == 10'd242) || (xo == 10'd595) || (xo == 10'd659) ||
						  (xo == 10'd306) || (xo == 10'd566) || (xo == 10'd470))) ||
			     ((opcd == 6'd19) && (xo == 10'd50))))
	       begin
		  /* the supervisor-only ops */
		  t_op = II;
		  t_imm32 = {24'd0, `EXC_PRIV};
		  if(!msr_pr)
		    begin
		       t_int = 1'b1;
		       t_ser = 1'b1;
		       t_srcA = w_rd;
		       t_srcB = w_rb;
		       t_dst = w_rd;
		       if(opcd == 6'd19)
			 begin
			    t_op = P_RFI;   /* rfi */
			 end
		       else
			 begin
			    case(xo)
			      10'd83: /* mfmsr */
				begin
				   t_op = P_MFOEA;
				   t_imm32 = {20'd0, `OEA_ID_MSR};
				   t_dst_v = 1'b1;
				end
			      10'd146: /* mtmsr */
				begin
				   t_op = P_MTOEA;
				   t_imm32 = {20'd0, `OEA_ID_MSR};
				   t_srcA_v = 1'b1;
				end
			      10'd210: /* mtsr */
				begin
				   t_op = P_MTOEA;
				   t_imm32 = {20'd0, `OEA_ID_SR | {8'd0, insn[19:16]}};
				   t_srcA_v = 1'b1;
				end
			      10'd242: /* mtsrin */
				begin
				   t_op = P_MTOEA;
				   t_imm32 = {20'd0, `OEA_ID_SRIN};
				   t_srcA_v = 1'b1;
				   t_srcB_v = 1'b1;
				end
			      10'd595: /* mfsr */
				begin
				   t_op = P_MFOEA;
				   t_imm32 = {20'd0, `OEA_ID_SR | {8'd0, insn[19:16]}};
				   t_dst_v = 1'b1;
				end
			      10'd659: /* mfsrin */
				begin
				   t_op = P_MFOEA;
				   t_imm32 = {20'd0, `OEA_ID_SRIN};
				   t_srcB_v = 1'b1;
				   t_dst_v = 1'b1;
				end
			      10'd306: /* tlbie: flushes every TLB entry (a superset of
					* the 604's congruence class) */
				begin
				   t_op = P_MTOEA;
				   t_imm32 = {20'd0, `OEA_ID_TLBIE};
				end
			      default: /* tlbsync; dcbi (no DSI: TODO, it translates as
					* a store in interpret.cc) */
				begin
				   t_op = NOP;
				end
			    endcase
			 end
		    end
	       end
	  end
	/* a record form that writes a flag already, or runs on the multiplier or
	 * divider, cracks its CR0 off into P_REC of its result */
	if(t_rec && (t_fdst_v || is_mult(t_op) || is_div(t_op)) && (t_op != II))
	  begin
	     t_rec = 1'b0;
	     t_crack = 1'b1;
	     t_b_op = P_REC;
	     t_b_srcA = t_dst;
	     t_b_rec = 1'b1;
	  end
	/* an II carries nothing but its trap type */
	if(t_op == II)
	  begin
	     t_srcA_v = 1'b0;
	     t_srcB_v = 1'b0;
	     t_srcC_v = 1'b0;
	     t_dst_v = 1'b0;
	     t_fsrc_v = 1'b0;
	     t_fdst_v = 1'b0;
	     t_xsrc_v = 2'd0;
	     t_xdst_v = 2'd0;
	     t_rec = 1'b0;
	     t_int = 1'b0;
	     t_mem = 1'b0;
	     t_store = 1'b0;
	     t_br = 1'b0;
	     t_call = 1'b0;
	     t_ret = 1'b0;
	     t_crack = 1'b0;
	     t_multi = 1'b0;
	     t_str = 1'b0;
	     t_dlk = 1'b0;
	     t_fp_srcA_v = 1'b0;
	     t_fp_srcB_v = 1'b0;
	     t_fp_srcC_v = 1'b0;
	     t_fp_dst_v = 1'b0;
	     t_fp = 1'b0;
	  end
     end // always_comb

   /* ---- string ops: a step program for core.sv's lmw/stmw sequencer ----
    * n bytes (lswi/stswi: NB, 0 = 32; lswx/stswx: XER's byte count), nw = n / 4
    * whole words, rem = n % 4 tail bytes.  Step seq_k:
    *   0         T1 = (rA|0) [+ rB]: the base, so an rA inside the target range
    *             (an invalid form) still matches the ISS, which reads it once
    *   1 .. nw   lwz / stw r(rD + k - 1) at 4(k - 1)(T1), register numbers wrap
    *   then the tail register rX = r(rD + nw), through scratch T0 / T2:
    *     load  rem 1: lbz T0;  rlwinm rX = T0 << 24
    *           rem 2: lhz T0;  rlwinm rX = T0 << 16
    *           rem 3: lhz T0;  lbz T2 (+2);  rlwinm rX = T0 << 16;  rlwimi rX |= T2 << 8
    *     store rem 1: rlwinm T0 = rX >> 24;  stb T0
    *           rem 2: rlwinm T0 = rX >> 16;  sth T0
    *           rem 3: rlwinm T0 = rX >> 16;  sth T0;  rlwinm T2 = rX >> 8;  stb T2 (+2)
    * T0..T2 are arch 45..47, which nothing else names (top.cc skips them in the
    * architectural compare).  Each access is an ordinary (possibly misaligned)
    * load or store, so a fault restarts the instruction like lmw: the words before
    * it are already written, as in the ISS. */
   wire [7:0]			w_str_n = t_str_x ? {1'b0, xer_bc} : ((rb == 5'd0) ? 8'd32 : {3'd0, rb});
   wire [5:0]			w_str_nw = w_str_n[7:2];
   wire [1:0]			w_str_rem = w_str_n[1:0];
   wire [2:0]			w_str_tlen = (w_str_rem == 2'd0) ? 3'd0 : (w_str_rem == 2'd3) ? 3'd4 : 3'd2;
   wire [5:0]			w_str_wk = seq_k - 6'd1;           /* the word step's index */
   wire [5:0]			w_str_tk = seq_k - w_str_nw - 6'd1;   /* the tail step's index */
   wire [4:0]			w_str_wr = rd + w_str_wk[4:0];
   wire [4:0]			w_str_xr = rd + w_str_nw[4:0];
   wire [LGP-1:0]		w_str_wreg = {{(LGP-5){1'b0}}, w_str_wr} + 'd1;
   wire [LGP-1:0]		w_str_xreg = {{(LGP-5){1'b0}}, w_str_xr} + 'd1;
   wire [15:0]			w_str_toff = {8'd0, w_str_nw, 2'b00};

   opcode_t			s_op;
   logic [LGP-1:0]		s_srcA, s_srcB, s_dst;
   logic			s_srcB_v, s_dst_v, s_int, s_mem, s_store;
   logic [15:0]			s_imm;

   always_comb
     begin
	/* step 0: the base */
	s_op = S_ADD;
	s_srcA = w_ra0;
	s_srcB = w_rb;
	s_srcB_v = t_str_x;
	s_dst = AR_T1;
	s_dst_v = 1'b1;
	s_int = 1'b1;
	s_mem = 1'b0;
	s_store = 1'b0;
	s_imm = 16'd0;
	if((seq_k != 6'd0) && (seq_k <= w_str_nw))
	  begin
	     /* a whole word */
	     s_op = t_str_st ? SW : LW;
	     s_srcA = AR_T1;
	     s_srcB = w_str_wreg;
	     s_srcB_v = t_str_st;
	     s_dst = w_str_wreg;
	     s_dst_v = !t_str_st;
	     s_int = 1'b0;
	     s_mem = 1'b1;
	     s_store = t_str_st;
	     s_imm = {8'd0, w_str_wk, 2'b00};
	  end
	else if((seq_k != 6'd0) && !t_str_st)
	  begin
	     /* the load tail */
	     if(w_str_tk == 6'd0)
	       begin
		  s_op = (w_str_rem == 2'd1) ? LBU : LHU;
		  s_srcA = AR_T1;
		  s_srcB_v = 1'b0;
		  s_dst = AR_T0;
		  s_int = 1'b0;
		  s_mem = 1'b1;
		  s_imm = w_str_toff;
	       end
	     else if((w_str_rem == 2'd3) && (w_str_tk == 6'd1))
	       begin
		  s_op = LBU;
		  s_srcA = AR_T1;
		  s_srcB_v = 1'b0;
		  s_dst = AR_T2;
		  s_int = 1'b0;
		  s_mem = 1'b1;
		  s_imm = w_str_toff + 16'd2;
	       end
	     else if((w_str_rem == 2'd3) && (w_str_tk == 6'd3))
	       begin
		  /* rlwimi rX, T2, 8, 16, 23 */
		  s_op = P_RLWIMI;
		  s_srcA = AR_T2;
		  s_srcB = w_str_xreg;
		  s_srcB_v = 1'b1;
		  s_dst = w_str_xreg;
		  s_imm = {1'b0, 5'd8, 5'd16, 5'd23};
	       end
	     else
	       begin
		  /* rlwinm rX, T0, 24, 0, 7 (rem 1) or 16, 0, 15 */
		  s_op = P_RLWINM;
		  s_srcA = AR_T0;
		  s_srcB_v = 1'b0;
		  s_dst = w_str_xreg;
		  s_imm = (w_str_rem == 2'd1) ? {1'b0, 5'd24, 5'd0, 5'd7} : {1'b0, 5'd16, 5'd0, 5'd15};
	       end
	  end
	else if(seq_k != 6'd0)
	  begin
	     /* the store tail */
	     if(w_str_tk == 6'd0)
	       begin
		  /* rlwinm T0, rX, 8, 24, 31 (rem 1) or 16, 16, 31 */
		  s_op = P_RLWINM;
		  s_srcA = w_str_xreg;
		  s_srcB_v = 1'b0;
		  s_dst = AR_T0;
		  s_imm = (w_str_rem == 2'd1) ? {1'b0, 5'd8, 5'd24, 5'd31} : {1'b0, 5'd16, 5'd16, 5'd31};
	       end
	     else if(w_str_tk == 6'd1)
	       begin
		  s_op = (w_str_rem == 2'd1) ? SB : SH;
		  s_srcA = AR_T1;
		  s_srcB = AR_T0;
		  s_srcB_v = 1'b1;
		  s_dst_v = 1'b0;
		  s_int = 1'b0;
		  s_mem = 1'b1;
		  s_store = 1'b1;
		  s_imm = w_str_toff;
	       end
	     else if(w_str_tk == 6'd2)
	       begin
		  /* rlwinm T2, rX, 24, 24, 31 */
		  s_op = P_RLWINM;
		  s_srcA = w_str_xreg;
		  s_srcB_v = 1'b0;
		  s_dst = AR_T2;
		  s_imm = {1'b0, 5'd24, 5'd24, 5'd31};
	       end
	     else
	       begin
		  s_op = SB;
		  s_srcA = AR_T1;
		  s_srcB = AR_T2;
		  s_srcB_v = 1'b1;
		  s_dst_v = 1'b0;
		  s_int = 1'b0;
		  s_mem = 1'b1;
		  s_store = 1'b1;
		  s_imm = w_str_toff + 16'd2;
	       end
	  end
     end // always_comb

   /* {jmp_imm, imm} holds the 32-bit immediate sign-extended to M_WIDTH */
   wire [`M_WIDTH-17:0]		w_imm_hi, w_b_imm_hi;
   generate
      if(`M_WIDTH > 32)
	begin
	   assign w_imm_hi = {{(`M_WIDTH-32){t_imm32[31]}}, t_imm32[31:16]};
	   assign w_b_imm_hi = {{(`M_WIDTH-32){t_b_imm32[31]}}, t_b_imm32[31:16]};
	end
      else
	begin
	   assign w_imm_hi = t_imm32[31:16];
	   assign w_b_imm_hi = t_b_imm32[31:16];
	end
   endgenerate

   /* ---- assemble the uops ---- */
   always_comb
     begin
	uop = '0;
	uop.op = t_op;
`ifdef VERILATOR
	uop.raw_insn = insn;
`endif
`ifdef ENABLE_EXC_RING
	uop.insn = insn;
`endif
`ifdef ENABLE_CYCLE_ACCOUNTING
	uop.fetch_cycle = fetch_cycle;
`endif
	uop.srcA = t_srcA;
	uop.srcA_valid = t_srcA_v;
	uop.srcB = t_srcB;
	uop.srcB_valid = t_srcB_v;
	uop.srcC = t_srcC;
	uop.srcC_valid = t_srcC_v | t_fsrc_v;   /* a flag reader rides srcC (as icc) */
	uop.fp_srcA_valid = t_fp_srcA_v;
	uop.fp_srcB_valid = t_fp_srcB_v;
	uop.fp_srcC_valid = t_fp_srcC_v;
	uop.fp_dst_valid = t_fp_dst_v;
	uop.is_fp = t_fp;
	uop.dst = t_dst;
	/* an integer flag writer keeps a dst; fcmp (an FP op) renames only its CR field */
	uop.dst_valid = t_dst_v | (t_fdst_v & !t_fp) | t_rec | (|t_xdst_v);
	uop.flags_src_valid = t_fsrc_v;
	uop.fsrc = t_fsrc;
	/* a record form reads XSO for CR0's SO */
	uop.xsrc_valid = {t_xsrc_v[`XSO] | t_rec, t_xsrc_v[`XCA]};
	uop.xdst_valid = t_xdst_v;
	uop.flags_dst_valid = t_fdst_v | t_rec;
	uop.fdst = t_rec ? 4'd0 : t_fdst;
	uop.ppc = t_ppc;
	uop.ppc[`PPC_REC] = t_rec;
	uop.ppc[`PPC_LE] = oea & msr_le;
	uop.ppc[`PPC_LEX] = oea & msr_le & t_multi & !t_ppc[`PPC_DCBZ];
	uop.cond = t_cond;
	uop.imm = t_imm32[15:0];
	uop.jmp_imm = w_imm_hi;
	uop.pc = pc;
	uop.align_dsisr = w_align_dsisr;
	uop.pred_target = insn_pred_target;
	uop.bpu_idx = bpu_idx;
	/* what fetch did (l1i.sv t_insn.pred): a b it did not steer is then a
	 * mispredict in exec, not a retired fall-through */
	uop.br_pred = insn_pred;
	uop.is_br = t_br;
	uop.is_call = t_call;
	uop.is_ret = t_ret;
	/* b and bc with no link, no CTR decrement: no GPR source or destination.
	 * bc decrementing CTR without a link (bdnz ...): CTR in srcA and dst, read
	 * and written by the branch queue (its own PRF read port; the MEM bank's
	 * write port when no load answers), so it takes no ALU slot */
	uop.is_bru = t_br && ((!t_dst_v && !t_srcA_v) || t_bru_ctr);
	uop.is_int = t_int && !(t_br && ((!t_dst_v && !t_srcA_v) || t_bru_ctr));
	uop.is_mem = t_mem;
	uop.is_store = t_store;
	uop.ea_upd = t_ea_upd;
	uop.serializing_op = t_ser;
	uop.cache_act = CA_NONE;
	/* the access's privilege for the L1D's rights check (asi[0]: supervisor) */
	uop.asi = (oea && !msr_pr) ? 8'h0b : 8'h0a;
	uop.crack0 = t_crack;
	if(iacc_exc)
	  begin
	     uop.mmu = iacc_mmu;
	  end
	if(t_str)
	  begin
	     uop.op = s_op;
	     uop.srcA = s_srcA;
	     uop.srcA_valid = 1'b1;
	     uop.srcB = s_srcB;
	     uop.srcB_valid = s_srcB_v;
	     uop.srcC_valid = 1'b0;
	     uop.dst = s_dst;
	     uop.dst_valid = s_dst_v;
	     uop.flags_src_valid = 1'b0;
	     uop.flags_dst_valid = 1'b0;
	     uop.xsrc_valid = 2'd0;
	     uop.xdst_valid = 2'd0;
	     uop.ppc = 14'd0;
	     uop.ppc[`PPC_LE] = oea & msr_le;
	     uop.ppc[`PPC_LEX] = oea & msr_le;
	     uop.imm = s_imm;
	     uop.jmp_imm = 'd0;
	     uop.is_int = s_int;
	     uop.is_mem = s_mem;
	     uop.is_store = s_store;
	  end

	uop_b = '0;
	uop_b.op = t_b_op;
`ifdef VERILATOR
	uop_b.raw_insn = insn;
`endif
`ifdef ENABLE_EXC_RING
	uop_b.insn = insn;
`endif
`ifdef ENABLE_CYCLE_ACCOUNTING
	uop_b.fetch_cycle = fetch_cycle;
`endif
	uop_b.srcA = t_b_srcA;
	uop_b.srcA_valid = 1'b1;
	uop_b.srcB = t_b_srcB;
	uop_b.srcB_valid = t_b_srcB_v;
	uop_b.xsrc_valid = {t_b_rec, 1'b0};   /* P_REC: SO from XSO */
	uop_b.dst = t_b_dst;
	uop_b.dst_valid = 1'b1;
	uop_b.flags_dst_valid = t_b_rec;
	uop_b.fdst = 4'd0;
	uop_b.ppc[`PPC_REC] = t_b_rec;
	uop_b.ppc[`PPC_LE] = oea & msr_le;
	uop_b.imm = t_b_imm32[15:0];
	uop_b.jmp_imm = w_b_imm_hi;
	uop_b.pc = pc;
	uop_b.align_dsisr = w_align_dsisr;
	uop_b.pred_target = insn_pred_target;
	uop_b.bpu_idx = bpu_idx;
	uop_b.is_int = !t_b_mem;
	uop_b.is_mem = t_b_mem;
	uop_b.cache_act = CA_NONE;
	uop_b.asi = (oea && !msr_pr) ? 8'h0b : 8'h0a;

	crack = t_crack;
	multi = t_multi | t_dlk;
	str = t_str | t_dlk;
	str_last = t_dlk ? (seq_k == t_dlk_last) : (t_str && (seq_k == (w_str_nw + {3'd0, w_str_tlen})));
	str_drain = t_str && t_str_x;
     end // always_comb

endmodule // decode_ppc
