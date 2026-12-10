/* fpls.S: FP loads and stores and the sign moves.  lfs widens every class of
 * single (zero, denormals of each leading-zero count, normals, inf, QNaN,
 * SNaN) to a double; stfs narrows doubles in single range, below it (the
 * truncating denormalization, exponents 874..896), tinier, and out of range;
 * stfiwx stores the low word; every D-form, X-form and update form; fmr fneg
 * fabs fnabs.  Bare metal, ends with sc; the checker compares every GPR and
 * FPR at each retire and the memory at the halt. */
	.text
	.globl _start
_start:
	lis 13, sgl@ha
	addi 13, 13, sgl@l
	lis 14, dbl@ha
	addi 14, 14, dbl@l
	lis 11, out@ha
	addi 11, 11, out@l

	/* lfs of each single, stfd of the double, stfs of it back */
	li 9, 0
	li 10, 0
	li 20, 32
	mtctr 20
1:	lfsx 1, 13, 9
	stfdx 1, 11, 10
	addi 10, 10, 8
	stfsx 1, 11, 10
	addi 10, 10, 8
	addi 9, 9, 4
	bdnz 1b

	/* stfs / stfiwx of each double */
	li 9, 0
	li 20, 24
	mtctr 20
2:	lfdx 2, 14, 9
	stfsx 2, 11, 10
	addi 10, 10, 4
	stfiwx 2, 11, 10
	addi 10, 10, 4
	addi 9, 9, 8
	bdnz 2b

	/* the D-forms and update forms */
	lfs 3, 4(13)
	lfd 4, 8(14)
	addi 15, 13, 8
	lfsu 5, 4(15)
	addi 16, 14, 8
	lfdu 6, 8(16)
	li 17, 12
	lfsux 7, 15, 17
	li 17, 16
	lfdux 8, 16, 17
	addi 18, 11, 1024
	stfs 3, 0(18)
	stfd 4, 8(18)
	stfsu 5, 16(18)
	stfdu 6, 8(18)
	li 17, 16
	stfsux 7, 18, 17
	stfdux 8, 18, 17

	/* sign moves over every double */
	li 9, 0
	addi 18, 11, 1280
	li 20, 24
	mtctr 20
3:	lfdx 2, 14, 9
	fmr 20, 2
	fneg 21, 2
	fabs 22, 2
	fnabs 23, 2
	stfd 20, 0(18)
	stfd 21, 8(18)
	stfd 22, 16(18)
	stfd 23, 24(18)
	addi 18, 18, 32
	addi 9, 9, 8
	bdnz 3b

	/* every FPR, loaded and moved */
	li 9, 0
	lfd 0, 0(14)
	lfd 31, 16(14)
	fmr 30, 31
	fneg 29, 30
	fabs 28, 29
	fnabs 27, 0
	sc

	.data
	.balign 16
sgl:	.long 0x00000000, 0x80000000, 0x00000001, 0x80000003
	.long 0x00000007, 0x000000f0, 0x00001234, 0x00400000
	.long 0x007fffff, 0x807ffffe, 0x00800000, 0x80800001
	.long 0x3f800000, 0xbf800000, 0x40490fdb, 0x7f7fffff
	.long 0xff7fffff, 0x7f800000, 0xff800000, 0x7fc00000
	.long 0xffc00001, 0x7f800001, 0xff812345, 0x7fbfffff
	.long 0x00200000, 0x00100000, 0x00080000, 0x00000400
	.long 0x00000020, 0x00000002, 0x80000100, 0x00020000
dbl:	.quad 0x0000000000000000, 0x8000000000000000, 0x3ff0000000000000, 0xbff0000000000001
	.quad 0x3810000000000000, 0x380fffffffffffff, 0x3800000000000000, 0xb7f0000010000000
	.quad 0x36a0000000000000, 0x3690000000000000, 0x369fffffffffffff, 0x0000000000000001
	.quad 0x800fffffffffffff, 0x47efffffe0000000, 0x47f0000000000000, 0x7fefffffffffffff
	.quad 0x7ff0000000000000, 0xfff0000000000000, 0x7ff8000000000123, 0x7ff0000000000789
	.quad 0xfff4000000000abc, 0x3fd5555555555555, 0x37a0000000000000, 0x37c5555555555555
	.balign 16
out:	.space 2048
