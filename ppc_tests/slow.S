/* slow.S: the serializing slow path (committed flags and XER in place):
 * the OE=1 forms (SO sticky, CA, CR0), mullwo./divwo/divwuo, mfcr, mtcrf with
 * several fields, multi-field CR logical ops, mcrxr, mtxer/mfxer, and a
 * prologue/epilogue that saves cr2-cr4 through mfcr/mtcrf.  Bare metal, ends
 * with sc; the checker compares GPRs, CR fields, CA and XER every retire. */
	.text
	.globl _start
_start:
	lis 1, stack_top@ha
	addi 1, 1, stack_top@l
	li 0, 0
	mtxer 0
	lis 3, 0x7fff
	ori 3, 3, 0xffff
	li 4, 1
	addo. 5, 3, 4		/* OV, SO, CR0 LT|SO */
	addco 6, 3, 3
	addeo. 7, 6, 4
	subfco 8, 4, 3
	subfeo 9, 3, 4
	addzeo 10, 9
	addmeo. 11, 10
	subfzeo 12, 11
	subfmeo 13, 12
	mfxer 14
	li 3, 5
	li 4, 7
	addo. 15, 3, 4		/* no overflow: OV cleared, SO stays */
	cmpw 3, 3, 4		/* a compare sees SO too */
	.long 0x7d800400		/* mcrxr 3 */
	addo. 16, 3, 4
	nego 17, 3
	lis 8, 0x8000
	nego. 18, 8		/* overflow */
	mullwo. 19, 8, 4	/* overflow */
	li 0, 0
	mtxer 0
	li 11, -3
	divwo 20, 11, 4
	divwuo. 21, 11, 4
	li 9, 0
	divwo. 22, 11, 9	/* x / 0: OV */
	li 9, -1
	divwo 23, 8, 9		/* INT_MIN / -1: OV */
	mfxer 24
	/* mtxer with CA and a byte count, mfxer back */
	lis 5, 0xe000
	ori 5, 5, 0x0045
	mtxer 5
	mfxer 25
	adde 26, 3, 4		/* reads the CA mtxer wrote */
	/* mfcr / mtcrf / multi-field CR ops */
	li 3, -5
	li 4, 5
	cmpw 1, 3, 4
	cmplw 2, 3, 4
	cmpwi 6, 4, 5
	mfcr 27
	crand 0, 4, 9		/* cr0 from cr1 and cr2 */
	cror 31, 8, 26		/* cr7 from cr2 and cr6 */
	crxor 12, 5, 25
	creqv 16, 7, 27
	mfcr 28
	lis 6, 0xa5a5
	ori 6, 6, 0x5a5a
	mtcrf 0xff, 6
	mfcr 29
	mtcrf 0x3c, 27
	mfcr 30
	/* a function that keeps a boolean in cr2 across a call (cr2 is callee-saved) */
	cmpwi 2, 4, 5
	bl saver
	beq 2, 1f
	li 31, 1
	b 2f
1:	li 31, 2
2:	sc

saver:	mflr 0
	stwu 1, -32(1)
	stw 0, 36(1)
	mfcr 12
	stw 12, 8(1)
	cmpwi 2, 3, 99		/* clobber cr2 */
	cmpwi 3, 3, 98
	crnor 9, 13, 14
	lwz 12, 8(1)
	mtcrf 0x30, 12		/* restore cr2, cr3 */
	lwz 0, 36(1)
	mtlr 0
	addi 1, 1, 32
	blr

	.bss
	.align 4
stack:	.skip 4096
stack_top:
