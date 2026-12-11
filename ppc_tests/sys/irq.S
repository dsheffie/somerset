/* irq.S (ppc_iss -s, ooo_core -s): the external interrupt (0x500).  The
 * minimal board's interrupt timer raises the line after a pseudo-random delay
 * (an LFSR, 20..531 instructions on the ISS, cycles on the RTL); the handler
 * counts, re-arms the timer (which drops the line, the acknowledge) and rfi's.
 * The same busy loop runs twice, with EE off and then with the interrupts
 * landing in it -- data-dependent branches, a line-crossing load, stmw/lmw,
 * lswi, multiply and divide, and mtmsr critical sections that mask EE -- and
 * must produce the same checksum.  Under the checker the RTL decides where
 * each interrupt lands and the ISS must agree on everything else. */
#define EXT_HANDLER ext_handler
#include "sys.inc"

	.set ITERS, 2000

	/* 1-2: the checksum with EE off; no interrupt yet */
	li 13, ITERS
	bl body
	mr 17, 3
	LI32 4, hsave
	lwz 5, 12(4)
	CHECK 5, 0, 1

	/* the timer armed, then EE on: the same loop, interrupted */
	lis 4, SIMCTL_HI
	li 5, 100
	stw 5, IRQTMR_LO(4)
	MTMSR MSR_ME | MSR_EE
	li 13, ITERS
	bl body
	MTMSR MSR_ME
	lis 4, SIMCTL_HI
	li 5, 0
	stw 5, IRQTMR_LO(4)

	/* 2: same checksum; 3: interrupts were taken */
	cmpw 3, 17
	beq 1f
	FAIL 2
1:	LI32 4, hsave
	lwz 5, 12(4)
	cmplwi 5, 50
	bge 2f
	FAIL 3
2:	PASS

	/* r3 = checksum of r13 iterations; clobbers r3-r16, r20-r24 (stmw/lmw
	 * write back what they read), ctr, cr */
body:
	LI32 10, buf
	li 4, 0
	li 5, 16
	mtctr 5
	LI32 6, 0x01010101
	li 7, 0x11
0:	stw 7, 0(10)		/* buf[k] = 0x11 + k * 0x01010101 */
	add 7, 7, 6
	addi 10, 10, 4
	bdnz 0b
	LI32 10, buf
	li 3, 0
	li 11, 7
	mtctr 13
1:	lwz 4, 0(10)
	add 3, 3, 4
	mullw 5, 3, 4
	xor 3, 3, 5
	stw 3, 4(10)
	lwz 6, 4(10)
	add 3, 3, 6
	andi. 7, 3, 1		/* data-dependent: mispredicts */
	beq 2f
	addi 3, 3, 7
	b 3f
2:	addi 3, 3, -3
3:	lwz 8, 14(10)		/* crosses the 16-byte line */
	add 3, 3, 8
	stmw 20, 64(10)
	lmw 20, 64(10)
	divwu 9, 3, 11
	add 3, 3, 9
	lswi 14, 10, 12
	add 3, 3, 15
	mfmsr 12		/* a critical section: EE masked, then restored */
	rlwinm 16, 12, 0, 17, 15
	mtmsr 16
	addi 3, 3, 1
	stw 3, 8(10)
	mtmsr 12
	bdnz 1b
	blr

	/* uses r3, r4 (SPRG1, SPRG2), cr (SPRG3), r5, r6 (hsave) */
ext_handler:
	mtspr SPRG1, 3
	mtspr SPRG2, 4
	mfcr 3
	mtspr SPRG3, 3
	LI32 3, hsave
	stw 5, 0(3)
	stw 6, 4(3)
	lwz 4, 8(3)		/* the LFSR: x = x >> 1 ^ (x & 1 ? 0x80200003 : 0) */
	andi. 5, 4, 1
	srwi 4, 4, 1
	neg 5, 5
	LI32 6, 0x80200003
	and 5, 5, 6
	xor 4, 4, 5
	stw 4, 8(3)
	lwz 5, 12(3)		/* the count */
	addi 5, 5, 1
	stw 5, 12(3)
	andi. 5, 4, 511		/* re-arm: 20..531; the write drops the line */
	addi 5, 5, 20
	lis 6, SIMCTL_HI
	stw 5, IRQTMR_LO(6)
	lwz 5, 0(3)
	lwz 6, 4(3)
	mfspr 3, SPRG3
	mtcr 3
	mfspr 4, SPRG2
	mfspr 3, SPRG1
	rfi

	.data
	.balign 16
hsave:	.long 0, 0, 0x2545f491, 0
	.balign 16
buf:	.space 128
