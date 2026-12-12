/* misfp.S: word-aligned FP loads and stores that are not doubleword-aligned,
 * which the 604 performs (only an FP access that is not word-aligned takes the
 * alignment exception).  stfd/lfd at every word offset of two 16-byte lines --
 * inside a line (one access) and across it (offset 12: two commits, or a
 * split load's two words) -- each followed at once by loads overlapping both
 * words and by a younger store into one of them; an lfdu/stfdu; an lfd and
 * stfd across a 4K page; then random word offsets mixing stfd, stw, lfd, lwz.
 * Bare metal, ends with sc; the checker compares every GPR and FPR at each
 * retire and the memory at the halt. */
	.text
	.globl _start
_start:
	lis 13, blk@ha
	addi 13, 13, blk@l
	lis 14, tmp@ha
	addi 14, 14, tmp@l
	lis 20, 0x1122
	ori 20, 20, 0x3344
	lis 21, 0x5566
	ori 21, 21, 0x7788
	li 3, 0			/* the offset 0, 4, ..., 28 */
1:	stw 20, 0(14)		/* f1 = {r20, r21} */
	stw 21, 4(14)
	lfd 1, 0(14)
	add 4, 13, 3
	stfd 1, 0(4)		/* crosses for k%16 = 12 */
	lfd 2, 0(4)		/* younger loads over both words */
	lwz 5, 0(4)
	lwz 6, 4(4)
	lfd 3, -4(4)		/* half of it, half older bytes */
	lfs 4, 4(4)
	stw 3, 4(4)		/* a younger store into the low word */
	lfd 5, 0(4)
	stfs 1, 40(4)		/* a word FP store at k+40 */
	lwz 7, 40(4)
	stfd 5, 64(4)		/* and a double at k+64 (lfd of it at once) */
	lfd 6, 64(4)
	addis 20, 20, 0x0101
	addi 21, 21, 0x0303
	addi 3, 3, 4
	cmpwi 3, 32
	blt 1b
	/* update forms: rA = the EA */
	addi 11, 13, 160
	stfdu 1, 12(11)
	lfdu 7, -8(11)
	/* across the 4K page: the double at page_end - 4 */
	lis 15, pg@ha
	addi 15, 15, pg@l
	stfd 1, 4092(15)
	lfd 8, 4092(15)
	lwz 8, 4092(15)
	lwz 9, 4096(15)
	stw 20, 4096(15)
	lfd 9, 4092(15)
	/* random word offsets: xorshift */
	lis 22, 0x1234
	ori 22, 22, 0x5679
	li 23, 0
2:	slwi 4, 22, 13
	xor 22, 22, 4
	srwi 4, 22, 17
	xor 22, 22, 4
	slwi 4, 22, 5
	xor 22, 22, 4
	rlwinm 5, 22, 0, 26, 29	/* a word offset 0..60 */
	add 6, 13, 5
	stw 22, 0(14)
	stw 23, 4(14)
	lfd 10, 0(14)
	andi. 7, 22, 0x40
	beq 3f
	stw 22, 100(6)
	b 4f
3:	stfd 10, 100(6)
4:	lfd 11, 100(6)
	lfd 12, 96(6)
	lwz 8, 104(6)
	add 24, 24, 8
	fadd 13, 13, 11
	addi 23, 23, 1
	cmpwi 23, 3000
	blt 2b
	sc

	.data
	.balign 16
blk:	.space 256
	.balign 16
tmp:	.space 16
	.balign 4096
pg:	.space 8192
