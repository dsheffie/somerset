`ifndef __fp_ppc_hdr__
`define __fp_ppc_hdr__

`include "rob.vh"

/* somerset: PowerPC FP data moves (the bit-exact rules of fp_iss.cc
 * fp_single_to_double / fp_double_to_single).  An FPR always holds a double. */

/* lfs: a single widens to a double exactly.  An SNaN stays signalling; a single
 * denormal is a normal double (exponent 896 - leading zeros) */
function automatic logic [63:0] ppc_sgl_to_dbl(input logic [31:0] w);
   logic [4:0] lz;
   logic       found;
   logic [22:0] m;
   begin
      lz = 5'd0;
      found = 1'b0;
      for(integer i = 22; i >= 0; i = i - 1)
	begin
	   if(!found && w[i])
	     begin
		found = 1'b1;
		lz = 5'(22 - i);
	     end
	end
      m = w[22:0] << (lz + 5'd1);
      if(w[30:23] == 8'hff)
	begin
	   ppc_sgl_to_dbl = {w[31], 11'h7ff, w[22:0], 29'd0};
	end
      else if(w[30:23] == 8'd0)
	begin
	   ppc_sgl_to_dbl = (w[22:0] == 23'd0) ? {w[31], 63'd0} :
			    {w[31], 11'd896 - {6'd0, lz}, m, 29'd0};
	end
      else
	begin
	   ppc_sgl_to_dbl = {w[31], {3'd0, w[30:23]} + 11'd896, w[22:0], 29'd0};
	end
   end
endfunction // ppc_sgl_to_dbl

/* stfs: no rounding.  In single range (and zero, inf, NaN) the bits are copied;
 * below it the value is denormalized by truncation (exponent 874..896 keeps
 * some fraction); tinier values store a signed zero */
function automatic logic [31:0] ppc_dbl_to_sgl(input logic [63:0] d);
   logic [10:0] e;
   logic [23:0] sh;
   begin
      e = d[62:52];
      sh = {1'b1, d[51:29]} >> (11'd897 - e);
      if((e > 11'd896) || (d[62:0] == 63'd0))
	begin
	   ppc_dbl_to_sgl = {d[63:62], d[58:29]};
	end
      else if(e < 11'd874)
	begin
	   ppc_dbl_to_sgl = {d[63], 31'd0};
	end
      else
	begin
	   ppc_dbl_to_sgl = {d[63], 8'd0, sh[22:0]};
	end
   end
endfunction // ppc_dbl_to_sgl

/* ---- FPSCR (IBM bit n is bit 31 - n here; fp_iss.hh FPSCR_*) ---- */
localparam logic [31:0] FPSCR_EXC_ALL = 32'h1ff80700;   /* OX..VXVC, VXSOFT, VXSQRT, VXCVI */
localparam logic [31:0] FPSCR_VX_ALL  = 32'h01f80700;   /* the invalid-operation causes */
localparam logic [31:0] FPSCR_RSVD    = 32'h00000800;   /* bit 20: reads 0 */

/* the side table's exception bits (rob.vh FPF_EXC) at their FPSCR positions */
function automatic logic [31:0] fpscr_exc32(input logic [11:0] e);
   begin
      fpscr_exc32 = {3'b000, e[11:2], 9'd0, e[1], e[0], 8'd0};
   end
endfunction // fpscr_exc32

/* VX (bit 2) and FEX (bit 1) from the other bits */
function automatic logic [31:0] fpscr_summary(input logic [31:0] f);
   logic [31:0] t;
   begin
      t = f;
      t[29] = |(f & FPSCR_VX_ALL);
      t[30] = (t[29] & f[7]) | (f[28] & f[6]) | (f[27] & f[5]) | (f[26] & f[4]) | (f[25] & f[3]);
      fpscr_summary = t;
   end
endfunction // fpscr_summary

/* one retiring FP op's effect (rob.vh FPF_*): FR/FI and FPRF as the op writes
 * them, the exception bits ORed in, FX when one goes 0 -> 1 */
function automatic logic [31:0] fpscr_apply(input logic [31:0] old, input logic [`FPF_W-1:0] fpf);
   logic [31:0] t;
   logic [31:0] x;
   begin
      t = old;
      x = fpscr_exc32(fpf[`FPF_EXC]);
      if(fpf[`FPF_WFRFI])
	begin
	   t[18] = fpf[`FPF_FR];
	   t[17] = fpf[`FPF_FI];
	end
      if(fpf[`FPF_WC])
	begin
	   t[16] = fpf[18];
	end
      if(fpf[`FPF_WFPCC])
	begin
	   t[15:12] = fpf[17:14];
	end
      t = t | x;
      if(|(x & ~old & FPSCR_EXC_ALL))
	begin
	   t[31] = 1'b1;
	end
      fpscr_apply = fpscr_summary(t);
   end
endfunction // fpscr_apply

/* ---- the PowerPC rules around the IEEE units (fp_iss.cc fp_arith) ----
 * A unit computes the IEEE result; what PowerPC defines on top is decided
 * here: before the unit, a NaN operand (frA, then frB -- the uop's srcA, then
 * srcB, for every op: fmul's frC rides srcB, a unary op's frB srcA) or an
 * invalid operation makes the result (ppc_fp_pre); after it, the side table
 * entry (ppc_fp_post) */
localparam logic [2:0] PPC_CLS_ADD  = 3'd0;
localparam logic [2:0] PPC_CLS_SUB  = 3'd1;
localparam logic [2:0] PPC_CLS_MUL  = 3'd2;
localparam logic [2:0] PPC_CLS_DIV  = 3'd3;
localparam logic [2:0] PPC_CLS_SQRT = 3'd4;
localparam logic [2:0] PPC_CLS_UN   = 3'd5;   /* fres, frsp: only the NaN rule */
localparam logic [2:0] PPC_CLS_FMA  = 3'd6;   /* fmadd, fnmadd: a * b + c */
localparam logic [2:0] PPC_CLS_FMS  = 3'd7;   /* fmsub, fnmsub: a * b - c */
localparam logic [63:0] PPC_DNAN = 64'h7ff8000000000000;

function automatic logic ppc_is_nan(input logic [63:0] x);
   begin
      ppc_is_nan = (&x[62:52]) & (|x[51:0]);
   end
endfunction
function automatic logic ppc_is_snan(input logic [63:0] x);
   begin
      ppc_is_snan = ppc_is_nan(x) & !x[51];
   end
endfunction
function automatic logic ppc_is_inf(input logic [63:0] x);
   begin
      ppc_is_inf = (x[62:0] == 63'h7ff0000000000000);
   end
endfunction
function automatic logic ppc_is_zero(input logic [63:0] x);
   begin
      ppc_is_zero = (x[62:0] == 63'd0);
   end
endfunction

/* {special, exc (FPF_EXC order), the result}: special = a NaN operand or an
 * invalid operation decided the result (the unit's is ignored).  The
 * multiply-adds: a = frA, b = frC, c = frB, so the NaN order (frA, frB, frC)
 * is a, c, b; c is unused by the other classes */
function automatic logic [76:0] ppc_fp_pre(input logic [2:0] cls, input logic sgl,
					   input logic [63:0] a, input logic [63:0] b,
					   input logic [63:0] c);
   logic        un, fma;
   logic        b_nan, c_nan, any_nan, snan, imz;
   logic [63:0] nan;
   logic [11:0] exc;
   begin
      un = (cls == PPC_CLS_SQRT) || (cls == PPC_CLS_UN);
      fma = (cls == PPC_CLS_FMA) || (cls == PPC_CLS_FMS);
      b_nan = !un & ppc_is_nan(b);
      c_nan = fma & ppc_is_nan(c);
      any_nan = ppc_is_nan(a) | b_nan | c_nan;
      snan = ppc_is_snan(a) | (!un & ppc_is_snan(b)) | (fma & ppc_is_snan(c));
      nan = (ppc_is_nan(a) ? a : c_nan ? c : b) | 64'h0008000000000000;
      /* inf * 0 in a multiply-add is invalid even when frB is a NaN */
      imz = fma & !ppc_is_nan(a) & !ppc_is_nan(b) &
	    ((ppc_is_inf(a) & ppc_is_zero(b)) | (ppc_is_zero(a) & ppc_is_inf(b)));
      if(sgl)
	begin
	   nan[28:0] = 29'd0;   /* a single NaN keeps the top 23 fraction bits */
	end
      exc = {4'd0, snan, 3'd0, imz, 3'd0};   /* VXSNAN, VXIMZ */
      if(!any_nan)
	begin
	   case(cls)
	     PPC_CLS_FMA, PPC_CLS_FMS:
	       begin
		  /* VXISI: an infinite product meets an infinite addend of the
		   * other effective sign */
		  exc[6] = !imz & (ppc_is_inf(a) | ppc_is_inf(b)) & ppc_is_inf(c) &
			   ((a[63] ^ b[63]) != (c[63] ^ (cls == PPC_CLS_FMS)));
	       end
	     PPC_CLS_ADD:
	       begin
		  exc[6] = ppc_is_inf(a) & ppc_is_inf(b) & (a[63] != b[63]);   /* VXISI */
	       end
	     PPC_CLS_SUB:
	       begin
		  exc[6] = ppc_is_inf(a) & ppc_is_inf(b) & (a[63] == b[63]);
	       end
	     PPC_CLS_MUL:
	       begin
		  exc[3] = (ppc_is_inf(a) & ppc_is_zero(b)) | (ppc_is_zero(a) & ppc_is_inf(b));   /* VXIMZ */
	       end
	     PPC_CLS_DIV:
	       begin
		  exc[5] = ppc_is_inf(a) & ppc_is_inf(b);     /* VXIDI */
		  exc[4] = ppc_is_zero(a) & ppc_is_zero(b);   /* VXZDZ */
	       end
	     PPC_CLS_SQRT:
	       begin
		  exc[1] = a[63] & !ppc_is_zero(a);           /* VXSQRT */
	       end
	     default:
	       begin
	       end
	   endcase
	end
      ppc_fp_pre = {any_nan | (|exc[6:0]), exc, any_nan ? nan : PPC_DNAN};
   end
endfunction // ppc_fp_pre

/* fcmpu / fcmpo: the CR field {LT, GT, EQ, UN} and the side table entry (FPCC,
 * VXSNAN; fcmpo's VXVC for a QNaN, or an SNaN with VE = 0) */
function automatic logic [`FPF_W+3:0] ppc_fcmp(input logic [63:0] a, input logic [63:0] b,
					       input logic ordered, input logic ve);
   logic        nan, sn, lt, eq;
   logic [3:0]  c;
   logic [`FPF_W-1:0] f;
   begin
      nan = ppc_is_nan(a) | ppc_is_nan(b);
      sn = ppc_is_snan(a) | ppc_is_snan(b);
      eq = (a == b) | (ppc_is_zero(a) & ppc_is_zero(b));
      lt = !eq & ((a[63] & !b[63]) | (!a[63] & !b[63] & (a[62:0] < b[62:0])) |
		  (a[63] & b[63] & (a[62:0] > b[62:0])));
      c = nan ? 4'h1 : lt ? 4'h8 : eq ? 4'h2 : 4'h4;
      f = '0;
      f[`FPF_WFPCC] = 1'b1;
      f[17:14] = c;
      f[`FPF_EXC] = {4'd0, sn, 4'd0, ordered & nan & (!sn | !ve), 2'd0};
      ppc_fcmp = {c, f};
   end
endfunction // ppc_fcmp

/* FPRF of a result: a single-precision result is classed as a single (a
 * single denormal is a normal double, exponent below 897) */
function automatic logic [4:0] ppc_fprf(input logic [63:0] v, input logic sgl);
   begin
      if(ppc_is_nan(v))
	begin
	   ppc_fprf = 5'h11;
	end
      else if(ppc_is_inf(v))
	begin
	   ppc_fprf = v[63] ? 5'h09 : 5'h05;
	end
      else if(ppc_is_zero(v))
	begin
	   ppc_fprf = v[63] ? 5'h12 : 5'h02;
	end
      else if((v[62:52] == 11'd0) || (sgl && (v[62:52] < 11'd897)))
	begin
	   ppc_fprf = v[63] ? 5'h18 : 5'h14;
	end
      else
	begin
	   ppc_fprf = v[63] ? 5'h08 : 5'h04;
	end
   end
endfunction // ppc_fprf

/* an arithmetic op's side table entry from the final result y, the pre-unit
 * decision, and the unit's {V,Z,O,U,I}, FR and denorm (from the divider and
 * frsp: a denormal operand or a tiny result, not modeled there yet, so unimpl;
 * fpu_fma handles denormals and never raises it).  An enabled invalid, zero
 * divide, overflow or underflow is unimpl too (the ISS halts on the latter
 * two; the "frD unchanged" rule of the first two is not modeled) */
function automatic logic [`FPF_W-1:0] ppc_fp_post(input logic [76:0] pre, input logic [63:0] y,
						  input logic sgl, input logic [4:0] ff,
						  input logic fr, input logic denorm,
						  input logic [31:0] fpscr);
   logic [11:0] exc;
   logic        fi, f_r, unimpl;
   begin
      if(pre[76])
	begin
	   exc = pre[75:64];
	   fi = 1'b0;
	   f_r = 1'b0;
	end
      else
	begin
	   exc = {ff[2], ff[1], ff[3], ff[0], 8'd0};   /* OX, UX, ZX, XX */
	   fi = ff[0];
	   f_r = fr;
	end
      unimpl = (!pre[76] & denorm) | (fpscr[7] & (|exc[7:0])) | (fpscr[4] & exc[9]) |
	       (fpscr[6] & exc[11]);
      ppc_fp_post = {unimpl, 3'b111, ppc_fprf(y, sgl), f_r, fi, exc};
   end
endfunction // ppc_fp_post

`endif
