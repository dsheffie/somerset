`include "uop.vh"

/* somerset's pipelined FP arithmetic: fadd, fsub, fmul and the four
 * multiply-adds, all through one fused multiply-add (fpu_fma.sv), one latency
 * (FPU_LAT), one op per cycle, as the 604.  Divide, square root and fres are on
 * uni_divider; converts, moves, fsel, fcmp and the FPSCR ops are single-cycle in
 * exec.sv.  NaN operands and invalid operations are decided before the unit
 * (fp_ppc.vh ppc_fp_pre); exec ignores y for those.
 *
 * The ports are the old SPARC/MIPS fpu's; the compare (cmp_val, fcr_*) is not
 * used by PowerPC (fcmp is single-cycle) and stays tied off. */
module fpu(clk,
	   reset,
	   pc,
	   opcode,
	   start,
	   src_a,
	   src_b,
	   src_c,
	   src_fcr,
	   rm,
	   ns,
	   sgl,
	   rob_ptr_in,
	   dst_ptr_in,
	   fcr_ptr_in,
	   fcr_sel,
	   cmp_cond,
	   val,
	   cmp_val,
	   y,
	   fflags,
	   fr,
	   denorm,
	   rob_ptr_out,
	   dst_ptr_out,
	   fcr_ptr_out
	   );

   parameter LG_PRF_WIDTH = 4;
   parameter LG_ROB_WIDTH = 4;
   parameter LG_FCR_WIDTH = 4;
   parameter FPU_LAT = 5;

   input logic clk;
   input logic reset;
   input logic [63:0] pc;
   input opcode_t opcode;
   input logic start;

   input logic [63:0] src_a;       /* frA */
   input logic [63:0] src_b;       /* frB of fadd/fsub; frC of fmul and the multiply-adds */
   input logic [63:0] src_c;       /* frB of the multiply-adds */
   input logic [7:0]  src_fcr;
   input logic [1:0]  rm;          /* FPSCR[RN] */
   input logic 	      ns;          /* unused: no flush to zero (NI is not implemented) */
   input logic 	      sgl;         /* round to single */

   input logic [LG_ROB_WIDTH-1:0] rob_ptr_in;
   input logic [LG_PRF_WIDTH-1:0] dst_ptr_in;
   input logic [LG_FCR_WIDTH-1:0] fcr_ptr_in;
   input logic [2:0] 		  fcr_sel;
   input logic [3:0] 		  cmp_cond;

   output logic 		  val;
   output logic 		  cmp_val;

   output logic [63:0] 		  y;
   output logic [4:0] 		  fflags;   /* {V,Z,O,U,I} of the emerging result */
   output logic 		  fr;       /* FPSCR[FR] of the emerging result */
   output logic 		  denorm;   /* always 0: denormals are in hardware */
   output logic [LG_ROB_WIDTH-1:0] rob_ptr_out;
   output logic [LG_PRF_WIDTH-1:0] dst_ptr_out;
   output logic [LG_FCR_WIDTH-1:0] fcr_ptr_out;

   logic [FPU_LAT-1:0] 		   r_val;
   logic [LG_PRF_WIDTH-1:0] 	   r_ptr[FPU_LAT-1:0];
   logic [LG_ROB_WIDTH-1:0] 	   r_rob[FPU_LAT-1:0];
   logic 			   r_neg[FPU_LAT-1:0];

   wire w_madd = (opcode == PF_MADD) || (opcode == PF_MSUB) || (opcode == PF_NMADD) ||
		 (opcode == PF_NMSUB);
   wire w_add = (opcode == PF_ADD) || (opcode == PF_SUB);
   /* frsp is frB * 1.0 rounded to single: the same value and flags, and the
    * fma's denormal rounding (a tiny single result, a denormal double operand) */
   wire w_frsp = (opcode == PF_FRSP);
   /* fpu_fma modes: 0 a*c+b, 1 a*1.0+b, 2 a*c */
   wire [1:0] w_mode = w_add ? 2'd1 : w_madd ? 2'd0 : 2'd2;
   wire       w_negb = (opcode == PF_SUB) || (opcode == PF_MSUB) || (opcode == PF_NMSUB);
   wire       w_neg = (opcode == PF_NMADD) || (opcode == PF_NMSUB);
   wire [63:0] w_y;

   fpu_fma fma0(.clk(clk),
		.a(src_a),
		.c(w_frsp ? 64'h3ff0000000000000 : src_b),
		.b(w_add ? src_b : src_c),
		.mode(w_mode),
		.negb(w_negb),
		.rm(rm),
		.sgl(sgl),
		.y(w_y),
		.denorm(denorm),
		.fflags(fflags),
		.fr(fr));

   /* fnmadd / fnmsub negate the rounded result (a NaN result is decided outside
    * the unit and never negated) */
   assign y = r_neg[0] ? {~w_y[63], w_y[62:0]} : w_y;
   assign val = r_val[0];
   assign cmp_val = 1'b0;
   assign dst_ptr_out = r_ptr[0];
   assign rob_ptr_out = r_rob[0];
   assign fcr_ptr_out = 'd0;

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_val <= 'd0;
	  end
	else
	  begin
	     r_val <= {start, r_val[FPU_LAT-1:1]};
	  end
     end // always_ff

   always_ff@(posedge clk)
     begin
	r_ptr[FPU_LAT-1] <= dst_ptr_in;
	r_rob[FPU_LAT-1] <= rob_ptr_in;
	r_neg[FPU_LAT-1] <= w_neg;
	for(integer i = (FPU_LAT-1); i > 0; i = i - 1)
	  begin
	     r_ptr[i-1] <= r_ptr[i];
	     r_rob[i-1] <= r_rob[i];
	     r_neg[i-1] <= r_neg[i];
	  end
     end // always_ff

endmodule // fpu
