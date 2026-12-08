`include "machine.vh"

/* somerset: 32-bit PowerPC branch predecode, computed as a line fills the L1I.
 * The codes keep the meanings l1i.sv's fetch steering uses, with no delay
 * slots anywhere:
 *   0  not a control transfer, or one the front end does not steer (absolute
 *      targets, conditional bclr/bcctr): fetch runs on sequentially and a taken
 *      one restarts from exec
 *   1  conditional bc (relative): the PHT predicts it
 *   2  bdnz / bdz (relative bc that tests only CTR): l1i.sv predicts it from
 *      its speculative CTR when that is known, else as 1
 *   4  bcctr, always: indirect, target from the BTB / ITT
 *   5  bl: direct, target pc + LI, pushes the return stack
 *   6  bcctrl / bclrl, always: an indirect call
 *   7  blr (bclr always, no link): target from the return stack
 *  10  b, or bc / bcl always (relative): taken, no return-stack push
 * The direct targets are relative to the branch's own pc (l1i.sv t_simm). */
module predecode(insn_, pd);
   input logic [31:0] insn_;
   output logic [3:0] pd;

   logic [31:0]       insn;

   wire [5:0]	      opcd = insn[31:26];
   wire [4:0]	      bo = insn[25:21];
   wire [9:0]	      xo = insn[10:1];
   wire		      aa = insn[1];
   wire		      lk = insn[0];
   /* BO = 1z1zz: neither the CR nor CTR is tested */
   wire		      w_always = bo[4] & bo[2];

   always_comb
     begin
	pd = 4'd0;
	insn = bswap32(insn_);
	if((opcd == 6'd18) && !aa)
	  begin
	     pd = lk ? 4'd5 : 4'd10;
	  end
	else if((opcd == 6'd16) && !aa)
	  begin
	     pd = w_always ? 4'd10 : (bo[4] & !bo[2]) ? 4'd2 : 4'd1;
	  end
	else if((opcd == 6'd19) && w_always)
	  begin
	     if(xo == 10'd16)
	       begin
		  pd = lk ? 4'd6 : 4'd7;
	       end
	     else if(xo == 10'd528)
	       begin
		  pd = lk ? 4'd6 : 4'd4;
	       end
	  end
     end // always_comb
endmodule // predecode
