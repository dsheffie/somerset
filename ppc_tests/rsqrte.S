/* rsqrte.S: frsqrte.  The specials (signed zeros, infinities, negatives, a QNaN
 * and an SNaN) one by one, then a sweep of positive normals from 1e-300 up by a
 * factor of 1.37 to past 1e300 (every exponent parity and table bin many times),
 * then the record form.  The estimate is the RTL's table (fp_ppc.vh ppc_rsqrte,
 * fp_iss.cc rsqrte_est); the checker compares the FPRs, CR fields and the FPSCR
 * at each retire.  Bare metal, ends with sc. */
	.text
	.globl _start

	.macro FRSQRTE frt, frb, rc=0
	.long (63 << 26) | (\frt << 21) | (\frb << 11) | (26 << 1) | \rc
	.endm

_start:
	lis 13, spec@ha
	addi 13, 13, spec@l
	li 9, 0
1:	lfdx 1, 13, 9
	FRSQRTE 2, 1
	mffs 3
	addi 9, 9, 8
	cmpwi 9, (spec_end - spec)
	blt 1b

	/* the sweep */
	lis 13, sweep@ha
	addi 13, 13, sweep@l
	lfd 1, 0(13)	/* 1e-300 */
	lfd 4, 8(13)	/* 1.37 */
	li 9, 4400
	mtctr 9
2:	FRSQRTE 2, 1
	fmul 5, 2, 2
	fmul 5, 5, 1	/* ~1 when the estimate is close */
	fmul 1, 1, 4
	bdnz 2b

	/* the record form: CR1 from the FPSCR */
	lfd 1, 0(13)
	FRSQRTE 6, 1, 1
	mfcr 20
	lfd 1, 16(13)	/* -0 */
	FRSQRTE 7, 1, 1
	mfcr 21
	mffs 8
	sc

	.data
	.balign 16
spec:
	.quad 0x0000000000000000, 0x8000000000000000, 0x7ff0000000000000, 0xfff0000000000000
	.quad 0xbff0000000000000, 0x7ff8000000000123, 0xfff4000000000abc, 0x3ff0000000000000
	.quad 0x4000000000000000, 0x3fefffffffffffff, 0x7fefffffffffffff, 0x0010000000000000
spec_end:
sweep:
	.double 1e-300, 1.37
	.quad 0x8000000000000000
