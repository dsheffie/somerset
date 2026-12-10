/* fpscr.S: the FPSCR moves.  mtfsb1 / mtfsb0 of every bit (FX on an exception
 * bit 0 -> 1, VX and FEX summaries, bits 1, 2 and 20 untouchable), mtfsfi of
 * every field and value pattern, mtfsf with assorted FM masks, mcrfs of every
 * field (its exception bits clear), mffs, and the record forms (CR1 = FPSCR[0:3]:
 * mffs. mtfsf. mtfsfi. mtfsb0. mtfsb1. fmr. fneg.).  Bare metal, ends with sc;
 * the checker compares the GPRs, FPRs, CR fields and the FPSCR at each retire. */
	.text
	.globl _start

	/* LLVM has no record forms of the FPSCR moves: words */
	.macro MTFSB1R bt
	.long (63 << 26) | (\bt << 21) | (38 << 1) | 1
	.endm
	.macro MTFSB0R bt
	.long (63 << 26) | (\bt << 21) | (70 << 1) | 1
	.endm
	.macro MTFSFIR bf, u
	.long (63 << 26) | (\bf << 23) | (\u << 12) | (134 << 1) | 1
	.endm
	.macro MTFSFR fm, frb
	.long (63 << 26) | (\fm << 17) | (\frb << 11) | (711 << 1) | 1
	.endm
	.macro MFFSR frt
	.long (63 << 26) | (\frt << 21) | (583 << 1) | 1
	.endm
	.macro MCRFS bf, bfa
	.long (63 << 26) | (\bf << 23) | (\bfa << 18) | (64 << 1)
	.endm
_start:
	lis 13, vals@ha
	addi 13, 13, vals@l
	lis 11, out@ha
	addi 11, 11, out@l

	/* every bit set, then every bit cleared, mffs after each */
	.irp b, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
	mtfsb1 \b
	mffs 1
	stfd 1, 0(11)
	addi 11, 11, 8
	.endr
	.irp b, 31,30,29,28,27,26,25,24,23,22,21,20,19,18,17,16,15,14,13,12,11,10,9,8,7,6,5,4,3,2,1,0
	mtfsb0 \b
	mffs 2
	stfd 2, 0(11)
	addi 11, 11, 8
	.endr

	/* the enables with their exceptions: FEX */
	.irp b, 24, 3, 25, 4, 26, 5, 27, 6, 28, 7
	mtfsb1 \b
	mffs 3
	stfd 3, 0(11)
	addi 11, 11, 8
	.endr
	/* clear it all, then set an exception bit already set (no new FX) */
	mtfsfi 0, 0
	mtfsfi 1, 0
	mtfsfi 2, 0
	mtfsfi 3, 0
	mtfsfi 4, 0
	mtfsfi 5, 0
	mtfsfi 6, 0
	mtfsfi 7, 0
	mtfsb1 6
	mtfsb0 0
	mtfsb1 6
	mffs 4

	/* mtfsfi of every field, values 0, 5, 10, 15 */
	.irp f, 0,1,2,3,4,5,6,7
	.irp u, 15, 5, 10, 0
	mtfsfi \f, \u
	mffs 5
	stfd 5, 0(11)
	addi 11, 11, 8
	.endr
	.endr

	/* mtfsf with assorted masks from assorted values */
	lfd 6, 0(13)
	lfd 7, 8(13)
	lfd 8, 16(13)
	lfd 9, 24(13)
	.irp fm, 0xff, 0x80, 0x01, 0x55, 0xaa, 0x0f, 0xf0, 0x00, 0x7e, 0x81
	mtfsf \fm, 6
	mffs 10
	stfd 10, 0(11)
	mtfsf \fm, 7
	mffs 10
	stfd 10, 8(11)
	mtfsf \fm, 8
	mffs 10
	stfd 10, 16(11)
	mtfsf \fm, 9
	mffs 10
	stfd 10, 24(11)
	addi 11, 11, 32
	.endr

	/* mcrfs of every field, from a busy FPSCR each time */
	.irp f, 0,1,2,3,4,5,6,7
	mtfsf 0xff, 6
	mcrfs \f, \f
	mffs 11
	stfd 11, 0(11)
	mfcr 20
	stw 20, 8(11)
	addi 11, 11, 16
	.endr
	mtfsf 0xff, 8
	mcrfs 7, 0
	mcrfs 0, 3
	mcrfs 5, 5
	mfcr 21

	/* the record forms */
	mtfsf 0xff, 6
	MFFSR 12
	mfcr 22
	MTFSB0R 3
	mfcr 23
	MTFSB1R 4
	mfcr 24
	MTFSFIR 0, 9
	mfcr 25
	MTFSFR 0xff, 7
	mfcr 26
	MTFSFR 0xff, 9
	mfcr 27
	fmr. 13, 6
	mfcr 28
	fneg. 14, 7
	mfcr 29
	mtfsf 0xff, 6
	fabs. 15, 8
	fnabs. 16, 9
	mfcr 30
	sc

	.data
	.balign 16
vals:	.quad 0xfff80000fffff8ff, 0x0000000012345678, 0x7ff80000a5a5a5a5, 0x3ff000005a5a0003
	.balign 16
out:	.space 4096
