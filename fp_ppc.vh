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

/* frsqrte: the 604-style estimate of 1 / sqrt(x), well inside the architected
 * 1/32 (worst 0.84%).  For a positive normal x = 2^e * 1.m the result is
 * 2^r * 1.f with r = -e/2 - 1 (e even) or -(e-1)/2 - 1 (e odd), so its biased
 * exponent is (3068 - E - E[0]) / 2, always normal; f comes from a table indexed by
 * {E[0], m[51:47]}, each entry the bin's midpoint value (fp_iss.cc has the same
 * table).  A denormal is normalized first: with lz leading zeros in its fraction
 * it is 2^(-lz - 1023) * 1.m, i.e. biased exponent -lz, so r = (3068 + lz -
 * lz[0]) / 2 (still normal).  A zero gives an infinity of its sign, +inf gives
 * +0; a NaN or a negative is ppc_fp_pre's */
function automatic logic [63:0] ppc_rsqrte(input logic [63:0] x);
   logic [12:0] e;
   logic [12:0] r;
   logic [51:0] m;
   logic [5:0]  lz;
   logic 	found;
   logic [7:0]  f;
   begin
      lz = 6'd0;
      found = 1'b0;
      for(integer i = 51; i >= 0; i = i - 1)
	begin
	   if(!found && x[i])
	     begin
		found = 1'b1;
		lz = 6'(51 - i);
	     end
	end
      if(x[62:52] == 11'd0)
	begin
	   m = x[51:0] << (lz + 6'd1);
	   e = 13'd0 - {7'd0, lz};
	end
      else
	begin
	   m = x[51:0];
	   e = {2'd0, x[62:52]};
	end
      r = (13'd3068 - e - {12'd0, e[0]}) >> 1;
      f = 8'd0;
      case({e[0], m[51:47]})
	  6'd0: f = 8'd103;
	  6'd1: f = 8'd98;
	  6'd2: f = 8'd93;
	  6'd3: f = 8'd88;
	  6'd4: f = 8'd83;
	  6'd5: f = 8'd78;
	  6'd6: f = 8'd74;
	  6'd7: f = 8'd70;
	  6'd8: f = 8'd66;
	  6'd9: f = 8'd62;
	  6'd10: f = 8'd58;
	  6'd11: f = 8'd55;
	  6'd12: f = 8'd51;
	  6'd13: f = 8'd48;
	  6'd14: f = 8'd44;
	  6'd15: f = 8'd41;
	  6'd16: f = 8'd38;
	  6'd17: f = 8'd35;
	  6'd18: f = 8'd32;
	  6'd19: f = 8'd29;
	  6'd20: f = 8'd27;
	  6'd21: f = 8'd24;
	  6'd22: f = 8'd21;
	  6'd23: f = 8'd19;
	  6'd24: f = 8'd16;
	  6'd25: f = 8'd14;
	  6'd26: f = 8'd12;
	  6'd27: f = 8'd10;
	  6'd28: f = 8'd7;
	  6'd29: f = 8'd5;
	  6'd30: f = 8'd3;
	  6'd31: f = 8'd1;
	  6'd32: f = 8'd252;
	  6'd33: f = 8'd244;
	  6'd34: f = 8'd237;
	  6'd35: f = 8'd230;
	  6'd36: f = 8'd223;
	  6'd37: f = 8'd217;
	  6'd38: f = 8'd211;
	  6'd39: f = 8'd205;
	  6'd40: f = 8'd199;
	  6'd41: f = 8'd194;
	  6'd42: f = 8'd188;
	  6'd43: f = 8'd183;
	  6'd44: f = 8'd178;
	  6'd45: f = 8'd173;
	  6'd46: f = 8'd169;
	  6'd47: f = 8'd164;
	  6'd48: f = 8'd160;
	  6'd49: f = 8'd156;
	  6'd50: f = 8'd152;
	  6'd51: f = 8'd148;
	  6'd52: f = 8'd144;
	  6'd53: f = 8'd140;
	  6'd54: f = 8'd136;
	  6'd55: f = 8'd133;
	  6'd56: f = 8'd129;
	  6'd57: f = 8'd126;
	  6'd58: f = 8'd123;
	  6'd59: f = 8'd119;
	  6'd60: f = 8'd116;
	  6'd61: f = 8'd113;
	  6'd62: f = 8'd110;
	  6'd63: f = 8'd107;
	  default: f = 8'd0;
      endcase
      if(ppc_is_zero(x))
	begin
	   ppc_rsqrte = {x[63], 11'h7ff, 52'd0};
	end
      else if(ppc_is_inf(x))
	begin
	   ppc_rsqrte = 64'd0;
	end
      else
	begin
	   ppc_rsqrte = {1'b0, r[10:0], f, 44'd0};
	end
   end
endfunction // ppc_rsqrte

/* an arithmetic op's side table entry from the final result y, the pre-unit
 * decision, and the unit's {V,Z,O,U,I}, FR and denorm (unimpl; every PowerPC
 * unit does denormals in hardware now -- the divider a bit per cycle, frsp on
 * the fma -- so only the ENABLE_MIPS4 rsqrt still raises it).  An enabled invalid, zero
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
