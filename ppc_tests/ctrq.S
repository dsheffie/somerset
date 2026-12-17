/* ctrq.S: bc decrementing CTR without a link (bdnz, bdz, bdnzt, bdnzf ...) runs
 * in the branch queue: CTR read on its own PRF port, the new CTR written on the
 * MEM bank's port when no load answers.  Loops with loads every iteration (write
 * port contention), short loops (exit mispredicts), CR-conditional forms, CTR
 * read right after the branch (mfctr, wakeup), back-to-back mtctr. */
	.text
	.globl _start
_start:
	lis 3, buf@ha
	addi 3, 3, buf@l
	li 5, 0
	/* 1: two loads an iteration: the CTR write waits for the load port */
	li 4, 1000
	mtctr 4
1:	lwz 6, 0(3)
	add 5, 5, 6
	lwz 7, 4(3)
	add 5, 5, 7
	bdnz 1b
	/* 2: short inner loops (exit mispredicts), CTR read after the loop */
	li 8, 200
2:	li 4, 3
	mtctr 4
3:	addi 5, 5, 1
	bdnz 3b
	mfctr 9
	add 5, 5, 9
	addic. 8, 8, -1
	bne 2b
	/* 3: bdnzf eq (bc 0,2): leave at r10 == 30 with CTR still non-zero */
	li 4, 50
	mtctr 4
	li 10, 0
4:	addi 10, 10, 1
	cmpwi 10, 30
	bc 0, 2, 4b
	mfctr 11
	add 5, 5, 11
	/* 4: bdnzt eq (bc 8,2): CR true for 7 iterations, then false */
	li 4, 100
	mtctr 4
	li 10, 0
5:	addi 10, 10, 1
	cmpwi 10, 7
	crnot 2, 2
	bc 8, 2, 5b
	mfctr 11
	add 5, 5, 11
	/* 5: bdz (bc 18,0) */
	li 4, 5
	mtctr 4
6:	addi 5, 5, 3
	bc 18, 0, 7f
	b 6b
7:	mfctr 11
	add 5, 5, 11
	/* 6: back-to-back mtctr, then a bdnz on the last; CTR = 1 falls through */
	li 4, 9
	li 12, 1
	mtctr 4
	mtctr 12
	bdnz 8f
	addi 5, 5, 100
8:	mfctr 11
	add 5, 5, 11
	/* 7: a load whose address comes from the new CTR (CTR -> load wakeup) */
	li 4, 4
	mtctr 4
9:	mfctr 13
	slwi 13, 13, 2
	lwzx 14, 3, 13
	add 5, 5, 14
	stwx 5, 3, 13
	bdnz 9b
	/* 8: lwzu and bdnz in one loop: both write the MEM bank */
	li 4, 64
	mtctr 4
	mr 15, 3
10:	lwzu 16, 4(15)
	add 5, 5, 16
	bdnz 10b
	mr 3, 5
	sc

	.data
	.align 4
buf:
	.long 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16
	.long 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32
	.long 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48
	.long 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64
	.long 65, 66, 67, 68
