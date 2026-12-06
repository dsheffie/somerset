/* isa.S: the UISA instructions compilers rarely emit.  Each block ends with
 * SNAP, which appends r3-r12, CR, XER, CTR, LR-relative to the out buffer;
 * isa_main.c prints the buffer.  Run under ppc_iss --user and qemu-ppc. */
	.section .text
	.globl isa_run
#define SNAP bl snap
/* snap: append r3..r12, CR, XER, CTR to (r31), advance r31; clobbers r0, LR saved in r30 */
snap:
	mflr 30
	stw 3, 0(31)
	stw 4, 4(31)
	stw 5, 8(31)
	stw 6, 12(31)
	stw 7, 16(31)
	stw 8, 20(31)
	stw 9, 24(31)
	stw 10, 28(31)
	stw 11, 32(31)
	stw 12, 36(31)
	mfcr 0
	stw 0, 40(31)
	mfxer 0
	stw 0, 44(31)
	mfctr 0
	stw 0, 48(31)
	addi 31, 31, 52
	mtlr 30
	blr

isa_run:		/* r3 = out buffer, r4 = scratch buffer (256 bytes) */
	mflr 0
	stw 0, 4(1)
	stwu 1, -96(1)
	stmw 14, 8(1)
	mr 31, 3
	mr 29, 4

	/* 1: carry chain, OE/record forms */
	li 0, 0
	mtxer 0
	lis 3, 0x7fff
	ori 3, 3, 0xffff
	li 4, 1
	addo. 5, 3, 4		/* overflow: OV, SO, CR0 LT|SO */
	addc 6, 3, 3
	adde 7, 6, 4
	subfc 8, 4, 3
	subfe 9, 3, 4
	addze 10, 9
	addme 11, 10
	subfze 12, 11
	SNAP

	/* 2: SO is sticky across a non-overflowing addo., mcrxr clears it */
	li 3, 5
	li 4, 7
	addo. 5, 3, 4
	.long 0x7d800400	/* mcrxr 3 (no LLVM mnemonic) */
	addo. 6, 3, 4
	nego 7, 3
	lis 8, 0x8000
	nego. 9, 8		/* overflow */
	mullwo. 10, 8, 4	/* overflow */
	li 11, -3
	divwo 12, 11, 4		/* no overflow: OV cleared, SO stays */
	SNAP

	/* 3: divide and multiply-high */
	li 0, 0
	mtxer 0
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
	subfic 12, 3, 100
	SNAP

	/* 4: rotates and shifts */
	lis 3, 0xdead
	ori 3, 3, 0xbeef
	rlwinm 4, 3, 8, 4, 27
	rlwinm 5, 3, 31, 28, 3	/* wrapping mask */
	li 6, 13
	rlwnm 7, 3, 6, 0, 31
	lis 8, 0x1111
	ori 8, 8, 0x1111
	rlwimi 8, 3, 12, 8, 19
	li 9, 33
	slw 10, 3, 9
	srw 11, 3, 6
	sraw 12, 3, 6
	SNAP

	/* 5: algebraic shifts and CA */
	lis 3, 0x8000
	ori 3, 3, 1
	srawi 4, 3, 1		/* CA = 1 (a 1 shifted out of a negative) */
	mfxer 5
	srawi 6, 3, 0		/* CA = 0 */
	mfxer 7
	li 8, 40
	sraw 9, 3, 8		/* >= 32: all sign, CA = 1 */
	mfxer 10
	cntlzw. 11, 3
	extsb. 12, 3
	SNAP

	/* 6: logical, record forms */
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
	extsh 12, 4
	SNAP

	/* 7: compares into several CR fields, CR logical ops, mcrf, mtcrf */
	li 0, 0
	mtcrf 0xff, 0
	li 3, -5
	li 4, 5
	cmpw 1, 3, 4
	cmplw 2, 3, 4
	cmpwi 3, 3, -5
	cmplwi 4, 4, 9
	crand 20, 4, 9
	cror 21, 5, 8
	crxor 22, 4, 4
	crnor 23, 6, 10
	creqv 24, 13, 14
	crnand 25, 4, 8
	crandc 26, 4, 5
	crorc 27, 6, 6
	mcrf 7, 1
	mfcr 5
	lis 6, 0xa5a5
	ori 6, 6, 0x5a5a
	mtcrf 0x3c, 6
	mfcr 7
	SNAP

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
	bdnzf 2, 4b		/* loop while CTR != 0 and !CR0.EQ */
	bl 5f
5:	mflr 9
	lis 10, 6f@ha
	addi 10, 10, 6f@l
	mtctr 10
	bctrl
6:	mflr 11
	subf 9, 9, 11
	li 10, 0
	li 11, 0
	li 12, 0
	SNAP

	/* 9: update forms, byte-reversed, lwarx/stwcx. */
	mr 3, 29
	lis 4, 0x0102
	ori 4, 4, 0x0304
	stwu 4, 8(3)		/* r3 += 8 */
	lbzu 5, 1(3)		/* r3 += 1 */
	lhzu 6, -1(3)
	li 7, 4
	lwzux 8, 3, 7
	stwbrx 4, 0, 29
	lwz 9, 0(29)
	lhbrx 10, 0, 29
	lwarx 11, 0, 29
	stwcx. 4, 0, 29		/* succeeds */
	mfcr 12
	stwcx. 4, 0, 29		/* no reservation: fails */
	SNAP

	/* 10: load/store multiple */
	lis 20, 0x2020
	lis 21, 0x2121
	lis 22, 0x2222
	lis 23, 0x2323
	mr 19, 29		/* base outside r20..r31: lmw with rA in range is invalid */
	stmw 20, 32(19)
	li 20, 0
	li 21, 0
	li 22, 0
	li 23, 0
	addi 3, 29, 32
	lwz 4, 0(3)
	lwz 5, 12(3)
	lmw 20, 32(19)
	mr 6, 20
	mr 7, 21
	mr 8, 22
	mr 9, 23
	SNAP

	/* 11: string ops */
	lis 3, 0x4142
	ori 3, 3, 0x4344
	lis 4, 0x4546
	ori 4, 4, 0x4748
	lis 5, 0x494a
	ori 5, 5, 0x4b4c
	addi 6, 29, 64
	stswi 3, 6, 11		/* 11 bytes from r3, r4, r5 */
	li 7, 0
	lswi 8, 6, 6		/* 6 bytes -> r8, r9 (zero padded) */
	li 10, 7
	mtxer 10
	li 7, 1
	.long 0x7d463c2a	/* lswx 10, 6, 7: 7 bytes from 1(r6) into r10, r11 (no LLVM mnemonic) */
	li 12, 0
	SNAP

	/* 12: dcbz (32-byte block) */
	li 3, -1
	stw 3, 128(29)
	stw 3, 156(29)
	stw 3, 160(29)
	addi 4, 29, 140
	dcbz 0, 4
	lwz 5, 128(29)
	lwz 6, 156(29)
	lwz 7, 160(29)
	SNAP

	mr 3, 31
	lmw 14, 8(1)
	addi 1, 1, 96
	lwz 0, 4(1)
	mtlr 0
	blr
