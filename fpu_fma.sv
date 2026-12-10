// Fused multiply-add: y = round(a*c +- b), one rounding -- the 604's FPU shape
// (MPR 1994: add and multiply 3 cycles, 1/cycle, SP and DP, fmadd no slower).
// fadd and fmul run through it too:
//   mode FMA_MADD : a*c + (negb ? -b : b)
//   mode FMA_ADD  : a*1.0 + (negb ? -b : b)      (fadd, fsub)
//   mode FMA_MUL  : a*c, no addend                 (fmul; not "+ -0": +0 + -0 is
//                                                   -0 when rounding toward -inf)
// Operands and the result are IEEE doubles; sgl rounds to single precision and
// range and returns the single as a double (PowerPC FPRs).  fnmadd/fnmsub negate
// outside (the architecture negates the rounded result).
//
// NaN operands and invalid operations (inf*0, inf-inf) are decided before the
// unit (fp_ppc.vh ppc_fp_pre), which then ignores y; here they only need to not
// produce X.  Denormals are full hardware at fixed latency: no punt (denorm = 0).
//
// Datapath (p = 53).  a and c are normalized (lzc + shift) so the product P =
// sa*sc, 106 bits, has its leading 1 at bit 105 or 104.  A 163-bit window holds
// P at [106:1]; the addend's significand starts with its LSB at bit 109 and is
// shifted right by 108 - k, k = the addend LSB's offset in product-LSB units.
// Bits shifted out of the bottom OR into bit 0, the sticky.  That is exact for
// rounding: when the addend loses bits (k < -1) its MSB is below bit 52, more
// than 50 bits under P's leading 1, so at most one bit cancels and the rounding
// position stays far above bit 0.  When the addend is far bigger (k > 108) it is
// placed unshifted at [161:109] and the product becomes the sticky instead (it
// sits wholly below the addend's LSB, by 3 or more bits).  The window sum is
// then exact up to that one sticky unit.  Standard 3p+2 FMA width, + 1 bit.
//
// Rounding is at a variable position: the result LSB is the normal one (window
// bit 110, or 139 for single) or, for a tiny result, the bit worth 2^(emin-p+1).
// The integer q = the rounded significand then packs as a normal, a double
// denormal (exponent field 0), or for single precision as a normal double (a
// single denormal is a normal double, exponent below 897).
//
// Stages: S1 unpack + normalize a/c | S2 multiply, align b | S3 add |
//         S4 lzc + normalize | S5 round + pack.  Latency 5.

module fpu_fma(/*AUTOARG*/
   // Outputs
   y, denorm, fflags, fr,
   // Inputs
   clk, a, b, c, mode, negb, rm, sgl
   );
   localparam FMA_MADD = 2'd0;
   localparam FMA_ADD  = 2'd1;
   localparam FMA_MUL  = 2'd2;

   input logic 	      clk;
   input logic [63:0] a;
   input logic [63:0] b;
   input logic [63:0] c;
   input logic [1:0]  mode;
   input logic 	      negb;
   input logic [1:0]  rm;     /* FPSCR[RN]: 0 RN, 1 RZ, 2 RP, 3 RM */
   input logic 	      sgl;
   output logic [63:0] y;
   output logic        denorm;
   output logic [4:0]  fflags;   /* {V,Z,O,U,I} */
   output logic        fr;       /* the rounded magnitude is larger than the truncated one */

   localparam W = 163;          /* the sum window */
   localparam EB = 14;          /* signed exponents: products of denormals reach -2252 */

   // ================= S1: unpack, normalize a and c =================
   wire [63:0] t_c = (mode == FMA_ADD) ? 64'h3ff0000000000000 : c;
   wire        t_boff = (mode == FMA_MUL);

   wire [10:0] t_ea_f = a[62:52];
   wire [10:0] t_ec_f = t_c[62:52];
   wire [10:0] t_eb_f = b[62:52];
   wire        t_a_zero = (a[62:0] == 63'd0);
   wire        t_c_zero = (t_c[62:0] == 63'd0);
   wire        t_b_zero = t_boff | (b[62:0] == 63'd0);
   wire        t_a_inf = (t_ea_f == 11'h7ff);
   wire        t_c_inf = (t_ec_f == 11'h7ff);
   wire        t_b_inf = ~t_boff & (t_eb_f == 11'h7ff);

   wire [52:0] t_sa = {t_ea_f != 11'd0, a[51:0]};
   wire [52:0] t_sc = {t_ec_f != 11'd0, t_c[51:0]};
   wire [52:0] t_sb = t_boff ? 53'd0 : {t_eb_f != 11'd0, b[51:0]};

   wire [6:0]  t_lza, t_lzc;
   count_leading_zeros #(.LG_N(6)) clz_a(.in({t_sa, 11'd0}), .y(t_lza));
   count_leading_zeros #(.LG_N(6)) clz_c(.in({t_sc, 11'd0}), .y(t_lzc));

   /* unbiased exponents of the normalized significands: x = s * 2^(e-52) */
   wire signed [EB-1:0] t_ea = $signed({3'd0, (t_ea_f == 11'd0) ? 11'd1 : t_ea_f}) - 14'sd1023 -
			       $signed({7'd0, t_lza});
   wire signed [EB-1:0] t_ec = $signed({3'd0, (t_ec_f == 11'd0) ? 11'd1 : t_ec_f}) - 14'sd1023 -
			       $signed({7'd0, t_lzc});
   wire signed [EB-1:0] t_eb = $signed({3'd0, (t_eb_f == 11'd0) ? 11'd1 : t_eb_f}) - 14'sd1023;

   wire        t_ps = a[63] ^ t_c[63];
   /* no addend: give it the product's sign, so an exact zero keeps the product's */
   wire        t_bs = t_boff ? t_ps : (b[63] ^ negb);

   logic [52:0] r1_sa, r1_sc, r1_sb;
   logic signed [EB-1:0] r1_ea, r1_ec, r1_eb;
   logic 	r1_pzero, r1_bzero, r1_pinf, r1_binf, r1_ps, r1_bs, r1_sgl;
   logic [1:0] 	r1_rm;
   always_ff@(posedge clk)
     begin
	r1_sa <= t_sa << t_lza[5:0];
	r1_sc <= t_sc << t_lzc[5:0];
	r1_sb <= t_sb;
	r1_ea <= t_ea;
	r1_ec <= t_ec;
	r1_eb <= t_eb;
	r1_pzero <= t_a_zero | t_c_zero;
	r1_bzero <= t_b_zero;
	r1_pinf <= t_a_inf | t_c_inf;
	r1_binf <= t_b_inf;
	r1_ps <= t_ps;
	r1_bs <= t_bs;
	r1_sgl <= sgl;
	r1_rm <= rm;
     end // always_ff

   // ================= S2: multiply; align the addend =================
   wire [105:0] t_prod = r1_sa * r1_sc;
   /* k: the addend LSB (weight 2^(eb-52)) over the product LSB (2^(ea+ec-104)) */
   wire signed [EB-1:0] t_k = r1_eb - r1_ea - r1_ec + 14'sd52;
   /* a zero product never moves the addend, and a zero addend never pushes the
    * product into the sticky (a zero's exponent is meaningless, and fmul's addend
    * exponent is whatever frB's bits are) */
   wire 	t_bigb = r1_pzero | (~r1_bzero & (t_k > 14'sd108));
   wire signed [EB-1:0] t_sh_s = 14'sd108 - t_k;
   wire [7:0] 	t_sh = t_bigb ? 8'd0 : (t_sh_s > 14'sd255) ? 8'd255 : t_sh_s[7:0];
   wire [W-1:0] t_bfull = {1'b0, r1_sb, 109'd0};
   wire [W-1:0] t_bal = t_bfull >> t_sh;
   /* the bits pushed out the bottom, kept at the top */
   wire [W-1:0] t_bout = t_bfull << (9'd163 - {1'b0, t_sh});
   wire 	t_blost = (t_sh >= 8'd163) ? (r1_sb != 53'd0) : (t_bout != {W{1'b0}});
   /* the window's bit 0 weight */
   wire signed [EB-1:0] t_e0 = t_bigb ? (r1_eb - 14'sd161) : (r1_ea + r1_ec - 14'sd105);

   logic [105:0] r2_prod;
   logic [W-1:0] r2_b;
   logic 	 r2_bigb, r2_pzero, r2_bzero, r2_pinf, r2_binf, r2_ps, r2_bs, r2_sgl;
   logic signed [EB-1:0] r2_e0;
   logic [1:0] 	 r2_rm;
   always_ff@(posedge clk)
     begin
	r2_prod <= t_prod;
	r2_b <= {t_bal[W-1:1], t_bal[0] | t_blost};
	r2_bigb <= t_bigb;
	r2_e0 <= t_e0;
	r2_pzero <= r1_pzero;
	r2_bzero <= r1_bzero;
	r2_pinf <= r1_pinf;
	r2_binf <= r1_binf;
	r2_ps <= r1_ps;
	r2_bs <= r1_bs;
	r2_sgl <= r1_sgl;
	r2_rm <= r1_rm;
     end // always_ff

   // ================= S3: add / subtract =================
   wire [W-1:0] t_p = r2_bigb ? {{(W-1){1'b0}}, ~r2_pzero} : {56'd0, r2_prod, 1'b0};
   wire 	t_sub = r2_ps ^ r2_bs;
   wire [W:0] 	t_d1 = {1'b0, t_p} - {1'b0, r2_b};
   wire [W:0] 	t_d2 = {1'b0, r2_b} - {1'b0, t_p};
   wire [W:0] 	t_s = {1'b0, t_p} + {1'b0, r2_b};
   /* P - B negative: the magnitude is B - P, with B's sign */
   wire 	t_neg = t_sub & t_d1[W];
   wire [W-1:0] t_mag = ~t_sub ? t_s[W-1:0] : t_neg ? t_d2[W-1:0] : t_d1[W-1:0];

   logic [W-1:0] r3_mag;
   logic 	 r3_sign, r3_sub, r3_pinf, r3_binf, r3_ps, r3_bs, r3_sgl;
   logic signed [EB-1:0] r3_e0;
   logic [1:0] 	 r3_rm;
   always_ff@(posedge clk)
     begin
	r3_mag <= t_mag;
	r3_sign <= t_neg ? r2_bs : r2_ps;
	r3_sub <= t_sub;
	r3_e0 <= r2_e0;
	r3_pinf <= r2_pinf;
	r3_binf <= r2_binf;
	r3_ps <= r2_ps;
	r3_bs <= r2_bs;
	r3_sgl <= r2_sgl;
	r3_rm <= r2_rm;
     end // always_ff

   // ================= S4: leading-zero count + normalize =================
   wire [8:0] 	t_lz;
   count_leading_zeros #(.LG_N(8)) clz_m(.in({r3_mag, 93'd0}), .y(t_lz));
   wire [7:0] 	t_lz8 = (t_lz > 9'd162) ? 8'd162 : t_lz[7:0];
   wire 	t_zero = (r3_mag == {W{1'b0}});
   /* the exact result is 1.f * 2^e, the leading 1 at window bit 162 - lz */
   wire signed [EB-1:0] t_e = r3_e0 + 14'sd162 - $signed({6'd0, t_lz8});
   /* an exact zero: like-signed operands keep the sign, otherwise +0 except
    * rounding toward -inf (fmul's "addend" carries the product's sign) */
   wire 	t_zsign = r3_sub ? (r3_rm == 2'd3) : r3_ps;

   logic [W-1:0] r4_norm;
   logic signed [EB-1:0] r4_e;
   logic 	 r4_sign, r4_zero, r4_inf, r4_sgl;
   logic [1:0] 	 r4_rm;
   always_ff@(posedge clk)
     begin
	r4_norm <= r3_mag << t_lz8;
	r4_e <= t_e;
	r4_inf <= r3_pinf | r3_binf;
	r4_zero <= t_zero;
	r4_sign <= (r3_pinf | r3_binf) ? (r3_pinf ? r3_ps : r3_bs) : t_zero ? t_zsign : r3_sign;
	r4_sgl <= r3_sgl;
	r4_rm <= r3_rm;
     end // always_ff

   // ================= S5: round + pack =================
   wire signed [EB-1:0] t_emin = r4_sgl ? -14'sd126 : -14'sd1022;
   wire signed [EB-1:0] t_emax = r4_sgl ? 14'sd127 : 14'sd1023;
   wire 	t_tiny = (r4_e < t_emin);
   /* the result LSB in the window: 162 - (p - 1), or further down for a tiny
    * result (fixed weight 2^(emin-p+1)); past bit 164 every bit is below the
    * guard, and the clamped position gives the same guard (0) and sticky (1) */
   wire signed [EB-1:0] t_lsb0 = r4_sgl ? 14'sd139 : 14'sd110;
   wire signed [EB-1:0] t_lsb_s = t_tiny ? (t_lsb0 + t_emin - r4_e) : t_lsb0;
   wire [7:0] 	t_lsb = (t_lsb_s > 14'sd164) ? 8'd164 : t_lsb_s[7:0];
   wire [W+1:0] t_n = {2'b00, r4_norm};
   wire [W+1:0] t_half = {{(W+1){1'b0}}, 1'b1} << (t_lsb - 8'd1);
   wire [W+1:0] t_below = t_half | (t_half - {{(W+1){1'b0}}, 1'b1});
   wire 	t_g = |(t_n & t_half);
   wire 	t_st = |(t_n & t_below & ~t_half);
   wire [W+1:0] t_qw = t_n >> t_lsb;
   wire [53:0] 	t_q0 = {1'b0, t_qw[52:0]};
   wire 	t_inexact = t_g | t_st;
   wire 	t_rup =
		(r4_rm == 2'd0) ? (t_g & (t_st | t_q0[0])) :
		(r4_rm == 2'd1) ? 1'b0 :
		(r4_rm == 2'd2) ? (~r4_sign & t_inexact) :
		                  ( r4_sign & t_inexact);
   wire [53:0] 	t_q = t_q0 + {53'd0, t_rup};
   /* the significand overflowed to 2^p: one more exponent (normal results) */
   wire 	t_carry = r4_sgl ? t_q[24] : t_q[53];
   wire signed [EB-1:0] t_ef = r4_e + {{(EB-1){1'b0}}, t_carry};
   wire 	t_ovf = ~r4_inf & ~r4_zero & ~t_tiny & (t_ef > t_emax);
   wire 	t_ovf_inf =
		(r4_rm == 2'd0) ? 1'b1 :
		(r4_rm == 2'd1) ? 1'b0 :
		(r4_rm == 2'd2) ? ~r4_sign :
		                   r4_sign;
   wire [10:0] 	t_bexp = 11'(t_ef + 14'sd1023);
   /* normal: the fraction below the leading 1 (shifted down a bit on a carry) */
   wire [51:0] 	t_dfrac = t_carry ? t_q[52:1] : t_q[51:0];
   wire [22:0] 	t_sfrac = t_carry ? t_q[23:1] : t_q[22:0];
   /* tiny double: q < 2^52 is the denormal fraction; q = 2^52 is the smallest
    * normal, exponent field 1 -- the bit lands there by itself */
   wire [62:0] 	t_dtiny = {10'd0, t_q[52:0]};
   /* tiny single: q * 2^-149, q <= 2^23, as a normal double */
   wire [5:0] 	t_lzq;
   count_leading_zeros #(.LG_N(5)) clz_q(.in({t_q[23:0], 8'd0}), .y(t_lzq));
   wire [23:0] 	t_qn = t_q[23:0] << t_lzq[4:0];
   wire [62:0] 	t_stiny = (t_q[23:0] == 24'd0) ? 63'd0 :
		{11'd897 - {6'd0, t_lzq[4:0]}, t_qn[22:0], 29'd0};
   wire [62:0] 	t_max = r4_sgl ? {11'd1150, 23'h7fffff, 29'd0} : {11'h7fe, 52'hfffffffffffff};
   wire [62:0] 	t_mag_y =
		r4_inf ? {11'h7ff, 52'd0} :
		r4_zero ? 63'd0 :
		t_ovf ? (t_ovf_inf ? {11'h7ff, 52'd0} : t_max) :
		t_tiny ? (r4_sgl ? t_stiny : t_dtiny) :
		r4_sgl ? {t_bexp, t_sfrac, 29'd0} : {t_bexp, t_dfrac};
   wire 	t_arith = ~r4_inf & ~r4_zero;
   wire 	t_x = t_arith & (t_inexact | t_ovf);
   wire 	t_u = t_arith & t_tiny & t_inexact;

   logic [63:0] r5_y;
   logic [4:0] 	r5_fflags;
   logic 	r5_fr;
   always_ff@(posedge clk)
     begin
	r5_y <= {r4_sign, t_mag_y};
	r5_fflags <= {2'b00, t_ovf, t_u, t_x};
	r5_fr <= t_arith & (t_ovf ? t_ovf_inf : t_rup);
     end // always_ff

   assign y = r5_y;
   assign fflags = r5_fflags;
   assign fr = r5_fr;
   assign denorm = 1'b0;

endmodule // fpu_fma
