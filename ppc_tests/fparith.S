/* fparith.S: the FP arithmetic.  fadd fsub fmul fdiv fsqrt fsel over every pair
 * of a set of doubles (signed zeros, normals, a huge and a small value so some
 * products and quotients overflow, infinities, a QNaN and an SNaN); fadds fsubs
 * fmuls fdivs fres fsqrts over a set of singles; fctiw / fctiwz over halfway,
 * saturating and NaN cases; frsp over rounding, overflow and NaN cases.  All of
 * it in each rounding mode, then the record forms.  No operand or result is
 * tiny (the RTL halts on those for now).  Bare metal, ends with sc; the checker
 * compares the FPRs, CR fields and the FPSCR at each retire. */
	.text
	.globl _start

	/* the optional ops, as words */
	.macro FSQRT frt, frb, rc=0
	.long (63 << 26) | (\frt << 21) | (\frb << 11) | (22 << 1) | \rc
	.endm
	.macro FSQRTS frt, frb
	.long (59 << 26) | (\frt << 21) | (\frb << 11) | (22 << 1)
	.endm
	.macro FRES frt, frb, rc=0
	.long (59 << 26) | (\frt << 21) | (\frb << 11) | (24 << 1) | \rc
	.endm
	.macro FSEL frt, fra, frb, frc, rc=0
	.long (63 << 26) | (\frt << 21) | (\fra << 16) | (\frb << 11) | (\frc << 6) | (23 << 1) | \rc
	.endm

_start:
	li 31, 0
mloop:
	/* RN = r31 (field 7: XE NI RN) */
	lis 13, modes@ha
	addi 13, 13, modes@l
	slwi 9, 31, 3
	lfdx 0, 13, 9
	mtfsf 0x01, 0
	bl dpairs
	bl spairs
	bl ctiw
	bl frsps
	addi 31, 31, 1
	cmpwi 31, 4
	blt mloop

	/* the record forms (RN back to nearest) */
	mtfsfi 7, 0
	lis 13, dbl@ha
	addi 13, 13, dbl@l
	lfd 1, 40(13)	/* pi */
	lfd 2, 64(13)	/* -7e-3 */
	lfd 10, 0(13)	/* 0 */
	lfd 11, 72(13)	/* 1e200 */
	lfd 12, 112(13)	/* SNaN */
	fadd. 3, 1, 2
	mfcr 20
	fmuls. 4, 1, 2
	mfcr 21
	fdiv. 5, 1, 10
	mfcr 22
	fmul. 6, 11, 11
	mfcr 23
	fsub. 7, 12, 1
	mfcr 24
	FSQRT 8, 2, 1
	mfcr 25
	frsp. 9, 11
	mfcr 26
	fctiw. 14, 11
	mfcr 27
	FSEL 15, 2, 1, 11, 1
	mfcr 28
	FRES 16, 10, 1
	mfcr 29
	fdivs. 17, 1, 2
	mfcr 30
	sc

	/* the double ops over every pair */
dpairs:
	lis 13, dbl@ha
	addi 13, 13, dbl@l
	li 20, dbl_end - dbl
	li 9, 0
1:	lfdx 1, 13, 9
	li 10, 0
2:	lfdx 2, 13, 10
	fadd 3, 1, 2
	fsub 4, 1, 2
	fmul 5, 1, 2
	fdiv 6, 1, 2
	FSEL 8, 1, 2, 5
	addi 10, 10, 8
	cmpw 10, 20
	blt 2b
	FSQRT 7, 1
	addi 9, 9, 8
	cmpw 9, 20
	blt 1b
	blr

	/* the single ops over every pair */
spairs:
	lis 13, sgl@ha
	addi 13, 13, sgl@l
	li 20, sgl_end - sgl
	li 9, 0
1:	lfdx 1, 13, 9
	li 10, 0
2:	lfdx 2, 13, 10
	fadds 3, 1, 2
	fsubs 4, 1, 2
	fmuls 5, 1, 2
	fdivs 6, 1, 2
	addi 10, 10, 8
	cmpw 10, 20
	blt 2b
	FRES 7, 1
	FSQRTS 8, 1
	addi 9, 9, 8
	cmpw 9, 20
	blt 1b
	blr

ctiw:
	lis 13, cti@ha
	addi 13, 13, cti@l
	li 20, cti_end - cti
	li 9, 0
1:	lfdx 1, 13, 9
	fctiw 3, 1
	fctiwz 4, 1
	addi 9, 9, 8
	cmpw 9, 20
	blt 1b
	blr

frsps:
	lis 13, rsp@ha
	addi 13, 13, rsp@l
	li 20, rsp_end - rsp
	li 9, 0
1:	lfdx 1, 13, 9
	frsp 3, 1
	addi 9, 9, 8
	cmpw 9, 20
	blt 1b
	blr

	.data
	.balign 16
modes:	.quad 0, 1, 2, 3
dbl:
	.quad 0x0000000000000000, 0x8000000000000000, 0x3ff0000000000000, 0xbff8000000000000
	.quad 0x4008000000000000, 0x400921fb54442d18, 0x3fb999999999999a, 0x4202a05f20000000
	.quad 0xbf7cac083126e979, 0x6974e718d7d7625a, 0xab2bff2ee48e0530, 0x7ff0000000000000
	.quad 0xfff0000000000000, 0x7ff8000000000123, 0xfff4000000000abc
dbl_end:
sgl:
	.quad 0x0000000000000000, 0x8000000000000000, 0x3ff0000000000000, 0xbff8000000000000
	.quad 0x4008000000000000, 0x3fb99999a0000000, 0x40f86a0000000000, 0xbf30624de0000000
	.quad 0x46293e5940000000, 0x7ff0000000000000, 0xfff0000000000000, 0x7ff800000000abcd
	.quad 0x7ff4000012345678
sgl_end:
cti:
	.quad 0x0000000000000000, 0x8000000000000000, 0x3ff8000000000000, 0x4004000000000000
	.quad 0xc004000000000000, 0xbff8000000000000, 0x3fdf5c28f5c28f5c, 0x41dfffffffd9999a
	.quad 0x41dfffffffe66666, 0xc1e00000000ccccd, 0xc1e0000000133333, 0x41e65a0bc0000000
	.quad 0xc1e65a0bc0000000, 0x6974e718d7d7625a, 0x7ff0000000000000, 0xfff0000000000000
	.quad 0x3ee4f8b588e368f1, 0xbfe6666666666666, 0x7ff8000000000123, 0xfff4000000000abc
cti_end:
rsp:
	.quad 0x0000000000000000, 0x8000000000000000, 0x400921fb54442d18, 0xbf7cac083126e979
	.quad 0x3fb999999999999a, 0x6974e718d7d7625a, 0xe974e718d7d7625a, 0x4202a05f20000000
	.quad 0x47effffff0000000, 0x3ff0000010000000, 0x3ff0000018000000, 0xbff0000030000000
	.quad 0x7ff0000000000000, 0x47efffffefffffff, 0xc7efffffefffffff, 0x7ff800000000abcd
	.quad 0x7ff4000012345678
rsp_end:
