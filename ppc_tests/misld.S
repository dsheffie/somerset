/* misld.S: misaligned loads (stores stay aligned for now).  Every byte offset
 * 0..15 of a 16-byte line for lwz/lhz/lha, so the accesses at offsets 13..15
 * (words) and 15 (halves) cross into the next line; the same across a 4KB page
 * boundary; indexed and update forms; and loads that overlap just-stored
 * (aligned) words, which must wait for the stores instead of forwarding.
 * Bare metal, ends with sc; the checker compares every register each retire. */
	.text
	.globl _start
_start:
	lis 20, pat@ha
	addi 20, 20, pat@l
	/* fill pat (64 bytes) with bytes 0x10, 0x11, ... */
	li 3, 0
	li 4, 16
	mtctr 4
1:	addi 6, 3, 0x10
	slwi 6, 6, 24
	addi 7, 3, 0x10
	addi 7, 7, 1
	slwi 7, 7, 16
	or 6, 6, 7
	addi 7, 3, 0x12
	slwi 7, 7, 8
	or 6, 6, 7
	addi 7, 3, 0x13
	or 6, 6, 7
	stwx 6, 20, 3
	addi 3, 3, 4
	bdnz 1b
	/* every offset of the second line (16..31), words and halves */
	li 21, 0		/* checksum */
	li 3, 16
	li 4, 16
	mtctr 4
2:	lwzx 5, 20, 3
	lhzx 6, 20, 3
	lhax 7, 20, 3
	add 21, 21, 5
	xor 21, 21, 6
	add 21, 21, 7
	rotlwi 21, 21, 3
	addi 3, 3, 1
	bdnz 2b
	/* D-form at odd displacements, and the update form */
	lwz 8, 13(20)		/* crosses 16 */
	lwz 9, 30(20)		/* crosses 32 */
	lhz 10, 15(20)		/* crosses 16 */
	lha 11, 47(20)		/* crosses 48 */
	addi 12, 20, 1
	lwzu 13, 6(12)		/* EA = pat + 7, r12 updated */
	lwzu 14, 7(12)		/* EA = pat + 14: crosses 16 */
	/* across a 4KB page */
	lis 22, page@ha
	addi 22, 22, page@l
	lis 5, 0xa1a2
	ori 5, 5, 0xa3a4
	stw 5, 4092(22)
	lis 5, 0xb1b2
	ori 5, 5, 0xb3b4
	stw 5, 4096(22)
	lwz 15, 4093(22)
	lwz 16, 4094(22)
	lwz 17, 4095(22)
	lhz 18, 4095(22)
	/* overlap with fresh stores: no forwarding, wait for them */
	lis 5, 0x0102
	ori 5, 5, 0x0304
	stw 5, 32(20)
	lis 5, 0x0506
	ori 5, 5, 0x0708
	stw 5, 36(20)
	lwz 19, 34(20)		/* bytes from both stores, one line */
	stw 5, 44(20)
	lis 5, 0x0d0e
	ori 5, 5, 0x0f00
	stw 5, 48(20)
	lwz 23, 46(20)		/* both stores, two lines */
	lhz 24, 47(20)
	/* split loads on both sides of unpredictable branches: entries squashed
	 * between their two halves */
	lis 6, 0x2545
	ori 6, 6, 0xf491
	li 7, 200
	mtctr 7
	li 25, 0
3:	slwi 9, 6, 13
	xor 6, 6, 9
	srwi 9, 6, 17
	xor 6, 6, 9
	slwi 9, 6, 5
	xor 6, 6, 9
	andi. 9, 6, 15
	add 10, 20, 9		/* pat + 0..15 */
	andi. 11, 6, 16
	beq 4f
	lwz 12, 13(10)		/* crosses for most offsets */
	lhz 26, 15(10)
	b 5f
4:	lha 12, 31(10)
	lwz 26, 29(10)
5:	add 25, 25, 12
	xor 25, 25, 26
	bdnz 3b
	sc

	.data
	.align 6
pat:	.skip 64
	.align 12
page:	.skip 8192
