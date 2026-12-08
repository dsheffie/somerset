/* rsv.S: dcbz (core.sv's sequencer, eight word stores of zero at the 32-byte
 * block), lwarx/stwcx. (held and not-held reservations, CR0), and lwzux with
 * rB = rD (cracked add-first).  Each dcbz block is filled with nonzero words
 * first and then read back, with an unaligned EA inside the block, and one
 * dcbz behind an unpredictable branch.  Bare metal, ends with sc; the checker
 * compares every register at each retire and the memory at the halt. */
	.text
	.globl _start
_start:
	lis 1, stack_top@ha
	addi 1, 1, stack_top@l
	lis 13, blk@ha
	addi 13, 13, blk@l
	li 20, 0		/* the iteration */
	lis 21, 0x1234		/* xorshift state */
	ori 21, 21, 0x5679
top:
	/* fill 96 bytes (three blocks) with nonzero words */
	li 3, 0
1:	addi 4, 3, 0x111
	add 4, 4, 20
	slwi 5, 3, 2
	stwx 4, 13, 5
	addi 3, 3, 1
	cmpwi 3, 24
	blt 1b
	/* dcbz with an unaligned EA (the block of blk + 32 + 13) */
	li 6, 45
	dcbz 13, 6
	/* read the three blocks back */
	lwz 7, 28(13)
	lwz 8, 32(13)
	lwz 9, 60(13)
	lwz 10, 64(13)
	/* xorshift: a dcbz on a data-dependent path */
	slwi 4, 21, 13
	xor 21, 21, 4
	srwi 4, 21, 17
	xor 21, 21, 4
	slwi 4, 21, 5
	xor 21, 21, 4
	andi. 4, 21, 1
	beq 2f
	li 6, 64
	dcbz 6, 13		/* rA = r6, rB = r13: block blk + 64 */
	lwz 11, 64(13)
2:	lwz 12, 92(13)
	/* lwarx/stwcx.: a held reservation succeeds (CR0 EQ), a second stwcx.
	 * fails (the first cleared it) and stores nothing */
	addi 14, 13, 96
	lwarx 15, 0, 14
	addi 15, 15, 1
	stwcx. 15, 0, 14
	mfcr 16
	addi 15, 15, 100
	stwcx. 15, 0, 14
	mfcr 17
	lwz 18, 0(14)
	/* a lwarx/stwcx. increment loop, as glibc's atomics */
3:	lwarx 15, 0, 14
	addi 15, 15, 3
	stwcx. 15, 0, 14
	bne- 3b
	/* lwzux with rB = rD: rA += rB, then rD = mem[rA] */
	addi 22, 13, 100
	stw 20, 4(22)
	li 23, 4
	lwzux 23, 22, 23
	li 24, 8
	lbzux 24, 22, 24
	addi 20, 20, 1
	cmpwi 20, 200
	blt top
	sc

	.data
	.balign 32
blk:	.space 128
	.balign 16
stack:	.space 4096
stack_top:
