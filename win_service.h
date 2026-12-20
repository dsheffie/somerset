/* from electric-vlasic arm/common/win_service.h (f5a3a52, same author), plus Kodiak's NACK */
#ifndef __WIN_SERVICE_H__
#define __WIN_SERVICE_H__
/* ARM side of the I/O window (rtl/common/arm_window.sv), shared by both
 * Electric Vlasic platforms.
 *
 * ONE source for the board program and the co-sim testbench (as Kodiak's
 * win_service.h), so co-simulation runs exactly the code the ARM runs.  The PL
 * turns every uncached access the core makes into a 16-byte record in the
 * capture ring; this drains the ring in order into the board model and answers
 * READ records, which the PL holds the core for.
 *
 * Record (LE): [13:0] recno[13:0] (records are numbered 1, 2, 3, ...), [54:14]
 * pa[43:3] (the quadword), [62:55] byte mask (lane i = the byte at pa + i),
 * [63] type (0 STORE, 1 READ), [127:64] lanes 0-7 (store data).  Record n
 * lives in slot (n-1) mod WIN_N; prod (records written) is at staging
 * +WIN_PROD; cons is ours, doorbelled after each record.  The answer:
 * WIN_DB_ANS_LO = lanes 0-3, WIN_DB_ANS_HI = lanes 4-7, then WIN_DB_ANS_SEQ =
 * {retry, recno[13:0]}.
 *
 * NACK (retry, Kodiak's win_service.h): while the core waits for a held READ,
 * its L2 cannot take a snoop, so a DMA that must snoop would wait for the core
 * while the core waits for us.  The snoop's wait loop calls win_nack_held():
 * the held load is answered "retry" (no data), the L2 serves the snoop and then
 * re-issues the load as a new record; the NACKed record is dropped unperformed
 * when the ring reaches it, so a read with side effects happens once.
 *
 * The board sees one naturally aligned little-endian access of 1, 2, 4 or 8
 * bytes per record (axpcore issues nothing else uncached), at the whole
 * physical address the core issued. */
#include <cstdint>
#include <cstdio>
#include <cstring>

enum {
  WIN_DB_ANS_LO = 0x20, WIN_DB_ANS_HI = 0x21, WIN_DB_ANS_SEQ = 0x22, WIN_DB_CONS = 0x23,
};
static const uint32_t WIN_STG_PA = 0x1e000000u;   /* the staging region in the FPGA's DRAM window */
static const uint32_t WIN_RING   = 0x200000;      /* staging offset of the capture ring */
static const uint32_t WIN_N      = 65536;
static const uint32_t WIN_PROD   = 0x00060;

/* store barrier before a doorbell, load barrier after reading the PL's prod */
static inline void win_wmb(void) {
#if defined(__aarch64__)
  asm volatile("dsb st" ::: "memory");
#else
  __sync_synchronize();
#endif
}
static inline void win_rmb(void) {
#if defined(__aarch64__)
  asm volatile("dsb ld" ::: "memory");
#else
  __sync_synchronize();
#endif
}

struct win_dev_t {
  void *ctx;
  uint64_t (*read)(void *ctx, uint64_t pa, uint32_t bytes);
  void (*write)(void *ctx, uint64_t pa, uint64_t v, uint32_t bytes);
};

static const uint32_t WIN_ANS_RETRY = 1u << 30;

struct win_svc_t {
  volatile uint8_t *stg;     /* the staging region */
  void (*doorbell)(void *ctx, uint32_t reg, uint32_t v);
  void *db_ctx;
  win_dev_t dev;
  uint32_t cons;             /* ARM-owned: records consumed */
  uint32_t cur;              /* {1, recno[13:0]} of the record being served, 0 none (recno 0 is a record) */
  /* NACKed recnos[13:0] not yet reached in the ring, oldest first: increasing,
   * and the ring is drained in order, so a FIFO the size of the ring holds them */
  uint32_t nackq[WIN_N];
  uint32_t nq_head, nq_tail;
  uint64_t stores, reads, bad_records, nacks, skipped;
};

/* held = the PL's held-load register, {pending, recno[30:0]} (S00 read 0x21;
 * kansas_soc win_pend, win_pend_seq): NACK that load, unless it is the record
 * being served (that one we answer) */
static inline void win_nack_held(win_svc_t *w, uint32_t held) {
  if(not (held >> 31)) {
    return;
  }
  const uint32_t recno = held & 0x3fff;
  if((recno | (1u << 31)) == w->cur) {
    return;
  }
  if((w->nq_tail != w->nq_head) and (w->nackq[(w->nq_tail - 1) & (WIN_N - 1)] == recno)) {
    return;   /* already NACKed (the PL clears its held flag a cycle later) */
  }
  if(w->nq_tail - w->nq_head == WIN_N) {
    fprintf(stderr, "win: NACK queue full\n");
    ++w->bad_records;
    return;
  }
  w->nackq[w->nq_tail++ & (WIN_N - 1)] = recno;
  w->doorbell(w->db_ctx, WIN_DB_ANS_SEQ, recno | WIN_ANS_RETRY);
  ++w->nacks;
}

static inline void win_init(win_svc_t *w, volatile uint8_t *stg,
			    void (*doorbell)(void *, uint32_t, uint32_t), void *db_ctx,
			    win_dev_t dev) {
  memset(w, 0, sizeof(*w));
  w->stg = stg;
  w->doorbell = doorbell;
  w->db_ctx = db_ctx;
  w->dev = dev;
}

static inline uint32_t win_rd32(const win_svc_t *w, uint32_t off) {
  return *reinterpret_cast<volatile const uint32_t*>(w->stg + off);
}

/* the next record is a load that was not NACKed: its address */
static inline bool win_peek_read(const win_svc_t *w, uint64_t *pa) {
  if(win_rd32(w, WIN_PROD) == w->cons) {
    return false;
  }
  win_rmb();
  const uint32_t rec = WIN_RING + 16 * (w->cons & (WIN_N - 1));
  const uint64_t h = static_cast<uint64_t>(win_rd32(w, rec)) |
    (static_cast<uint64_t>(win_rd32(w, rec + 4)) << 32);
  const uint32_t mask = static_cast<uint32_t>((h >> 55) & 0xff);
  if(not (h >> 63) or (mask == 0) or
     ((w->nq_tail != w->nq_head) and (w->nackq[w->nq_head & (WIN_N - 1)] == (h & 0x3fff)))) {
    return false;
  }
  *pa = (((h >> 14) & ((1ULL << 41) - 1)) << 3) + __builtin_ctz(mask);
  return true;
}
/* that load is no longer to be NACKed: its read has side effects and has begun */
static inline void win_hold(win_svc_t *w) {
  w->cur = ((w->cons + 1) & 0x3fff) | (1u << 31);
}

/* serve the next record, if one is published; false when the ring is empty */
static inline bool win_service_one(win_svc_t *w) {
  const uint32_t prod = win_rd32(w, WIN_PROD);
  if(prod == w->cons) {
    return false;
  }
  win_rmb();
  const uint32_t rec = WIN_RING + 16 * (w->cons & (WIN_N - 1));
  const uint64_t h = static_cast<uint64_t>(win_rd32(w, rec)) |
    (static_cast<uint64_t>(win_rd32(w, rec + 4)) << 32);
  uint64_t lanes = static_cast<uint64_t>(win_rd32(w, rec + 8)) |
    (static_cast<uint64_t>(win_rd32(w, rec + 12)) << 32);
  const uint32_t recno = static_cast<uint32_t>(h & 0x3fff);
  const uint64_t qw = ((h >> 14) & ((1ULL << 41) - 1)) << 3;
  const uint32_t mask = static_cast<uint32_t>((h >> 55) & 0xff);
  const uint32_t type = static_cast<uint32_t>(h >> 63);
  const uint32_t off = (mask == 0) ? 0 : static_cast<uint32_t>(__builtin_ctz(mask));
  const uint32_t bytes = static_cast<uint32_t>(__builtin_popcount(mask));
  const bool aligned = (mask != 0) and ((mask >> off) == ((1u << bytes) - 1)) and
    ((bytes == 1) or (bytes == 2) or (bytes == 4) or (bytes == 8)) and ((off % bytes) == 0);
  if((recno != ((w->cons + 1) & 0x3fff)) or not(aligned)) {
    fprintf(stderr, "win: bad record %016llx in slot %u (expected recno %u)\n",
	    static_cast<unsigned long long>(h), w->cons & (WIN_N - 1), (w->cons + 1) & 0x3fff);
    ++w->bad_records;
  }
  if((w->nq_tail != w->nq_head) and (w->nackq[w->nq_head & (WIN_N - 1)] == recno)) {
    /* NACKed: the core re-issued it as a later record */
    ++w->nq_head;
    ++w->skipped;
    ++w->cons;
    w->doorbell(w->db_ctx, WIN_DB_CONS, w->cons);
    return true;
  }
  w->cur = recno | (1u << 31);
  const uint64_t pa = qw + off;
  const uint64_t vmask = (bytes == 8) ? ~0ULL : ((1ULL << (8 * bytes)) - 1);
  if(type == 0) {
    w->dev.write(w->dev.ctx, pa, (lanes >> (8 * off)) & vmask, bytes);
    ++w->stores;
  }
  else {
    lanes = (w->dev.read(w->dev.ctx, pa, bytes) & vmask) << (8 * off);
    ++w->reads;
    w->doorbell(w->db_ctx, WIN_DB_ANS_LO, static_cast<uint32_t>(lanes));
    w->doorbell(w->db_ctx, WIN_DB_ANS_HI, static_cast<uint32_t>(lanes >> 32));
    win_wmb();
    w->doorbell(w->db_ctx, WIN_DB_ANS_SEQ, recno);
  }
  w->cur = 0;
  ++w->cons;
  w->doorbell(w->db_ctx, WIN_DB_CONS, w->cons);
  return true;
}

#endif
