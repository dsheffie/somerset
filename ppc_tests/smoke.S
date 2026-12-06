	.text
	.globl _start
_start:
	li 3, 5
	li 4, 7
	add 5, 3, 4
	subf 6, 3, 4
	cmpw 1, 3, 4
	addic. 7, 3, -5
	lis 8, 0x1234
	ori 8, 8, 0x5678
	rlwinm 9, 8, 8, 0, 31
	lis 10, buf@ha
	addi 10, 10, buf@l
	stw 8, 0(10)
	lwz 11, 0(10)
	stwu 9, 4(10)
	lbz 12, 1(10)
	sc
	.data
buf:	.long 0, 0, 0, 0
