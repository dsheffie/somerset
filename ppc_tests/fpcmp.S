/* fpcmp.S: fcmpu and fcmpo over every pair of a set of doubles (signed zeros,
 * normals, infinities, a QNaN and an SNaN) into each CR field, branches on the
 * result, CR-logical readers of the results, back-to-back compares into one
 * field, and fcmpo's VXVC with VE clear and set.  Bare metal, ends with sc;
 * the checker compares the CR fields and the FPSCR at each retire. */
	.text
	.globl _start
_start:
	li 31, 0
	li 30, 0
	bl pairs
	/* VE = 1: fcmpo of an SNaN is VXSNAN only */
	mtfsb1 24
	bl pairs
	mtfsb0 24
	sc

pairs:
	lis 13, dbl@ha
	addi 13, 13, dbl@l
	li 20, dbl_end - dbl
	li 9, 0
1:	lfdx 1, 13, 9
	li 10, 0
2:	lfdx 2, 13, 10
	fcmpu 7, 1, 2
	blt 7, 3f
	addi 31, 31, 1
3:	fcmpo 3, 1, 2
	bun 3, 4f
	bgt 3, 4f
	addi 30, 30, 1
4:	fcmpu 0, 2, 1
	mfcr 21
	add 31, 31, 21
	fcmpo 5, 1, 1
	mffs 3
	/* CR-logical readers of fcmp results (ALU wakeup), and the same field
	 * renamed back to back */
	fcmpu 6, 1, 2
	crxor 26, 24, 25
	fcmpu 6, 2, 1
	cror 27, 24, 25
	crand 0, 26, 27
	fcmpo 1, 2, 2
	crnor 4, 5, 6
	fcmpu 2, 1, 2
	fcmpu 2, 2, 1
	bgt 2, 5f
	addi 30, 30, 2
5:	mfcr 22
	add 31, 31, 22
	addi 10, 10, 8
	cmpw 10, 20
	blt 2b
	addi 9, 9, 8
	cmpw 9, 20
	blt 1b
	blr

	.data
	.balign 16
dbl:	.quad 0x0000000000000000, 0x8000000000000000, 0x3ff0000000000000, 0xbff8000000000000
	.quad 0x4008000000000000, 0x400921fb54442d18, 0x3fb999999999999a, 0x4202a05f20000000
	.quad 0xbf7cac083126e979, 0x6974e718d7d7625a, 0xab2bff2ee48e0530, 0x7ff0000000000000
	.quad 0xfff0000000000000, 0x7ff8000000000123, 0xfff4000000000abc, 0x3ff0000000000001
	.quad 0xbff0000000000000, 0x7fefffffffffffff
dbl_end:
