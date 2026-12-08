/* misst.S: misaligned stores.  Word and halfword stores at every byte offset
 * of a 16-byte line -- inside it (one access) and across it (two commits, the
 * second to the next line) -- each followed at once by loads overlapping both
 * halves and by a younger store to some of the same bytes (ordering); a
 * misaligned stwu; then random offsets and values.  Bare metal, ends with sc;
 * the checker compares every register at each retire and the memory at the
 * halt. */
	.text
	.globl _start
_start:
	lis 1, stack_top@ha
	addi 1, 1, stack_top@l
	lis 13, blk@ha
	addi 13, 13, blk@l
	lis 20, 0x1122
	ori 20, 20, 0x3344
	li 3, 0			/* the offset 0..31 */
1:	add 4, 13, 3
	stw 20, 0(4)		/* word at offset k: crosses for k%16 > 12 */
	lwz 5, 0(4)		/* younger loads over both halves */
	lbz 6, 3(4)
	lhz 7, 2(4)
	sth 20, 40(4)		/* halfword at k+40: crosses for (k+40)%16 = 15 */
	lhz 8, 40(4)
	lbz 9, 41(4)
	stb 3, 3(4)		/* a younger store into the word's last byte */
	lwz 10, 0(4)
	addi 20, 20, 0x0101
	addi 3, 3, 1
	cmpwi 3, 32
	blt 1b
	/* a misaligned stwu: rA = the EA */
	addi 11, 13, 13
	stwu 20, 2(11)
	lwz 12, 0(11)
	/* random offsets: xorshift */
	lis 21, 0x1234
	ori 21, 21, 0x5679
	li 22, 0
2:	slwi 4, 21, 13
	xor 21, 21, 4
	srwi 4, 21, 17
	xor 21, 21, 4
	slwi 4, 21, 5
	xor 21, 21, 4
	andi. 5, 21, 63
	add 6, 13, 5
	andi. 7, 21, 0x40
	beq 3f
	sth 21, 100(6)
	b 4f
3:	stw 21, 100(6)
4:	lwz 8, 100(6)
	lhz 9, 101(6)
	add 23, 23, 8
	add 23, 23, 9
	addi 22, 22, 1
	cmpwi 22, 3000
	blt 2b
	sc

	.data
	.balign 16
blk:	.space 256
	.balign 16
stack:	.space 4096
stack_top:
