`ifndef __uop_hdr__
`define __uop_hdr__

`include "machine.vh"

typedef enum logic [8:0]
  {
   LW = 'd44,
   LB = 'd45,
   LBU = 'd46,
   LH = 'd47,
   LHU = 'd48,
   SB = 'd49,
   SH = 'd50,
   SW = 'd51,
   NOP = 'd75,
   II = 'd118,
   /* FP loads/stores */
   LWC1,
   SWC1,
   LDC1,
   SDC1,
   /* FP arithmetic (COP1) -- routed to the FP issue queue / fpu unit.
    * Names match mipscore's fpu.sv (which fpu.sv references). */
   SP_ADD,
   DP_ADD,
   SP_SUB,
   DP_SUB,
   SP_MUL,
   DP_MUL,
   /* FP divide / sqrt: NOT implemented in hardware -- the fpu just raises the
    * Unimplemented-Op (E) bit so they fault (FPE, ExcCode 15, FCSR.Cause.E) and
    * the OS soft-float emulator handles them. */
   SP_DIV,
   DP_DIV,
   SP_SQRT,
   DP_SQRT,
   /* FP compares: all 16 C.cond predicates, cond[3:0] carried in uop.imm[6:3]
    * (cc index in imm[2:0]); writes the FCR condition-code bit */
   SP_CMP,
   DP_CMP,
   /* FP sign ops (single-cycle, bit-twiddle): abs / neg / mov */
   SP_ABS,
   DP_ABS,
   SP_NEG,
   DP_NEG,
   SP_MOV,
   DP_MOV,
   /* FP converts -- single-cycle (fpu_f2i / fpu_i2f), share the FP writeback
    * port with the multi-cycle fpu via r_fp_wb_bitvec.  f2i = FP->int, i2f = int->FP. */
   TRUNC_W_S,  /* f2i, single src, W dst, RZ */
   TRUNC_W_D,  /* f2i, double src, W dst, RZ */
   CVT_S_W,    /* i2f, W src, single dst, FCSR.RM */
   CVT_D_W,    /* i2f, W src, double dst, FCSR.RM */
   CVT_S_D,    /* f2f, double src -> single dst (narrow, FCSR.RM, E-trap on underflow/denorm) */
   CVT_D_S,    /* f2f, single src -> double dst (widen, exact) */
   /* f2i->W with selectable rounding (ROUND/CEIL/FLOOR/CVT.W); rm carried in imm:
    * imm[2]=1 -> FCSR.RM (CVT.W); else imm[1:0] = fixed rm (RN/RP/RM). src fmt by op. */
   CVT_W_S,
   CVT_W_D,
   /* f2i->L (64-bit): ROUND/TRUNC/CEIL/FLOOR.L + CVT.L; same imm rm carrier
    * (imm[1:0]=RZ for TRUNC.L).  dst_long=1.  src fmt by op. */
   CVT_L_S,
   CVT_L_D,
   /* i2f from L (64-bit int -> float/double); src_long=1.  dst fmt by op. */
   CVT_S_L,
   CVT_D_L,
   /* catch-all: any COP1 op not implemented in HW -> raise Unimplemented (E) like
    * div/sqrt, so the OS soft-float emulator handles it instead of SIGILL. */
   FP_UNIMPL,
   /* Zero-compare branches decoded into their OWN uops so exec compares against a
    * literal 0 instead of reading $zero through the PRF/forwarding network.
    * `beqz rs' IS `beq rs,$zero' and `b lbl' IS `beq $0,$0', so today every one of
    * them reads physreg 0 (measured: 10240 physreg-0 port-B reads in one ds hammer
    * run).  These carry NO srcB, which removes that read, drops a source from the
    * ALU scheduler's O(N^2) wakeup, and makes the branch immune to $zero
    * corruption on the bypass.  BRA is `beq $0,$0' -- taken, no sources at all.
    * APPENDED AT THE END ON PURPOSE: this enum mixes explicit 'dN entries with
    * IMPLICIT ones, so inserting in the middle silently renumbers everything
    * downstream (it collided with BLTZAL/BLTZALL/TGE when tried). */
   /* Same treatment for the register-form traps.  GCC's divide-by-zero guard is
    * exactly `teq'/`tne' against $zero (and the `break 0x7' that the SIGFPE
    * signature fires), so these were reading physreg 0 on the operand that decides
    * whether the trap fires.  TEQZ/TNEZ carry only the non-zero operand.
    * teq $0,$0 / tne $0,$0 are degenerate and stay plain TEQ/TNE. */
   /* Single-source bitwise complement.  `nor rd,rs,$0' is the canonical MIPS
    * `not rd,rs'.  NOR(x,x) yields the same value without reading physreg 0,
    * but still occupies TWO register read ports -- which defeats the point if
    * we ever want to exploit single-reader uops to shrink the RF port count.
    * NOT reads exactly one source. */
   /* Overflow-CHECK forms of the trapping arithmetic: `add $0,rs,rt' and friends.
    * These are documented MIPS idioms -- the result is discarded but Integer
    * Overflow is STILL raised (the exception is independent of rd/rt; interpret.cc
    * raises it before the gpr[] write), so they cannot be folded to NOP the way
    * `addu $0,..' can -- that silently disarms the check.  Nor can they keep the
    * trapping opcode: ADD & co. assert t_wr_int_prf, and with dst_valid=0 the dst
    * field keeps its default of 0, which the (unguarded) bypass compares would then
    * match against every concurrent $zero read.  The CHK forms keep the trap and
    * have NO destination, so they are not int-PRF writers and can never present
    * dst==0 to the bypass.  One per {overflow signal, operand-mux group}: the csa
    * operand selects in exec.sv key off the opcode and MUST list these. */
   /* Branch-LIKELY zero compares.  `beqzl rs' IS `beql rs,$0' and `bnezl rs' IS
    * `bnel rs,$0', so they read physreg 0 exactly like the non-likely forms that
    * BEQZ/BNEZ already fixed -- these were simply missed.  They matter in a
    * workload the earlier measurements could not see: modern gcc emits NO
    * branch-likely (0 in wc/dhrystone/hello), but big-csmith has 7942 of them,
    * 514 with a $0 operand, and MIPSpro-built IRIX code uses them idiomatically
    * -- IRIX being where this bug was first observed.
    * Identical to BEQZ/BNEZ except t_mispred_br also asserts when NOT taken,
    * which is how the likely form nullifies its delay slot. */
   /* Zero-extended immediate load.  `ori rt,$0,imm' is how gas builds any constant
    * that does not fit a signed 16-bit `li' -- measured 1935 static occurrences
    * across wc+dhrystone+big-csmith+hello, the largest remaining physreg-0 reader
    * after `move' was fixed.  MOVI cannot be reused: it SIGN-extends, so it is
    * wrong whenever imm[15] is set.  Same uop serves `xori rt,$0,imm'. */
   /* Single-source compare-against-zero forms of slt/sltu.
    *   sltu rd,$0,rt  ==  (rt != 0)   -> SNEZ   (461 occurrences)
    *   slt  rd,$0,rt  ==  (rt >  0)   -> SGTZ   (16)
    *   slt  rd,rs,$0  ==  (rs <  0)   -> SLTZ   (0 measured; same arm, free)
    * (sltu rd,rs,$0 is unsigned `< 0' -- statically 0 -> MOVI, no uop needed.) */
   /* 32-bit negate, single source.  `subu rd,$0,rt' is `negu rd,rt' -- 6039 static
    * occurrences across wc+dhrystone+big-csmith+hello, the last large physreg-0
    * reader.  Result is sign-extended like SUBU. */
   /* TRAPPING negate: `sub rd,$0,rt' (gas/objdump spell it `neg rd,rt').  Unlike
    * NEG it can raise Integer Overflow -- but for exactly ONE input, rt ==
    * INT_MIN, because -INT_MIN is not representable in 32 bits.  It is NOT
    * "trap if negative": the overflow rule needs the result sign to differ from
    * the minuend's, and with a $0 minuend only 0x80000000 does that.  So the
    * whole overflow condition collapses to a single equality. */
   /* ARM-requested cache maintenance, injected by decode like an IRQ (see
    * core.sv ext_flush_req); the page's physical address rides in {jmp_imm, imm}.
    * Not architectural instructions: they never count as retired. */
   XFLUSH,       /* whole L1D then L2: write back + invalidate */
   XPG_WBINV,    /* one page, before a transfer: write back + invalidate (L1D, then L2) */
   XPG_INV,      /* one page, after a deposit: drop, no write back (L2, then L1D) */
   /* ENABLE_MIPS4 (MIPS IV COP1X): fd = fs*ft + fr / fs*ft - fr / -(fs*ft + fr) /
    * -(fs*ft - fr).  NOT fused (R5000/R10000, IV ISA): the product is rounded first.
    * srcA = fs, srcB = ft, srcC = fr (FP).  fpu.sv: a mul pass, then the rounded
    * product goes round again through the adder FPU_LAT later. */
   SP_MADD,
   DP_MADD,
   SP_MSUB,
   DP_MSUB,
   SP_NMADD,
   DP_NMADD,
   SP_NMSUB,
   DP_NMSUB,
   /* ENABLE_MIPS4 (MIPS IV): fd = 1/fs and 1/sqrt(fs) on the divider (uni_divider):
    * recip is a divide of 1.0; rsqrt a square root, then 1.0 / the rounded root */
   SP_RECIP,
   DP_RECIP,
   SP_RSQRT,
   DP_RSQRT,
   /* ---- SPARC V8 (decode_sparc.sv).  Conventions shared by every S_* op:
    *   operand 2 = srcB_valid ? R[srcB] : the sign-extended 32-bit immediate in
    *   {jmp_imm[15:0], imm} (simm13 / sethi imm22<<10 / a branch or call byte
    *   displacement);
    *   icc lives in the integer PRF beside the value (as r_prf_zero does): an
    *   icc writer sets flags_dst_valid and writes NZVC into its own dst physical
    *   register, and always has dst_valid (rd = %g0, e.g. cmp, still allocates a
    *   register; rename just leaves %g0 unmapped).  A flags RAT names the youngest
    *   icc writer.  Every icc writer writes all of NZVC, so no writer reads the
    *   old icc to merge.  An icc reader sets flags_src_valid and srcC_valid: rename
    *   fills srcC from the flags RAT, not the GPR RAT, and exec reads its icc;
    *   memory ops use the LSU's layout: address = srcA + (srcC_valid ? R[srcC] :
    *   sext(imm)), and store (or swap) data in srcB (fp_srcB_valid for stf/stdf);
    *   every memory op carries its ASI in uop.asi;
    *   the plain integer loads and stores are the LSU's own ops (ld LW, ldub LBU,
    *   ldsb LB, lduh LHU, ldsh LH, st SW, stb SB, sth SH): exec.sv's mem pipe and
    *   the LSU classify by op, and these behave exactly as those (big-endian);
    * Register specifiers are flat arch indices (machine.vh N_INT_ARCH_REGS). */
   S_ADD,
   S_AND,
   S_ANDN,
   S_OR,
   S_ORN,
   S_XOR,
   S_XNOR,
   S_FLUSH,      /* serializing: I-cache coherence at rs1 + op2 */
   /* FP ops without a MIPS twin (the rest reuse SP_ADD, CVT_S_W, ...); fpu.sv
    * still decodes these three */
   S_FSMULD,
   S_FCMPS,      /* imm[6] = fcmpe (signal on unordered) */
   S_FCMPD,
   /* ---- somerset: 32-bit PowerPC (decode_ppc.sv).  Conventions:
    *   operand 2 = srcB_valid ? R[srcB] : the 32-bit immediate in {jmp_imm, imm};
    *   the plain loads/stores and S_ADD/S_AND/S_OR/S_XOR/S_ANDN/S_ORN/S_XNOR are
    *   shared with SPARC;
    *   flag registers (the icc machinery, one source and one destination per
    *   uop): fsrc/fdst name the field, 0..7 = CR0..CR7.  XER's CA and {SO, OV}
    *   are two more renamed files (xsrc/xdst, XCA/XSO), read and written beside
    *   the CR field.  A flag or XER writer always has dst_valid (a dummy arch-0
    *   dst when it writes no GPR); ppc[PPC_REC]: the flag result is CR0 from the
    *   int result (LT/GT/EQ, and SO: the op's new SO, else the XSO source)
    *   instead of the op's own flag output. */
   P_SUBF,      /* ~srcA + op2 + 1 (subf, neg) */
   P_ADDC,      /* srcA + op2, CA out (addc, addic) */
   P_ADDE,      /* srcA + op2 + CA, CA out (adde, addze op2 0, addme op2 -1) */
   P_SUBFC,     /* ~srcA + op2 + 1, CA out (subfc, subfic) */
   P_SUBFE,     /* ~srcA + op2 + CA, CA out (subfe, subfze 0, subfme -1) */
   P_NAND,
   P_NOR,
   P_SLW,       /* shift amount op2[5:0]: >= 32 gives 0 */
   P_SRW,
   P_SRAW,      /* CA out (srawi: op2 = the immediate) */
   P_CNTLZW,
   P_EXTSB,
   P_EXTSH,
   P_RLWINM,    /* rotl(srcA, sh) & MASK(mb, me): imm[14:10] sh, [9:5] mb, [4:0] me;
		 * rlwnm: srcB_valid, sh = R[srcB][4:0] */
   P_RLWIMI,    /* (rotl(srcA, sh) & m) | (op2 = old rA & ~m) */
   P_CMP,       /* signed srcA vs op2 -> the CR field {LT, GT, EQ, SO} */
   P_CMPL,      /* unsigned */
   P_REC,       /* CR0 of R[srcA] (uop1 of a cracked record form) */
   P_MULLW,
   P_MULHW,
   P_MULHWU,
   P_DIVW,      /* x/0 and INT_MIN/-1 give 0 (interpret.cc) */
   P_DIVWU,
   P_CRLOG,     /* one field: fsrc = fdst; imm[8:6] op, [5:4] ba, [3:2] bb, [1:0] bt bit
		 * (bit 0 = the field's MSB, LT) */
   P_MTCRF1,    /* one field from R[srcA]: imm[2:0] = the field; imm[15] (mcrf): the
		 * flag source's value instead */
   P_MFXER,     /* rd = {SO, OV, CA} << 29 | R[srcA = XER byte count] */
   P_MTXER,     /* rd (XER byte count) = R[srcA] & 0x7f; SO, OV, CA = R[srcA][31:29] */
   P_MCRXR,     /* CR field fdst = {SO, OV, CA, 0}; SO, OV, CA = 0 */
   P_B,         /* target = (ppc[PPC_AA] ? 0 : pc) + {jmp_imm, imm}; LK: rd = pc + 4 */
   P_BC,        /* BO[4:1] in cond, BI bit in ppc[PPC_BI]; decrement: srcA = CTR, rd = CTR - 1 */
   P_BCLR,      /* target R[srcA] = LR & ~3 */
   P_BCCTR,     /* target R[srcA] = CTR & ~3 */
   /* serializing: alone in the machine, so they read and write the COMMITTED
    * flag registers in place (through the flag retire RAT) */
   P_MFCR,      /* rd = the 32-bit CR */
   P_MTCRF,     /* the fields in imm[7:0] (FXM) from R[srcA] */
   P_CRLOG_SER, /* a CR logical op over several fields: {jmp_imm, imm} =
		 * {op[17:15], ba[14:10], bb[9:5], bt[4:0]} */
   P_STWCX,     /* stwcx.'s int half: CR0 = {0, 0, ea_upd (the store half
		 * exists: the reservation was held), SO} */
   P_TW,        /* tw/twi: trap (an arch fault: error mode) if the TO conditions
		 * in cond hold for R[srcA] vs operand 2 */
   /* the OEA (core.sv, --system): serializing, so they read and write the
    * committed supervisor state.  imm[11:0] names the register (OEA_ID_*):
    * an SPR number, the MSR, or a segment register */
   P_MFOEA,     /* rd = the register (core.sv oea_rdata; mfsrin: exec.sv picks
		 * the SR by R[srcB][31:28]) */
   P_MTOEA,     /* the register = R[srcA] (the ROB data), written by core.sv when
		 * the op completes; mtsrin: the SR by R[srcB][31:28] (srcB_val) */
   P_RFI,       /* MSR from SRR1, then on at SRR0 (core.sv) */
   /* ---- somerset PowerPC FP (decode_ppc.sv).  FPR n is arch index n of the FP
    * RAT; an FPR holds a double.  fmr / fneg / fabs are DP_MOV / DP_NEG / DP_ABS */
   PF_NABS,     /* fnabs: the sign set */
   /* the FPSCR ops: serializing, so alone in the machine they read and write
    * exec.sv's committed FPSCR (and, mcrfs / Rc = 1, a CR field) in place on
    * the FP queue's single-cycle path.  Any FP op with Rc = 1 serializes too
    * (CR1 = the new FPSCR[0:3]) */
   PF_MFFS,     /* frD = {0xfff80000, FPSCR} */
   PF_MTFSF,    /* imm[7:0] FM: those fields from R[srcA]'s low word */
   PF_MTFSFI,   /* imm[6:4] the field, imm[3:0] the value */
   PF_MTFSB,    /* imm[5] set (mtfsb1), imm[4:0] the bit */
   PF_MCRFS,    /* CR field imm[2:0] = FPSCR field imm[5:3]; its exception bits clear */
   /* arithmetic: ppc[PPC_FSGL] rounds to single; the operands as fp_ppc.vh's
    * NaN rule wants them: srcA = frA, srcB = frB (fmul: frC); a unary op's frB
    * is srcA.  Each leaves its FPSCR effect in the side table (rob.vh FPF_*) */
   PF_ADD,
   PF_SUB,
   PF_MUL,
   PF_DIV,      /* uni_divider */
   PF_SQRT,     /* uni_divider */
   PF_RES,      /* fres: 1.0 / srcA rounded to single (uni_divider) */
   PF_RSQE,     /* frsqrte: the estimate of 1 / sqrt(srcA) (fp_ppc.vh ppc_rsqrte),
		 * single-cycle */
   PF_FRSP,     /* round srcA to single (fpu_f2f) */
   PF_FCTIW,    /* imm[0]: toward zero (fctiwz); frD = {0xfff80000, the word} */
   PF_FSEL,     /* srcA >= 0 (not a NaN) ? srcC : srcB */
   PF_FCMP,     /* the CR field fdst (renamed, flags_dst_valid without dst_valid) =
		 * {LT, GT, EQ, UN}; FPSCR[FPCC] by the side table; imm[0] fcmpo */
   /* fmadd, fmsub, fnmadd, fnmsub: srcA * srcB +- srcC, one rounding (fpu_fma);
    * srcA = frA, srcB = frC, srcC = frB.  fnm* negate the rounded result */
   PF_MADD,
   PF_MSUB,
   PF_NMADD,
   PF_NMSUB
   } opcode_t;

/* P_MFOEA/P_MTOEA register ids (uop.imm[11:0]) */
`define OEA_ID_MSR   12'h400
`define OEA_ID_SR    12'h800   /* | n: SR n */
`define OEA_ID_SRIN  12'h810   /* the SR named by R[srcB][31:28] */
`define OEA_ID_TLBIE 12'hc00   /* P_MTOEA tlbie: no register, the TLB flush */

/* the exception an II carries (decode_ppc.sv, the ROB data[7:0]) */
`define EXC_ISI      8'h01   /* instruction fetch fault (iacc_exc) */
`define EXC_ILLEGAL  8'h02   /* 0x700, SRR1[12] */
`define EXC_PRIV     8'h03   /* 0x700, SRR1[13] */
`define EXC_FPU      8'h08   /* 0x800 */
`define EXC_SC       8'h0c   /* 0xc00, SRR0 = pc + 4 */
`define EXC_DEC      8'h11   /* 0x900: the interrupt replaces the instruction */
`define EXC_EXT      8'h12   /* 0x500: likewise */

/* uop.ppc bits */
/* lwarx / stwcx. (stwcx. is the serializing one): core.sv r_resv */
`define PPC_RESV 0
`define PPC_BI 2:1
`define PPC_AA 3
`define PPC_LK 4
/* the OE=1 forms: OV/SO to XSO (mullwo/divwo/divwuo serialize: OV/SO and
 * (PPC_RC) CR0 in place at the unit's completion) */
`define PPC_OE 5
`define PPC_RC 6
`define PPC_REC 7
/* dcbz: one of core.sv's eight sequenced word stores of zero; the AGU puts
 * the word imm[4:2] at the 32-byte block of (rA|0) + rB (exec.sv w_agu) */
`define PPC_DCBZ 8
/* lwbrx/lhbrx/stwbrx/sthbrx: a plain LW/LHU/SW/SH whose register value is
 * byte-reversed (the load's result in core_l1d_l1i.sv, the store's data in
 * exec.sv's store-data stage) */
`define PPC_BRX 9
/* FP: the arithmetic op rounds to single precision (fadds ... frsp); the
 * operands and the result are doubles */
`define PPC_FSGL 10
/* stfiwx: SWC1 stores the FPR's low word as is (else SWC1 is stfs, which
 * narrows the double, fp_ppc.vh) */
`define PPC_FRAW 11
/* MSR[LE] at decode: the access goes to EA ^ (8 - size) (a doubleword as is),
 * and one not naturally aligned takes the alignment exception (exec.sv) */
`define PPC_LE 12
/* MSR[LE] and lmw/stmw or a string op: the alignment exception at its first
 * access */
`define PPC_LEX 13
/* XER's renamed files (uop.xsrc / uop.xdst index) */
`define XCA 0
`define XSO 1

function logic is_mult(opcode_t op);
   logic     x;
   case(op)
     P_MULLW:
       x = 1'b1;
     P_MULHW:
       x = 1'b1;
     P_MULHWU:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase
   return x;
endfunction // is_mult

function logic is_xflush(logic [8:0] op);
   logic     x;
   case(op)
     XFLUSH:
       x = 1'b1;
     XPG_WBINV:
       x = 1'b1;
     XPG_INV:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase
   return x;
endfunction // is_xflush

function logic is_div(opcode_t op);
   logic     x;
   case(op)
     P_DIVW:
       x = 1'b1;
     P_DIVWU:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase
   return x;
endfunction // is_div

/* the stores the LSU holds until retirement and drains itself: all of them but
 * the CACHE ops (serializing, answered when done) */
function logic is_lsu_store(opcode_t op);
   return (op == SB) | (op == SH) | (op == SW) | (op == SWC1) | (op == SDC1);
endfunction

function logic is_store(opcode_t op);
   logic     x;
   case(op)
     SB:
       x = 1'b1;
     SH:
       x = 1'b1;
     SW:
       x = 1'b1;
     SWC1:   /* FP stores are stores too -- exec.sv remaps SWC1->MEM_SW / SDC1->MEM_SD,
              * but t_rob_tail.is_store and t_blocked_by_store use is_store() on the
              * ORIGINAL op, so without these an sdc1/swc1 was is_store=0 in the ROB and
              * did not block a younger load (FP interrupt-resume wedge suspect). */
       x = 1'b1;
     SDC1:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase // case (op)
   return x;
endfunction // is_store

function logic is_load(logic [8:0] op);
   logic     x;
   case(op)
     LB:
       x = 1'b1;
     LBU:
       x = 1'b1;     
     LH:
       x = 1'b1;
     LHU:
       x = 1'b1;     
     LW:
       x = 1'b1;
     LWC1:   /* FP loads are loads too (exec.sv remaps LWC1->MEM_LW / LDC1->MEM_LD) */
       x = 1'b1;
     LDC1:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase // case (op)
   return x;
endfunction // is_load


typedef struct packed {
   opcode_t op;
   
   logic [`LG_PRF_ENTRIES-1:0] srcA;
   logic 		       srcA_valid;
   logic 		       fp_srcA_valid;
   logic [`LG_PRF_ENTRIES-1:0] srcB;
   logic 		       srcB_valid;
   logic 		       fp_srcB_valid;
   logic [`LG_PRF_ENTRIES-1:0] srcC;
   logic 		       srcC_valid;
   logic 		       fp_srcC_valid;
   logic [`LG_PRF_ENTRIES-1:0] dst;
   logic 		       dst_valid;
   logic 		       fp_dst_valid;
   /* icc rename tags (flags_src_valid / flags_dst_valid; core.sv) */
   logic [`LG_ICC_PRF_ENTRIES-1:0] icc_src;
   logic [`LG_ICC_PRF_ENTRIES-1:0] icc_dst;
   logic 			    flags_src_valid;   /* SPARC: srcC is the icc (flags RAT) */
   logic 			    flags_dst_valid;   /* SPARC: dst also takes icc */
   logic [4:0] 		    cond;              /* PPC bc: BO[4:1] (cond[3:0]); tw/twi: TO */
   logic [3:0] 		    fsrc;              /* PPC: the flag register flags_src_valid reads */
   logic [3:0] 		    fdst;              /* PPC: the flag register flags_dst_valid writes */
   /* PPC: XER's renamed files, [XCA] CA and [XSO] {SO, OV}: which a uop reads
    * and writes (a writer always has dst_valid, as a flag writer), and the
    * physical entries rename gives it */
   logic [1:0] 		    xsrc_valid;
   logic [1:0] 		    xdst_valid;
   logic [1:0][`LG_XER_PRF_ENTRIES-1:0] xsrc;
   logic [1:0][`LG_XER_PRF_ENTRIES-1:0] xdst;
   logic [13:0] 		    ppc;               /* PPC: PPC_* bits */
   logic 		    crack0;            /* uop0 of a cracked instruction: not an architectural retirement */
   logic 			    is_call;           /* SPARC call / jmpl rd=%o7 (return stack push) */
   logic 			    is_ret;            /* SPARC ret / retl: jmpl %i7+8 / %o7+8, rd %g0 */
     
   logic [15:0] 	       imm;
   logic [16:0] 	       align_dsisr;   /* PPC: the alignment exception's DSISR[15:31] (decode_ppc.sv) */
   logic [`M_WIDTH-17:0]       jmp_imm;
   logic [`M_WIDTH-1:0]        pc;
   logic [`M_WIDTH-1:0]        pred_target;
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic 		       serializing_op;
   logic 		       must_restart;
   logic 		       oldest_first;
   logic 		       br_pred;
   logic 		       is_int;
   logic 		       is_br;
   logic 		       is_bru;     /* a branch that only reads a CR field: the in-order
					    * branch queue (exec.sv), not the integer ALU */
   logic 		       is_mem;
   logic 		       is_store;
   logic 		       ea_upd;     /* store with update: one ROB entry, dispatched to the
					    * mem queue (the store) and the int queue (rA = EA,
					    * exec.sv int_copy); retire waits for both halves */
   logic 		       is_cache;   /* MIPS CACHE op (serializing flush) */
   cache_act_t 	       cache_act;  /* the CACHE op's retire-time action (machine.vh) */
   logic 		       is_fp;   /* compute FP op (routes to the FP issue queue) */
   logic [`LG_BPU_TBL_SZ-1:0]      bpu_idx;
   logic [7:0] 	       asi;        /* SPARC memory ops: the address space identifier */
   mmu_fault_t 	       mmu;        /* instruction_access_exception: the FSR fields */
`ifdef VERILATOR
   logic [31:0] 	       clear_id;
   logic [31:0] 	       raw_insn;   /* the fetched word, for the co-sim checker (stale-L1I fetches) */
`endif
`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] 	    fetch_cycle;
`endif
`ifdef ENABLE_EXC_RING
   /* raw fetched instruction word, carried decode->alloc so the exception ring can
    * record what the core ACTUALLY decoded -- diff vs DRAM[pc] catches I-side fetch
    * corruption (fetched != memory). Debug-only; dropped when ENABLE_EXC_RING is off. */
   logic [31:0] 	    insn;
`endif
} uop_t;

/* SECOND_EXEC_PORT: the uops the cheap ALU executes -- single cycle, srcA/srcB
 * only, a GPR result and/or a CR field (the record forms' CR0, a compare's field),
 * XER[SO] the only other input.  No CA or OV (xdst, XCA, OE), no CR source, no
 * srcC, no store-with-update int half (ea_upd, ea_complete), nothing serializing
 * or ROB-head ordered.  Must match the ALU2 case in exec.sv arm for arm. */
function logic is_cheap_int(uop_t u);
   logic     x;
   case(u.op)
     S_ADD, S_AND, S_ANDN, S_OR, S_ORN, S_XOR, S_XNOR:
       x = 1'b1;
     P_SUBF, P_NAND, P_NOR, P_SLW, P_SRW, P_CNTLZW, P_EXTSB, P_EXTSH:
       x = 1'b1;
     P_RLWINM, P_RLWIMI, P_REC, P_CMP, P_CMPL:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase
   return x && u.is_int && !u.is_mem && !u.is_br && !u.ea_upd &&
     !u.serializing_op && !u.must_restart && !u.oldest_first &&
     !u.flags_src_valid && !u.srcC_valid && !u.xsrc_valid[`XCA] &&
     (u.xdst_valid == 2'b00) && !u.ppc[`PPC_OE] && !u.ppc[`PPC_RC];
endfunction // is_cheap_int



`endif
