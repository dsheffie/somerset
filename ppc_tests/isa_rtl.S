/* isa_rtl.S: isa.S's coverage that the first-cut RTL implements, bare metal;
 * the co-sim checker compares every GPR, CR field, CA, LR and CTR at each
 * retire, so no snapshots.  Not here yet: OE=1 forms, mfcr, multi-field
 * mtcrf / CR ops, mcrxr, load/store multiple and string, byte-reversed,
 * lwarx/stwcx., dcbz.  Ends with sc (error mode). */
	.text
	.globl _start
_start:
	lis 29, scratch@ha
	addi 29, 29, scratch@l
	/* 1: carry chain and record forms */
	lis 3, 0x7fff
	ori 3, 3, 0xffff
	li 4, 1
	add. 5, 3, 4
	addc 6, 3, 3
	adde 7, 6, 4
	subfc 8, 4, 3
	subfe 9, 3, 4
	addze 10, 9
	addme 11, 10
	subfze 12, 11
	subfme 13, 12
	addc. 14, 3, 4		/* cracked: CA + CR0 */
	adde. 15, 14, 4
	addic. 16, 3, 1
	subfic 17, 3, -1
	neg. 18, 3
	/* 3: divide and multiply-high */
	lis 3, 0x1234
	ori 3, 3, 0x5678
	li 4, -7
	divw 5, 3, 4
	divwu 6, 3, 4
	mulhw 7, 3, 4
	mulhwu 8, 3, 4
	mullw 9, 3, 4
	mulli 10, 3, -1234
	divw. 11, 4, 3
	mullw. 12, 3, 3
	li 13, 0
	divwu 14, 3, 13		/* x / 0: 0 here */
	lis 15, 0x8000
	li 16, -1
	divw 17, 15, 16		/* INT_MIN / -1: 0 here */
	/* 4: rotates and shifts */
	lis 3, 0xdead
	ori 3, 3, 0xbeef
	rlwinm 4, 3, 8, 4, 27
	rlwinm 5, 3, 31, 28, 3
	li 6, 13
	rlwnm 7, 3, 6, 0, 31
	lis 8, 0x1111
	ori 8, 8, 0x1111
	rlwimi 8, 3, 12, 8, 19
	li 9, 33
	slw 10, 3, 9
	srw 11, 3, 6
	sraw 12, 3, 6
	rlwinm. 13, 3, 0, 0, 0
	/* 5: algebraic shifts and CA */
	lis 3, 0x8000
	ori 3, 3, 1
	srawi 4, 3, 1
	srawi 6, 3, 0
	li 8, 40
	sraw 9, 3, 8
	srawi. 10, 3, 4		/* cracked */
	cntlzw. 11, 3
	extsb. 12, 3
	extsh 13, 3
	/* 6: logical */
	li 3, 0x0f0f
	lis 4, 0x00ff
	ori 4, 4, 0x00ff
	nand 5, 3, 4
	eqv 6, 3, 4
	orc 7, 3, 4
	andc. 8, 3, 4
	nor. 9, 3, 3
	andi. 10, 4, 0x8000
	andis. 11, 4, 0x00f0
	xor. 12, 3, 4
	/* 7: compares into several CR fields, one-field CR ops, mcrf, mtcrf */
	li 3, -5
	li 4, 5
	cmpw 1, 3, 4
	cmplw 2, 3, 4
	cmpwi 3, 3, -5
	cmplwi 4, 4, 9
	crand 4, 5, 6
	cror 9, 8, 10
	crxor 14, 14, 14
	crnor 19, 16, 17
	creqv 6, 4, 5
	crnand 10, 9, 11
	crandc 13, 12, 14
	crorc 18, 17, 16
	mcrf 7, 1
	mcrf 0, 4
	lis 6, 0xa5a5
	ori 6, 6, 0x5a5a
	mtcrf 0x04, 6
	/* 8: CTR loops and branch-to-register */
	li 3, 0
	li 4, 10
	mtctr 4
1:	addi 3, 3, 3
	bdnz 1b
	li 5, 0
	li 6, 1
	mtctr 6
2:	addi 5, 5, 1
	bdz 3f
	b 2b
3:	cmpwi 3, 0
	li 7, 0
	li 8, 4
	mtctr 8
4:	addi 7, 7, 1
	bdnzf 2, 4b
	bl 5f
5:	mflr 9
	lis 10, 6f@ha
	addi 10, 10, 6f@l
	mtctr 10
	bctrl
6:	mflr 11
	/* 9: update forms */
	mr 3, 29
	lis 4, 0x0102
	ori 4, 4, 0x0304
	stwu 4, 8(3)
	lbzu 5, 1(3)
	lhzu 6, -1(3)
	li 7, 4
	lwzux 8, 3, 7
	sthu 4, 2(3)
	lhau 9, 0(3)
	li 10, -6
	stbux 4, 3, 10
	lwz 11, 0(29)
	lwz 12, 8(29)
	sc

	.data
	.align 6
scratch: .skip 256
