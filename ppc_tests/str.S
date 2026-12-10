/* str.S: the string ops (lswi lswx stswi stswx).  Every byte count 1..32 at
 * aligned, misaligned and line-crossing EAs; register wrap r31 -> r0; an rA
 * inside the target range (an invalid form: the EA is read once); lswx/stswx
 * with XER byte counts 0..40 set just before (the drain must deliver the new
 * count), and stores read back with lswi.  Bare metal, ends with sc; the
 * checker compares every register at each retire and the memory at the halt. */
	.text
	.globl _start

	/* NB = 32 is encoded as 0; LLVM has no lswx/stswx, so they are words */
	.macro LSWX rt, ra, rb
	.long (31 << 26) | (\rt << 21) | (\ra << 16) | (\rb << 11) | (533 << 1)
	.endm
	.macro STSWX rs, ra, rb
	.long (31 << 26) | (\rs << 21) | (\ra << 16) | (\rb << 11) | (661 << 1)
	.endm
	/* lswi r14, at src + off, nb bytes */
	.macro LDS off, nb
	addi 12, 13, \off
	lswi 14, 12, (\nb & 31)
	.endm
	/* stswi r14 to dst + off, read back into r22.. */
	.macro STS off, nb
	addi 12, 11, \off
	stswi 14, 12, (\nb & 31)
	lswi 22, 12, (\nb & 31)
	.endm
	/* lswx / stswx with an XER byte count of n */
	.macro LDX off, n
	li 9, \n
	mtxer 9
	li 10, \off
	LSWX 14, 13, 10
	.endm
	.macro STX off, n
	li 9, \n
	mtxer 9
	li 10, \off
	STSWX 14, 11, 10
	LSWX 22, 11, 10
	.endm

_start:
	lis 13, src@ha
	addi 13, 13, src@l
	lis 11, dst@ha
	addi 11, 11, dst@l
	/* src: bytes 0x01, 0x02, ... */
	li 3, 0
	mr 4, 13
1:	addi 5, 3, 1
	stb 5, 0(4)
	addi 4, 4, 1
	addi 3, 3, 1
	cmpwi 3, 96
	blt 1b

	.irp off, 0, 1, 2, 3, 13, 14, 15
	.irp nb, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32
	LDS \off, \nb
	.endr
	.endr

	/* stores: r14..r21 hold distinct words, then every count and offset */
	lis 14, 0x8182
	ori 14, 14, 0x8384
	lis 15, 0x8586
	ori 15, 15, 0x8788
	lis 16, 0x898a
	ori 16, 16, 0x8b8c
	lis 17, 0x8d8e
	ori 17, 17, 0x8f90
	lis 18, 0x9192
	ori 18, 18, 0x9394
	lis 19, 0x9596
	ori 19, 19, 0x9798
	lis 20, 0x999a
	ori 20, 20, 0x9b9c
	lis 21, 0x9d9e
	ori 21, 21, 0x9fa0
	.irp off, 0, 1, 3, 14, 15
	.irp nb, 1, 2, 3, 4, 5, 6, 7, 9, 13, 15, 16, 17, 23, 30, 31, 32
	STS \off, \nb
	.endr
	.endr

	/* register wrap: r29, r30, r31, r0, r1 (20 bytes) */
	lswi 29, 13, 20
	addi 12, 11, 40
	stswi 29, 12, 19
	/* rA inside the target range: lswi r5..r7 from r6 (read once) */
	addi 6, 13, 5
	lswi 5, 6, 12
	addi 6, 11, 70
	stswi 5, 6, 11

	/* lswx / stswx: XER counts, including 0 (nothing loaded or stored) */
	.irp n, 0, 1, 2, 3, 4, 5, 7, 8, 11, 16, 25, 32, 33, 40
	LDX 3, \n
	.endr
	.irp n, 0, 1, 3, 6, 12, 19, 32
	STX 7, \n
	.endr
	sc

	.data
	.balign 16
src:	.space 96
dst:	.space 96
