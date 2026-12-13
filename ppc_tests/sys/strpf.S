/* strpf.S (ppc_iss -s): multi-word accesses that fault partway, then retry.
 *
 * lmw / stmw / lswx / stswx / lswi / stswi start near the end of a mapped page
 * G and run into page H, which has no PTE: the access to H takes a DSI after
 * the words in G are done (each word is its own access, so they stay written,
 * as in the ISS).  The handler maps H and returns to SRR0, so the whole
 * instruction runs again and completes.  Then H is unmapped (PTE cleared,
 * tlbie) for the next case.  The cases cover a page crossing on a word
 * boundary, a misaligned word that straddles the page (a split access whose
 * second half faults), and a string op whose tail bytes are the first ones in
 * H.  xlc emits these in every prolog, epilog and block move; the checker
 * compares every register at each retire and the memory at the halt.
 *
 * Hashes (HTAB 64KB at 0x100000, SR n = Kp | VSID n, as mmu.S):
 *   G EA 0x30001000  VSID 3 pi 1  hash 2  PTEG 0x100080 slot 0 -> PA 0x200000 rw
 *   H EA 0x30002000  VSID 3 pi 2  hash 1  PTEG 0x100040 slot 0 -> PA 0x201000 rw
 *     (written by the handler, cleared between cases) */
#include "sys.inc"

	.set PTEG_H, 0x100040

	/* LLVM has no lswx/stswx, so they are words */
	.macro LSWX rt, ra, rb
	.long (31 << 26) | (\rt << 21) | (\ra << 16) | (\rb << 11) | (533 << 1)
	.endm
	.macro STSWX rs, ra, rb
	.long (31 << 26) | (\rs << 21) | (\ra << 16) | (\rb << 11) | (661 << 1)
	.endm

	/* H unmapped: its PTE cleared and the tlb flushed (data translation on:
	 * DBAT0 maps the HTAB 1:1) */
	.macro UNMAP_H
	LI32 4, PTEG_H
	li 5, 0
	stw 5, 0(4)
	sync
	tlbie 11
	sync
	.endm

	/* the next exception is H's DSI: map H and retry the instruction */
	.macro ARM
	EXPECT map_h
	.endm

	/* the HTAB, cleared */
	LI32 3, 0x100000
	li 4, 2048
	mtctr 4
1:	dcbz 0, 3
	addi 3, 3, 32
	bdnz 1b
	LI32 3, 0x00100000
	mtspr SDR1, 3

	/* SR n = Kp | n */
	li 5, 0
	LI32 4, 0x20000000
1:	slwi 3, 5, 28
	or 6, 4, 5
	mtsrin 6, 3
	addi 5, 5, 1
	cmpwi 5, 16
	blt 1b

	/* IBAT0/DBAT0: 0-8MB 1:1, Vs Vp, PP rw */
	li 3, 0xff
	mtspr IBAT0U, 3
	mtspr DBAT0U, 3
	li 3, 2
	mtspr IBAT0L, 3
	mtspr DBAT0L, 3

	/* G's PTE */
	LI32 3, 0x100080
	LI32 4, 0x00200002
	stw 4, 4(3)
	LI32 4, 0x80000180
	stw 4, 0(3)

	/* G and H's frames: word i of PA 0x200000.. is 0x5a000000 + i */
	LI32 3, 0x200000
	LI32 4, 0x5a000000
	li 5, 2048
	mtctr 5
1:	stw 4, 0(3)
	addi 3, 3, 4
	addi 4, 4, 1
	bdnz 1b
	sync

	LI32 10, 0x30001000	/* G */
	LI32 11, 0x30002000	/* H */
	li 9, 0			/* DSIs taken */

	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 1: lmw, 4 words in G, 8 in H (the fault on a word boundary) */
	ARM
	addi 3, 11, -16
	lmw 20, 0(3)
	CHECK 9, 1, 1
	CHECK 20, 0x5a0003fc, 2
	CHECK 24, 0x5a000400, 3
	UNMAP_H

	/* 2: stmw, 8 words in G, 4 in H */
	ARM
	addi 3, 11, -32
	stmw 20, 0(3)
	CHECK 9, 2, 4
	UNMAP_H

	/* 3: lswx, 23 bytes from 7 before H: the second word straddles the page
	 * (a split access whose second half faults) */
	ARM
	li 5, 23
	mtxer 5
	addi 3, 11, -7
	li 4, 0
	LSWX 14, 3, 4
	CHECK 9, 3, 5
	UNMAP_H

	/* 4: stswx, the same 23 bytes back, 5 before H */
	ARM
	li 5, 23
	mtxer 5
	addi 3, 11, -5
	li 4, 0
	STSWX 14, 3, 4
	CHECK 9, 4, 6
	UNMAP_H

	/* 5: lswx, 7 bytes from 4 before H: one word in G, the 3 tail bytes are
	 * H's first (lhz, then lbz) */
	ARM
	li 5, 7
	mtxer 5
	addi 3, 11, -4
	li 4, 0
	LSWX 14, 3, 4
	CHECK 9, 5, 7
	UNMAP_H

	/* 6: lswi, 32 bytes from 2 before H */
	ARM
	addi 3, 11, -2
	lswi 14, 3, 0
	CHECK 9, 6, 8
	UNMAP_H

	/* 7: stswi, 13 bytes from 9 before H (tail byte in H) */
	ARM
	addi 3, 11, -9
	stswi 14, 3, 13
	CHECK 9, 7, 9
	UNMAP_H

	/* 8: lswx with rB = the offset into H: 30 bytes at G's last 6 */
	ARM
	li 5, 30
	mtxer 5
	li 4, -6
	LSWX 14, 11, 4
	CHECK 9, 8, 10

	PASS

	/* H's DSI (real mode, handler state): check it, map H, retry */
map_h:
	CHECK 30, 0x300, 20
	rlwinm 25, 27, 0, 0, 19
	CHECK 25, 0x30002000, 21
	addi 9, 9, 1
	LI32 24, PTEG_H
	LI32 25, 0x00201002
	stw 25, 4(24)
	LI32 25, 0x80000180
	stw 25, 0(24)
	sync
	mtspr SRR0, 29
	mtspr SRR1, 28
	rfi
