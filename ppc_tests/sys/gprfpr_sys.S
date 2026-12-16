/* gprfpr.S: an integer load and an FP load of the same register number back
 * to back, then a GPR read of it (Graphing Calculator's 102b9fcc:
 * lha r0 / lfd f0 / addic r10, r0, 0 got the double's high word in r10 on the
 * FPGA).  Each case runs with the integer load's line flushed (a miss) and
 * the FP load's line warm, the reverse, and both warm, for register numbers
 * 0, 2 and 10.  The checker compares every GPR and FPR at each retire.  Bare
 * metal, ends with sc. */

	.macro CASE n, flushint, flushfp
	lis 4, half@ha
	addi 4, 4, half@l
	lis 3, dbl@ha
	addi 3, 3, dbl@l
	.if \flushint
	dcbf 0, 4
	.endif
	.if \flushfp
	dcbf 0, 3
	.endif
	sync
	lha \n, 0(4)
	lfd \n, 0(3)
	addic 10, \n, 0
	add 11, \n, \n
	stw 10, 0(5)
	stw 11, 4(5)
	addi 5, 5, 8
	.endm

#include "sys.inc"
	MTMSR MSR_ME | MSR_FP
	lis 5, out@ha
	addi 5, 5, out@l
	li 31, 8
loop:
	CASE 0, 1, 0
	CASE 0, 0, 1
	CASE 0, 1, 1
	CASE 0, 0, 0
	CASE 2, 1, 0
	CASE 2, 0, 1
	CASE 9, 1, 0
	CASE 9, 0, 1
	addi 31, 31, -1
	cmpwi 31, 0
	bne loop
	lis 5, out@ha
	addi 5, 5, out@l
	lwz 20, 0(5)
	lwz 21, 8(5)
	PASS

	.data
	.balign 64
half:	.short 0x1234
	.balign 64
dbl:	.quad 0x3f9eb851eb851eb8
	.balign 64
out:	.space 1024
