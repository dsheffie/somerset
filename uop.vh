`ifndef __uop_hdr__
`define __uop_hdr__

`include "machine.vh"

typedef enum logic [8:0]
  {
   MFC1 = 'd42,
   MTC1 = 'd43,
   LW = 'd44,
   LB = 'd45,
   LBU = 'd46,
   LH = 'd47,
   LHU = 'd48,
   SB = 'd49,
   SH = 'd50,
   SW = 'd51,
   MTC1_MERGE = 'd70,
   MFC1_MERGE = 'd71,
   NOP = 'd75,
   LD = 'd88,
   SD = 'd89,
   II = 'd118,
   IRQ = 'd119,
   CHWB = 'd122,      /* CACHE D Hit-Writeback -- mem uop, dtlb-translated (mapped K2SEG buffers) */
   CHWBINV = 'd123,   /* CACHE D Hit-Writeback-Invalidate -- mem uop */
   CHINV = 'd124,     /* CACHE D Hit-Invalidate -- mem uop */
   /* branch-and-link REGIMM variants (BGEZAL/BGEZALL already above) */
   /* register/immediate traps (the immediate forms reuse these ops with
    * srcB_valid=0 and compare against the sign-extended imm; TEQ/TNE reused) */
   /* FP loads/stores */
   LWC1,
   SWC1,
   LDC1,
   SDC1,
   CFC1,  /* move from FP control reg (FCR0=FIR / FCR31=FCSR) -> GPR */
   CTC1,  /* move GPR -> FP control reg (FCR31=FCSR) */
   DMTC1, /* 64-bit GPR -> FPR move (full reg, no sign-ext) */
   DMFC1, /* 64-bit FPR -> GPR move (full reg) */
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
   /* FP branches (read the FCR condition-code bit; run in the int pipe) */
   BC1T,
   BC1F,
   BC1TL,
   BC1FL,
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
   /* ENABLE_MIPS4 (MIPS IV): rd = (rt != 0 / == 0) ? rs : rd.  srcA = rs, srcB = rd
    * (renamed: the old rd), srcC = rt, read only as its physical register's zero flag */
   /* ENABLE_MIPS4 (MIPS IV movt/movf): rd = (FCC[cc] == tf) ? rs : rd.  srcA = rs,
    * srcB = rd (renamed: the old rd), the renamed FCC like BC1x (fcr_src_valid,
    * hilo_src), cc in srcC (not renamed), tf in imm[0] */
   MOVCI,
   /* ENABLE_MIPS4 (MIPS IV movt/movf/movz/movn.fmt): fd = cond ? fs : fd.  srcA = fs,
    * srcB = fd (renamed: the old fd); imm[5:4] = 0 FCC (imm[2:0] cc, imm[3] tf),
    * 1 movz / 2 movn on GPR rt = srcC (int-renamed, read as its zero flag) */
   FP_CMOV,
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
   /* R10000 secondary-cache CACHE ops (decode_mips.sv r10k_cache_act CA_BLK_*): one
    * mem uop each, carried to the L2 as MEM_BLK_* for the 128-byte block */
   CHBWBINV,   /* 0x17 Hit WB-Inv S */
   CHBINV,     /* 0x13 Hit Inv S */
   CHBIDX,     /* 0x03 Index WB-Inv S */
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
    *   fcc stays on the FCR rename (fcr_src_valid / fcr_dst_valid);
    *   Y is the HILO rename (hilo_src_valid / hilo_dst_valid);
    *   Bicc/FBfcc/Ticc carry their condition in uop.cond;
    *   memory ops use the LSU's layout: address = srcA + (srcC_valid ? R[srcC] :
    *   sext(imm)), and store (or swap) data in srcB (fp_srcB_valid for stf/stdf);
    *   every memory op carries its ASI in uop.asi;
    *   the plain integer loads and stores are the LSU's own ops (ld LW, ldub LBU,
    *   ldsb LB, lduh LHU, ldsh LH, st SW, stb SB, sth SH): exec.sv's mem pipe and
    *   the LSU classify by op, and these behave exactly as those (big-endian);
    *   ldd is the 64-bit LD with a second destination: dst = rd gets the word at
    *   the address, dst2 = rd+1 (flat index dst+1) the next one.  It allocates
    *   alone (core.sv: its second register takes the second slot's allocator);
    *   std is the 64-bit SD: data {R[srcB] = rd, R[srcD] = rd+1}, the two read
    *   through the one store-data port on consecutive cycles (exec.sv).
    * Register specifiers are flat arch indices (machine.vh N_INT_ARCH_REGS). */
   S_ADD,
   S_ADDCC,
   S_ADDX,
   S_ADDXCC,
   S_SUB,
   S_SUBCC,
   S_SUBX,
   S_SUBXCC,
   S_AND,
   S_ANDCC,
   S_ANDN,
   S_ANDNCC,
   S_OR,
   S_ORCC,
   S_ORN,
   S_ORNCC,
   S_XOR,
   S_XORCC,
   S_XNOR,
   S_XNORCC,
   S_TADDCC,
   S_TSUBCC,
   S_TADDCCTV,
   S_TSUBCCTV,
   S_MULSCC,     /* serializing (reads and writes rd, Y, icc) */
   S_SLL,
   S_SRL,
   S_SRA,
   S_UMUL,       /* rd and Y */
   S_SMUL,
   S_UMULCC,
   S_SMULCC,
   S_UDIV,       /* reads Y (the dividend's high word) */
   S_SDIV,
   S_UDIVCC,
   S_SDIVCC,
   S_SETHI,      /* rd = {jmp_imm, imm} */
   /* state registers: all but RDY/WRY are serializing */
   S_RDY,
   S_WRY,
   S_RDPSR,
   S_WRPSR,
   S_RDWIM,
   S_WRWIM,
   S_RDTBR,
   S_WRTBR,
   /* control transfer */
   S_BICC,       /* target pc + {jmp_imm, imm} */
   S_FBFCC,
   S_CALL,       /* %o7 = pc, target pc + {jmp_imm, imm} */
   S_JMPL,       /* rd = pc, target rs1 + op2 (prediction in pred_target) */
   S_RETT,       /* serializing; CWP+1, ET=1, S=PS, target rs1 + op2 */
   S_TICC,       /* trap 0x80 + ((rs1 + op2) & 0x7f) if cond(icc) */
   S_FLUSH,      /* serializing: I-cache coherence at rs1 + op2 */
   /* memory: address rs1 + op2, ASI in uop.asi */
   S_LDSTUB,
   S_SWAP,
   S_LDFSR,
   S_STFSR,
   S_STDFQ,
   /* FP ops without a MIPS twin (the rest reuse SP_ADD, CVT_S_W, ...) */
   S_FSMULD,
   S_FCMPS,      /* imm[6] = fcmpe (signal on unordered) */
   S_FCMPD,
   /* rd %asr16-19, the PMU (user readable): imm[1:0] selects cycles [31:0],
    * cycles [63:32], retired instructions [31:0], retired instructions [63:32] */
   S_RDASR,
   /* casa [rs1] asi, rs2, rd (LEON3's V8 CASA): one l1d RMW like S_SWAP;
    * store-buffer data {rd = swap value, rs2 = compare value} (decode_sparc.sv) */
   S_CASA,
   /* ---- somerset: 32-bit PowerPC (decode_ppc.sv).  Conventions:
    *   operand 2 = srcB_valid ? R[srcB] : the 32-bit immediate in {jmp_imm, imm};
    *   the plain loads/stores and S_ADD/S_AND/S_OR/S_XOR/S_ANDN/S_ORN/S_XNOR are
    *   shared with SPARC;
    *   flag registers (the icc machinery, one source and one destination per
    *   uop): fsrc/fdst name the field, 0..7 = CR0..CR7, 8 = XER[CA].  A flag
    *   writer always has dst_valid (a dummy arch-0 dst when it writes no GPR);
    *   ppc[PPC_REC]: the flag result is CR0 from the int result (LT/GT/EQ, SO =
    *   ppc[PPC_SO]) instead of the op's own flag output. */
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
   P_MFXER,     /* rd = {jmp_imm, imm} (XER without CA, committed) | CA << 29 */
   P_B,         /* target = (ppc[PPC_AA] ? 0 : pc) + {jmp_imm, imm}; LK: rd = pc + 4 */
   P_BC,        /* BO[4:1] in cond, BI bit in ppc[PPC_BI]; decrement: srcA = CTR, rd = CTR - 1 */
   P_BCLR,      /* target R[srcA] = LR & ~3 */
   P_BCCTR      /* target R[srcA] = CTR & ~3 */
   } opcode_t;

/* uop.ppc bits */
`define PPC_SO 0
`define PPC_BI 2:1
`define PPC_AA 3
`define PPC_LK 4
`define PPC_REC 7
/* flag register numbers (uop.fsrc / uop.fdst) */
`define FLAG_CA 4'd8

function logic is_mult(opcode_t op);
   logic     x;
   case(op)
     S_UMUL:
       x = 1'b1;
     S_SMUL:
       x = 1'b1;
     S_UMULCC:
       x = 1'b1;
     S_SMULCC:
       x = 1'b1;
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

function logic is_xflush(opcode_t op);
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
     S_UDIV:
       x = 1'b1;
     S_SDIV:
       x = 1'b1;
     S_UDIVCC:
       x = 1'b1;
     S_SDIVCC:
       x = 1'b1;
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
   return (op == SB) | (op == SH) | (op == SW) | (op == SD) | (op == SWC1) | (op == SDC1) |
          (op == S_STFSR) | (op == S_STDFQ);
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
     SD:
       x = 1'b1;
     SWC1:   /* FP stores are stores too -- exec.sv remaps SWC1->MEM_SW / SDC1->MEM_SD,
              * but t_rob_tail.is_store and t_blocked_by_store use is_store() on the
              * ORIGINAL op, so without these an sdc1/swc1 was is_store=0 in the ROB and
              * did not block a younger load (FP interrupt-resume wedge suspect). */
       x = 1'b1;
     SDC1:
       x = 1'b1;
     S_STFSR:   /* stores of the FSR and the FP queue */
       x = 1'b1;
     S_STDFQ:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase // case (op)
   return x;
endfunction // is_store

function logic is_load(opcode_t op);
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
     LD:
       x = 1'b1;
     LWC1:   /* FP loads are loads too (exec.sv remaps LWC1->MEM_LW / LDC1->MEM_LD) */
       x = 1'b1;
     LDC1:
       x = 1'b1;
     S_LDFSR:   /* a load into the FSR */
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
   logic [`LG_PRF_ENTRIES-1:0] srcD;        /* SPARC std: rd+1 (the low data word) */
   logic 		       srcD_valid;
   logic [`LG_PRF_ENTRIES-1:0] dst;
   logic 		       dst_valid;
   logic [`LG_PRF_ENTRIES-1:0] dst2;        /* ldd: rd+1 */
   logic 		       dst2_valid;
   logic 		       fp_dst_valid;
   logic 		       fcr_dst_valid;

   logic 		       hilo_dst_valid;
   logic [`LG_HILO_PRF_ENTRIES-1:0] hilo_dst;

   logic 			    hilo_src_valid;
   logic [`LG_HILO_PRF_ENTRIES-1:0] hilo_src;
   /* icc rename tags (flags_src_valid / flags_dst_valid; core.sv) */
   logic [`LG_ICC_PRF_ENTRIES-1:0] icc_src;
   logic [`LG_ICC_PRF_ENTRIES-1:0] icc_dst;
   logic 			    fcr_src_valid;
   logic 			    flags_src_valid;   /* SPARC: srcC is the icc (flags RAT) */
   logic 			    flags_dst_valid;   /* SPARC: dst also takes icc */
   logic [3:0] 		    cond;              /* SPARC Bicc/FBfcc/Ticc condition; PPC bc: BO[4:1] */
   logic [3:0] 		    fsrc;              /* PPC: the flag register flags_src_valid reads */
   logic [3:0] 		    fdst;              /* PPC: the flag register flags_dst_valid writes */
   logic [7:0] 		    ppc;               /* PPC: PPC_* bits */
   logic 		    crack0;            /* uop0 of a cracked instruction: not an architectural retirement */
   logic 			    is_call;           /* SPARC call / jmpl rd=%o7 (return stack push) */
   logic 			    is_ret;            /* SPARC ret / retl: jmpl %i7+8 / %o7+8, rd %g0 */
     
   logic 		       has_delay_slot;
   logic 		       has_nullifying_delay_slot;
   /* SPARC b<cond>,a predicted not taken: fetch skipped its (annulled) slot, so it
    * has none in the stream; taken, it restarts into the slot (core.sv) */
   logic 		       annul_skip;
   logic [15:0] 	       imm;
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
   logic 		       is_mem;
   logic 		       is_store;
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



`endif
