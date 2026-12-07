/* xer.S: the renamed XER (CA and {SO, OV} files; the byte count in arch 42).
 * A loop over xorshift data mixing the OE=1 forms (record, carrying), plain
 * carry chains, srawi, compares and record forms that read SO, mtxer/mfxer
 * with random values and mcrxr, with data-dependent branches on the CR bits
 * so that XER writers are squashed on the wrong path.  Bare metal, ends with
 * sc; the checker compares every register (and SO/OV/CA/BC) each retire. */
	.text
	.globl _start
_start:
	lis 20, 0x1234
	ori 20, 20, 0x5677	/* xorshift state */
	li 21, 0		/* checksum */
	li 0, 0
	mtxer 0
	li 4, 400
	mtctr 4
1:	/* xorshift32 */
	slwi 5, 20, 13
	xor 20, 20, 5
	srwi 5, 20, 17
	xor 20, 20, 5
	slwi 5, 20, 5
	xor 20, 20, 5
	/* two operands that overflow about half the time */
	rlwinm 6, 20, 1, 0, 31
	xori 7, 20, 0x5a5a
	addco. 8, 6, 7		/* rD, CA, OV, SO; CR0 with the new SO */
	adde 9, 8, 20		/* CA in, CA out (XCA only) */
	subfeo 10, 9, 6
	srawi 11, 10, 3		/* CA (XCA only) */
	addze. 12, 11
	addeo. 24, 12, 7	/* CA and SO/OV in and out, CR0: one uop */
	addic. 25, 24, -7	/* CA and CR0: one uop */
	addc 26, 6, 7		/* back-to-back CA writers: both rename slots */
	addc 27, 7, 20
	adde 28, 26, 27
	add 21, 21, 28
	cmpw 1, 12, 6		/* SO from the XSO file */
	add. 13, 12, 7		/* record: SO */
	bso 2f			/* data-dependent: SO set about half the time */
	addo 14, 13, 20
	xor 21, 21, 14
	b 3f
2:	nego. 14, 13
	add 21, 21, 14
3:	mfxer 15
	add 21, 21, 15
	mfcr 16
	xor 21, 21, 16
	/* every fourth iteration: mtxer with random flags and a byte count */
	andi. 5, 20, 0x30
	bne 4f
	mtxer 20
	mfxer 17
	add 21, 21, 17
	cmplw 2, 17, 6
	b 5f
4:	/* otherwise mcrxr (clears SO/OV/CA) about half the time */
	andi. 5, 20, 0x100
	beq 5f
	.long 0x7f000400	/* mcrxr 6 */
	mfcr 18
	add 21, 21, 18
5:	bdnz 1b
	mfxer 22
	mfcr 23
	sc
