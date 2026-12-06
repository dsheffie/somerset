/* br.S: bare-metal branch coverage for ooo_core (ends with sc: error mode).
 * CTR loops, xorshift-bit conditional branches (~50% mispredicted), bl/blr,
 * nested calls (return stack), bctr/bctrl, conditional blr, CR-field logic. */
	.text
	.globl _start
_start:
	lis 1, stack_top@ha
	addi 1, 1, stack_top@l
	li 31, 0		/* checksum */
	lis 30, 0x2545
	ori 30, 30, 0xf491	/* xorshift state */
	li 3, 200
	mtctr 3
loop:
	slwi 4, 30, 13		/* xorshift32 */
	xor 30, 30, 4
	srwi 4, 30, 17
	xor 30, 30, 4
	slwi 4, 30, 5
	xor 30, 30, 4
	andi. 5, 30, 1
	beq 1f
	addi 31, 31, 3
	b 2f
1:	addi 31, 31, 5
2:	andi. 5, 30, 6
	cmpwi 6, 5, 4
	bgt 6, 3f
	bl leaf
	b 4f
3:	bl nest
4:	rlwinm 6, 30, 0, 30, 31
	cmplwi 7, 6, 2
	crxor 30, 30, 30	/* cr7[EQ] cleared */
	blt 7, 5f
	mfctr 8			/* the loop count (CTR stays the loop's) */
	add 31, 31, 8
	b 6f
5:	addi 31, 31, 1
6:	bdnz loop
	/* a CTR-driven indirect jump and call */
	lis 7, ind@ha
	addi 7, 7, ind@l
	mtctr 7
	bctrl
	lis 3, buf@ha
	addi 3, 3, buf@l
	stw 31, 0(3)
	stw 30, 4(3)
	sc

leaf:	addi 31, 31, 7
	xori 31, 31, 0x55
	blr

nest:	mflr 0
	stwu 1, -16(1)
	stw 0, 20(1)
	bl leaf
	cmpwi 31, 0
	bl cond_ret
	lwz 0, 20(1)
	mtlr 0
	addi 1, 1, 16
	blr

cond_ret:
	andi. 9, 31, 2
	beqlr			/* conditional return */
	addi 31, 31, 11
	blr

ind:	addi 31, 31, 13
	blr

	.data
	.align 4
buf:	.long 0, 0, 0, 0
	.bss
	.align 4
stack:	.skip 4096
stack_top:
