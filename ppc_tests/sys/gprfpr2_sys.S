/* gprfpr2.S: Graphing Calculator's 102b9fc0..102ba068 verbatim (the FPGA's
 * r10 = 0x3f9eb851 there: addic r10, r0, 0 after lha r0 / lfd f0), around a
 * fake TOC and object, with the object's and the globals' lines flushed in
 * different combinations before each pass. */

	.macro FLUSH r
	dcbf 0, \r
	.endm

#include "sys.inc"
	MTMSR MSR_ME | MSR_FP
	lis 2, toc@ha
	addi 2, 2, toc@l
	lis 1, stack_top@ha
	addi 1, 1, stack_top@l
	li 31, 0
pass:
	lis 3, obj@ha
	addi 3, 3, obj@l
	/* flush pattern from the pass number: bit0 the halfword, bit1 the object,
	 * bit2 the doubles' destinations, bit3 the TOC */
	andi. 0, 31, 1
	beq 1f
	lis 9, gshort@ha
	addi 9, 9, gshort@l
	FLUSH 9
1:	andi. 0, 31, 2
	beq 1f
	FLUSH 3
	addi 9, 3, 32
	FLUSH 9
1:	andi. 0, 31, 4
	beq 1f
	lis 9, gd0@ha
	addi 9, 9, gd0@l
	FLUSH 9
	lis 9, gd1@ha
	addi 9, 9, gd1@l
	FLUSH 9
1:	andi. 0, 31, 8
	beq 1f
	FLUSH 2
	addi 9, 2, 848
	FLUSH 9
	addi 9, 2, 940
	FLUSH 9
	addi 9, 2, 1220
	FLUSH 9
1:	sync
	bl gc_fn
	addi 31, 31, 1
	cmpwi 31, 32
	blt pass
	PASS

	/* 102b9fc0: verbatim */
gc_fn:
	lwz 5, 856(2)
	lwz 4, 848(2)
	lwz 6, 0(5)
	lha 0, 0(4)
	lfd 0, 32(3)
	lwz 7, 940(2)
	stwu 1, -64(1)
	stfd 0, 0(7)
	lfd 1, 40(3)
	lwz 7, 1220(2)
	addic 10, 0, 0
	stfd 1, 0(7)
	lha 0, 48(3)
	cmpwi 6, 0
	sth 0, 0(4)
	lwz 7, 852(2)
	lbz 9, 50(3)
	lwz 8, 844(2)
	stb 9, 0(7)
	beq 2f
	lfd 0, 0(3)
	lfs 2, 52(8)
	stfd 0, 0(6)
	lfd 1, 16(3)
	lwz 6, 0(5)
	stfd 1, 8(6)
	lfd 3, 8(3)
	lwz 6, 0(5)
	stfd 3, 24(6)
	lfd 4, 24(3)
	lwz 6, 0(5)
	stfd 4, 32(6)
	lwz 6, 0(5)
	lfd 5, 24(6)
	lfd 6, 0(6)
	lwz 6, 48(6)
	fsub 7, 5, 6
	fdiv 8, 2, 7
	fmul 8, 8, 2
	stfd 8, 156(6)
2:	lha 0, 0(4)
	cmpw 1, 10, 0
	/* toggle the object's short so the compare differs on alternate passes */
	lha 9, 48(3)
	xori 9, 9, 1
	sth 9, 48(3)
	addi 1, 1, 64
	blr

	.data
	.balign 4096
toc:	.space 844
	.long fconst		/* 844 */
	.long gptr		/* 848: the global short */
	.long gbyte		/* 852 */
	.long gpp		/* 856: -> pointer to the out object */
	.space 940 - 860
	.long gd0		/* 940 */
	.space 1220 - 944
	.long gd1		/* 1220 */
	.balign 64
gptr:
gshort:	.short 7
	.balign 64
gbyte:	.byte 0
	.balign 64
gd0:	.quad 0
	.balign 64
gd1:	.quad 0
	.balign 64
fconst:	.space 52
	.float 1.5
	.balign 64
gpp:	.long outobj
	.balign 64
obj:	.quad 0x3f9eb851eb851eb8, 0x4000000000000000, 0x3ff8000000000000, 0x4008000000000000
	.quad 0x3f9eb851eb851eb8, 0x4000000000000000
	.short 9
	.byte 5
	.balign 64
outobj:	.space 256
	.balign 64
	.space 4096
stack_top:
