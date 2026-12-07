/* lmw.S: the lmw/stmw sequencer.  Prologue-style stmw r14..r31 / lmw back,
 * short ones (rD = r29, r31), one behind an unpredictable branch so that
 * wrong-path partial sequences are flushed, and loads after stores to the
 * same block.  Bare metal, ends with sc; the checker compares every register
 * at each retire and the memory at the halt. */
	.text
	.globl _start
_start:
	lis 1, stack_top@ha
	addi 1, 1, stack_top@l
	lis 13, blk@ha
	addi 13, 13, blk@l
	li 3, 0
1:	addi 4, 3, 14		/* fill r14..r31 with distinct values */
	slwi 5, 3, 3
	addi 3, 3, 1
	cmpwi 3, 18
	blt 1b
	li 14, 0x14
	li 15, 0x15
	li 16, 0x16
	li 17, 0x17
	lis 18, 0x1818
	lis 19, 0x1919
	lis 20, 0x2020
	lis 21, 0x2121
	lis 22, 0x2222
	lis 23, 0x2323
	lis 24, 0x2424
	lis 25, 0x2525
	lis 26, 0x2626
	lis 27, 0x2727
	lis 28, 0x2828
	lis 29, 0x2929
	lis 30, 0x3030
	lis 31, 0x3131
	stwu 1, -96(1)
	stmw 14, 8(1)		/* the prologue store */
	li 14, 0
	li 20, 0
	li 31, 0
	lwz 3, 8(1)		/* r14's slot */
	lwz 4, 32(1)		/* r20's */
	lwz 5, 76(1)		/* r31's */
	lmw 14, 8(1)		/* the epilogue load */
	addi 1, 1, 96
	stmw 29, 0(13)		/* three words */
	lmw 31, 8(13)		/* one word: r31 = old r31 */
	li 29, 7
	lmw 29, 0(13)
	/* behind an unpredictable branch: mispredicts flush partial sequences */
	lis 6, 0x2545
	ori 6, 6, 0xf491
	li 7, 64
	mtctr 7
	li 8, 0
2:	slwi 9, 6, 13
	xor 6, 6, 9
	srwi 9, 6, 17
	xor 6, 6, 9
	slwi 9, 6, 5
	xor 6, 6, 9
	andi. 9, 6, 1
	beq 3f
	stmw 26, 16(13)
	lmw 28, 16(13)
	addi 26, 26, 1
	b 4f
3:	addi 27, 27, 3
	lmw 30, 0(13)
4:	add 8, 8, 31
	bdnz 2b
	stw 8, 64(13)
	sc

	.data
	.align 4
blk:	.skip 128
	.bss
	.align 4
stack:	.skip 4096
stack_top:
