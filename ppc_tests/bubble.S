/* bubble.S: Speedometer 4.02's CPU test kernel, the instruction sequence taken
 * from an ISS trace of the test (it is ~all of the test's time): a bubble sort
 * of halfwords with update-form loads and stores (lhau is algebraic, so the
 * sort is signed), the swap stores feeding the next compare's load.  256
 * elements from an LCG (the test sorts 2048 random ones; 25% of the compares
 * swap either way).  Bare metal, ends with sc. */
	.text
	.globl _start
_start:
	lis 12, arr@ha
	addi 12, 12, arr@l
	/* fill: x = x * 1103515245 + 12345, store the high half */
	lis 7, 0x41c6
	ori 7, 7, 0x4e6d
	li 5, 1
	li 6, 256
	mtctr 6
	addi 3, 12, -2
1:	mullw 5, 5, 7
	addi 5, 5, 12345
	srwi 6, 5, 16
	sthu 6, 2(3)
	bdnz 1b

	/* the sort (signed: lhau is algebraic), as in Speedometer (102aad94..102aade4) */
	li 10, 0
	li 11, 1
	li 8, 255
outer:
	addi 3, 12, -2
	mr 4, 12
	mr 9, 10
	mtctr 8
inner:
	lhau 5, 2(3)
	lhau 6, 2(4)
	cmpw 5, 6
	ble 2f
	addi 3, 3, -2
	addi 4, 4, -2
	sthu 5, 2(4)
	mr 9, 11
	sthu 6, 2(3)
2:	bdnz inner
	cmpw 9, 10
	bne outer

	/* check sorted: r20 = number of out-of-order pairs (0), signed */
	li 20, 0
	addi 3, 12, -2
	li 6, 255
	mtctr 6
3:	lhau 5, 2(3)
	lha 6, 2(3)
	cmpw 5, 6
	ble 4f
	addi 20, 20, 1
4:	bdnz 3b
	sc

	.data
	.balign 16
arr:
	.space 512
