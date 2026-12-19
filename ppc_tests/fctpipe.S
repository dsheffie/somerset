/* fctpipe.S: the FP write-back port.  fctiw is two cycles in the single-cycle
 * path (fpu_f2i's stage register), the moves, fsel and fcmp one, the fma
 * FPU_LAT: every sequence of three of them back to back, independent and with
 * each op reading the one before, over operands that round, saturate and are
 * NaN.  Then fdiv and fctiw ends meeting at every distance.  Bare metal, ends
 * with sc; the checker compares the FPRs, CR and FPSCR at retire. */
	/* op K, destination, source */
	.macro OP k, d, s
	.if \k == 0
	fctiw \d, \s
	.elseif \k == 1
	fctiwz \d, \s
	.elseif \k == 2
	fmr \d, \s
	.elseif \k == 3
	fcmpu 1, \s, 2
	.elseif \k == 4
	fsel \d, \s, 1, 2
	.elseif \k == 5
	fadd \d, \s, 1
	.else
	fmadd \d, \s, 1, 2
	.endif
	.endm
	.macro SEQ a, b, c
	OP \a, 10, 1
	OP \b, 11, 2
	OP \c, 12, 3
	OP \a, 13, 3
	OP \b, 14, 13
	OP \c, 15, 14
	.endm

	.text
	.globl _start
_start:
	li 31, 0
	lis 13, val@ha
	addi 13, 13, val@l
loop:
	slwi 9, 31, 3
	add 9, 13, 9
	lfd 1, 0(9)
	lfd 2, 8(9)
	lfd 3, 16(9)
	lfd 14, 24(9)
	fmr 13, 14
	.irp a, 0, 1, 2, 3, 4, 5, 6
	.irp b, 0, 1, 2, 3, 4, 5, 6
	SEQ \a, \b, 0
	SEQ \a, \b, 1
	SEQ \a, \b, 2
	SEQ \a, \b, 3
	SEQ \a, \b, 4
	SEQ \a, \b, 5
	SEQ \a, \b, 6
	.endr
	.endr
	/* a divide finishing around a stream of converts */
	.irp n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
	lfd 4, 32(13)
	fdiv 5, 4, 4
	.rept \n
	nop
	.endr
	.rept 24
	fctiw 10, 1
	fmr 11, 2
	fctiwz 12, 3
	.endr
	fctiw 6, 5
	.endr
	addi 31, 31, 1
	cmpwi 31, 8
	blt loop
	sc

	.data
	.balign 16
val:
	.double 2.5, -3.5, 1e300, 0.49999999999999994, 7.0
	.quad 0x7ff8000000000000
	.double -2147483648.5, 2147483647.5, -0.5, 1.5, 4294967296.0, -1.0
