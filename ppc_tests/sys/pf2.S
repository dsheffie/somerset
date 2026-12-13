/* pf2.S (ppc_iss -s): page-walk faults interleaved under speculation.
 *
 * A dtlb miss parks its request at port 2 for its walk, and the walk's verdict
 * goes to that request (l1d.sv r_park).  This makes faulting and refilling walks
 * meet: every iteration flushes the TLB (tlbie, all entries in the RTL), then
 * issues back to back, independent: a load from a mapped page G, accesses to
 * two pages with no PTE (A and B, the order alternating), and G again.  G's walk
 * refills and its load completes; the A and B walks fault, and only the oldest
 * of the two may trap (a DSI with DAR = its page).  A shared fault entry had to
 * keep these from wiping each other's verdict (the Kodiak nf_fill livelock).
 * Half the iterations lead with a store to the faulting page.
 *
 * Hashes (HTAB 64KB at 0x100000, SR n = Kp | VSID n, as mmu.S):
 *   G EA 0x30001000  VSID 3 pi 1  hash 2  PTEG 0x100080 slot 0 -> PA 0x200000 rw
 *   A EA 0x30003000  VSID 3 pi 3  hash 0 / 0x7ffff: no PTE
 *   B EA 0x30006000  VSID 3 pi 6  hash 5 / 0x7fffa: no PTE */
#include "sys.inc"

	.set ITERS, 64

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

	/* G's PTE, and the words its loads should see */
	LI32 3, 0x100080
	LI32 4, 0x00200002
	stw 4, 4(3)
	LI32 4, 0x80000180
	stw 4, 0(3)
	LI32 3, 0x200000
	LI32 4, 0x600d0000
	stw 4, 0(3)
	LI32 4, 0x600d0004
	stw 4, 4(3)
	sync

	LI32 10, 0x30001000	/* G */
	LI32 11, 0x30003000	/* A */
	LI32 12, 0x30006000	/* B */
	li 20, 0		/* iteration */

	MTMSR MSR_ME | MSR_IR | MSR_DR

loop:
	/* the first faulting page in program order: A on even iterations */
	andi. 21, 20, 1
	mr 13, 11
	mr 14, 12
	beq 2f
	mr 13, 12
	mr 14, 11
2:	tlbie 10
	sync
	li 5, 0
	EXPECT 1f
	andi. 21, 20, 2
	bne 3f
	lwz 5, 0(10)		/* G: walks and refills */
	lwz 6, 0(13)		/* the first fault: this one traps */
	lwz 7, 0(14)		/* the other page: walks and faults, flushed */
	lwz 8, 4(10)
	FAIL 1
3:	lwz 5, 0(10)
	stw 5, 0(13)		/* a store to the first faulting page */
	lwz 7, 0(14)
	lwz 8, 4(10)
	FAIL 2
1:	CHECK 30, 0x300, 3
	cmpw 27, 13		/* DAR: the first faulting page */
	beq 4f
	FAIL 4
4:	CHECK 5, 0x600d0000, 5
	MTMSR MSR_ME | MSR_IR | MSR_DR
	addi 20, 20, 1
	cmpwi 20, ITERS
	blt loop

	PASS
