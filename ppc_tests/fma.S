/* fma.S: the multiply-adds (fmadd fmsub fnmadd fnmsub, double and single) and
 * fadd / fmul, all through fpu_fma.sv, over every triple of a set of doubles:
 * signed zeros, normals, pi and -pi (exact cancellation), denormals, the
 * smallest normal, a huge value (overflow), infinities (inf * 0, inf - inf), a
 * QNaN and an SNaN.  Denormal operands and tiny results are in hardware now, so
 * they are in the set.  Each rounding mode, then the record forms.  Bare
 * metal, ends with sc; the checker compares the FPRs, CR and FPSCR at retire. */
	.text
	.globl _start
_start:
	li 31, 0
mloop:
	/* RN = r31 (field 7: XE NI RN) */
	lis 13, modes@ha
	addi 13, 13, modes@l
	slwi 9, 31, 3
	lfdx 0, 13, 9
	mtfsf 0x01, 0
	bl triples
	addi 31, 31, 1
	cmpwi 31, 4
	blt mloop

	/* the record forms (RN back to nearest) */
	mtfsfi 7, 0
	lis 13, val@ha
	addi 13, 13, val@l
	lfd 1, 32(13)	/* pi */
	lfd 2, 40(13)	/* -pi */
	lfd 3, 16(13)	/* 1.0 */
	lfd 4, 64(13)	/* 1e200 */
	lfd 5, 48(13)	/* a denormal */
	fmadd. 10, 1, 3, 2
	mfcr 20
	fmsubs. 11, 1, 1, 3
	mfcr 21
	fnmadd. 12, 4, 4, 1
	mfcr 22
	fnmsubs. 13, 5, 3, 5
	mfcr 23
	sc

	/* frD = frA * frC +- frB over every (frA, frC, frB) */
triples:
	lis 13, val@ha
	addi 13, 13, val@l
	li 20, val_end - val
	li 9, 0
1:	lfdx 1, 13, 9
	li 10, 0
2:	lfdx 2, 13, 10
	fadd 14, 1, 2
	fmul 15, 1, 2
	li 11, 0
3:	lfdx 3, 13, 11
	fmadd 4, 1, 2, 3
	fmsub 5, 1, 2, 3
	fnmadd 6, 1, 2, 3
	fnmsub 7, 1, 2, 3
	fmadds 8, 1, 2, 3
	fmsubs 9, 1, 2, 3
	fnmadds 12, 1, 2, 3
	fnmsubs 16, 1, 2, 3
	addi 11, 11, 8
	cmpw 11, 20
	blt 3b
	addi 10, 10, 8
	cmpw 10, 20
	blt 2b
	addi 9, 9, 8
	cmpw 9, 20
	blt 1b
	blr

	.data
	.balign 16
modes:	.quad 0, 1, 2, 3
val:
	.quad 0x0000000000000000, 0x8000000000000000, 0x3ff0000000000000, 0xbff8000000000000
	.quad 0x400921fb54442d18, 0xc00921fb54442d18, 0x0000000000000003, 0x800fffffffffffff
	.quad 0x6974e718d7d7625a, 0x0010000000000000, 0x3810000000000000, 0x3fb999999999999a
	.quad 0x7ff0000000000000, 0xfff0000000000000, 0x7ff8000000000123, 0xfff4000000000abc
val_end:
