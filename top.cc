#include "top.hh"
#if VM_TRACE
#include "verilated_vcd_c.h"
#endif
#include "uart16550.hh"
#ifdef KANSAS_SOC
#include "mac_board.hh"
#include "win_service.h"
#include "dbdma_rtl.hh"
#include "gc_rtl.hh"
#include "scsi_rtl.hh"
#include "sysboard.hh"
#endif
#include <cstring>
#include <deque>
#include <set>
#include <map>
#include <vector>
#include <algorithm>

/* somerset (32-bit PowerPC) Verilator testbench: bare metal, no devices.
 * s = the architectural state the RTL's retire stream writes back (and the
 * memory image the RTL's memory port serves); ss = the checker ISS
 * (interpret.cc), stepped once per retired instruction.  The run ends when the
 * RTL halts in error mode (any fault: `sc', an illegal or not-yet-implemented
 * instruction); the ISS must halt at the same pc with the same
 * memory.  The SPARC testbench (devices, checkpoints, snoop storms) is in
 * superdupersparc's top.cc.
 *
 * --user: Linux ppc32 user programs (static glibc).  An `sc' halts the RTL;
 * the ISS runs the syscall once (the checker's ss, or s without the checker)
 * and the bytes it wrote are copied into the RTL's memory -- so the halt writes
 * back and invalidates the L1D and L2 first (FLUSH_FOR_HALT) when the syscall
 * may write guest memory, and skips that otherwise (halt_no_flush).  The RTL
 * then runs a return stub written for this syscall (below), which sets r3 and
 * CR0 (SO = error) and halts again, and resumes at the program's sc + 4.  The
 * process entry state (r1, r3-r7: loadelf.cc setup_user_stack) gets in through
 * the entry stub, which loads r1-r31 and halts.  The checker skips the stubs'
 * retirements. */

bool globals::enClockFuncts = false;
uint64_t globals::cycle = 0;
bool globals::trace_retirement = false;
bool globals::trace_fp = false;
bool globals::report_syscalls = false;

static state_t *s = nullptr;
static state_t *ss = nullptr;

/* --user: the stubs, outside any user mapping; the checker skips every pc at
 * or above STUB_REGION (the ISS never runs them):
 *   ENTRY_STUB, once at the start: lmw r1, -0x7e00(0) (ENTRY_SLOT); sc
 *   a syscall's return stub, written for each one at the next RET_STUB_STRIDE
 *   slot of [STUB_REGION, RET_STUB_TOP): lis r3, CR0 << 12; mtcrf 0x80, r3;
 *   lis r3, hi; ori r3, r3, lo; sc.  The result rides in the immediates and
 *   the address is new, so no cache holds a stale copy when the halts skip the
 *   flush; the stride keeps a next-line prefetch off the next stub (by the
 *   wrap, a million stubs later, every old line is long gone). */
static const uint32_t STUB_REGION = 0xe0000000u;
static const uint32_t RET_STUB_TOP = 0xff000000u;
static const uint32_t RET_STUB_STRIDE = 512;
static const uint32_t ENTRY_STUB = 0xffff8010u;
static const uint32_t ENTRY_SLOT = 0xffff8200u;        /* r1-r31 */
static const uint32_t SC_INSN = 0x44000002u;

static void put_word(sparse_mem *m, uint32_t a, uint32_t v) {
  m->set<uint32_t>(a, __builtin_bswap32(v));
}

/* ---- checker mirrors of the registers that do not leave through the retire
 * ports: the flag registers (CR fields: exec.sv flag_prf_wr, core.sv
 * flag_rrat_wr), XER's CA and {SO, OV} files (xer_prf_wr, xer_rrat_wr) and the FP registers (fp_regfile.sv, core.sv) ---- */
/* --system with the checker: the RTL's device loads (uncached, performed once
 * each, at the ROB head, in program order), byte k of the line at by[k]; the
 * ISS's device loads take them in the same order */
struct dev_ld_t {
  uint32_t la = 0;
  uint32_t mask = 0;
  uint8_t by[16] = {0};
  /* KANSAS_SOC: a VRAM load, seen at its DDR offset: only the offset within the
   * line is known */
  bool any_line = false;
};
static std::deque<dev_ld_t> g_dev_ld;
/* the record the last device load took its bytes from: the ISS's byte-by-byte
 * page-crossing access (io_ld_cont) continues it within its line */
static dev_ld_t g_dev_cur;
static uint64_t dev_ld_replay(uint32_t pa, uint32_t size) {
  const bool cont = ss->io_ld_cont and ((pa & 15) != 0);
  if(not cont and g_dev_ld.empty()) {
    fprintf(stderr, "checker: ISS device load at %08x (size %u) with no RTL device load\n", pa, size);
    ss->brk = true;
    ss->error_mode = true;
    return 0;
  }
  if(not cont) {
    g_dev_cur = g_dev_ld.front();
    g_dev_ld.pop_front();
  }
  dev_ld_t &r = g_dev_cur;
  uint64_t v = 0;
  for(uint32_t i = 0; i < size; i++) {
    /* a load that crosses the line (a word-aligned lfd at offset 12) is the
     * RTL's two accesses, one per line: its bytes past the line are the next
     * record's */
    if((i != 0) and (((pa + i) & 15) == 0)) {
      if(g_dev_ld.empty()) {
	fprintf(stderr, "checker: ISS device load at %08x (size %u) crosses the line, the RTL's does not\n", pa, size);
	ss->brk = true;
	ss->error_mode = true;
	return 0;
      }
      r = g_dev_ld.front();
      g_dev_ld.pop_front();
    }
    const uint32_t b = r.any_line ? ((pa + i) & 15) : (pa + i - r.la);
    if(b >= 16 or not ((r.mask >> b) & 1)) {
      fprintf(stderr, "checker: ISS device load at %08x (size %u) is not the RTL's (line %08x mask %04x)\n",
	      pa, size, r.la, r.mask);
      ss->brk = true;
      ss->error_mode = true;
      return 0;
    }
    v = (v << 8) | r.by[b];
  }
  return v;
}

#ifdef KANSAS_SOC
/* ---- the Mac SoC (kansas_soc.sv, verilated as Vcore_l1d_l1i): lane 0 is the
 * FPGA's DDR (guest RAM, the ROM image, Control's VRAM), lane 1 the window's
 * staging region, and the ARM's own servicer (win_service.h) drains the
 * window's records into the board model -- s->mac, on the RTL's side; the
 * checker ISS has no board and replays the RTL's device loads ---- */
static Vcore_l1d_l1i *g_tb = nullptr;
static bool g_dev_ld_on = false;
static const uint32_t ROM_DDR = 0x10000000u;    /* kansas_soc.sv's ROM_DDR */
static const uint32_t VRAM_DDR = 0x18000000u;   /* and VRAM_DDR */
static const uint32_t ROM_PA = 0xffc00000u;     /* where the board loads the ROM */
static const uint32_t RAM_SIZE = 0x10000000u;   /* machine.vh PPC_RAM_TOP: DDR 0 up */
/* --sys: the minimal board instead of the Mac (Linux, sysboard.hh) */
static sysboard_t *g_sysb = nullptr;
static const uint32_t STG_SIZE = 16u << 20;
static uint8_t *g_stg = nullptr;
/* sound out's capture ring (kansas gc_sound.sv): DDR 0x1d000000, 16 MB */
static const uint32_t SND_CAP_PA = 0x1d000000u, SND_CAP_SIZE = 16u << 20;
static uint8_t *g_snd_cap = nullptr;
static bool g_snd_rtl = false;   /* sound out is the RTL's too (not --snd-model) */
static win_svc_t g_win;
static int g_l1_st = 0;   /* lane 1: 0 idle, 1 answer, 2 wait for valid to drop */

/* inbound DMA coherence (superdupersparc's top.cc): the board's DMA write to
 * RAM is queued per 16-byte line; each line is snooped out of the RTL's caches
 * (l2.sv snoop_req, WBINV: a dirty copy written back, both levels and the L1I
 * invalidated) and only then do the DMA bytes land in the image.  Until the
 * queue drains the ARM services no window record and holds the interrupt, so
 * the CPU cannot see a DMA complete (polled or interrupted) before its data
 * has landed.  The checker's memory takes the bytes at once (dma_mirror). */
struct dma_line_t {
  uint32_t line = 0;
  uint8_t data[16] = {0};
  uint16_t mask = 0;
};
static std::deque<dma_line_t> g_dma_lines;
static bool g_snoop_req = false, g_snoop_busy = false;
static uint64_t g_snoops = 0, g_out_snoops = 0;
/* outbound: a DMA engine's read of RAM waits (mac_board_t::dma_rd_ready)
 * until each line of it has been snooped (WBINV, no data) since it asked */
static std::set<uint32_t> g_out_pending, g_out_clean;
static bool kansas_dma_rd_ready(uint32_t a, uint32_t len) {
  bool ready = true;
  for(uint32_t l = a & ~15u; l < a + len; l += 16) {
    if(g_out_clean.count(l)) {
      continue;
    }
    ready = false;
    if(not g_out_pending.count(l)) {
      dma_line_t d;
      d.line = l;
      g_dma_lines.push_back(d);
      g_out_pending.insert(l);
      ++g_out_snoops;
    }
  }
  if(ready) {
    for(uint32_t l = a & ~15u; l < a + len; l += 16) {
      g_out_clean.erase(l);
    }
  }
  return ready;
}
static void kansas_dma_wr(uint32_t a, uint8_t v) {
  if(g_dma_lines.empty() or (g_dma_lines.back().line != (a & ~15u))) {
    dma_line_t l;
    l.line = a & ~15u;
    g_dma_lines.push_back(l);
  }
  dma_line_t &l = g_dma_lines.back();
  l.data[a & 15] = v;
  l.mask |= static_cast<uint16_t>(1u << (a & 15));
}
/* before the clock edge: offer the next line's snoop */
static void snoop_drive() {
  if(not g_snoop_req and not g_snoop_busy and not g_dma_lines.empty()) {
    g_tb->snoop_req_valid = 1;
    g_tb->snoop_req_addr = g_dma_lines.front().line;
    g_tb->snoop_req_wbinv = 1;
    g_snoop_req = true;
  }
}
/* after the clock edge: the L2 took it / finished it (then the bytes land) */
static void snoop_sample() {
  if(g_snoop_req and g_tb->snoop_req_ack) {
    g_tb->snoop_req_valid = 0;
    g_snoop_req = false;
    g_snoop_busy = true;
  }
  if(g_snoop_busy and g_tb->snoop_done) {
    const dma_line_t &l = g_dma_lines.front();
    for(uint32_t k = 0; k < 16; k++) {
      if((l.mask >> k) & 1) {
	s->mem.set<uint8_t>(l.line + k, l.data[k]);
      }
    }
    if(g_out_pending.erase(l.line)) {
      g_out_clean.insert(l.line);
    }
    g_dma_lines.pop_front();
    g_snoop_busy = false;
    ++g_snoops;
  }
}

/* Curio's DBDMA channel in RTL (dbdma_engine.sv, dbdma_rtl.hh): like a queued
 * DMA line above, while it is busy no window record is served and the
 * interrupt is held, and the window's held load is NACKed for its snoops */
static dbdma_rtl_t *g_dma_rtl = nullptr;
static bool dma_rtl_busy() {
  return g_dma_rtl and g_dma_rtl->busy();
}
static dbdma_hw_t dma_rtl_hw() {
  dbdma_hw_t hw;
  hw.cmd = [](uint32_t data, uint32_t cmd) {
    g_tb->dma_cmd_data = data;
    g_tb->dma_cmd = cmd;
  };
  hw.stat = [](int i) -> uint32_t {
    switch(i)
      {
      case 0: return g_tb->dma_stat0;
      case 1: return g_tb->dma_stat1;
      case 2: return g_tb->dma_stat2;
      case 3: return g_tb->dma_stat3;
      case 4: return g_tb->dma_stat4;
      default: return g_tb->dma_stat5;
      }
  };
  hw.in = g_stg + DMA_STG_IN;
  hw.out = g_stg + DMA_STG_OUT;
  return hw;
}

/* Grand Central's interrupt controller in RTL (gc_intc.sv, gc_rtl.hh).  The
 * ARM's writes to the SoC then go through one queue, a write per cycle: the
 * controller must see what a record did before the record is consumed */
static gc_rtl_t *g_gc_rtl = nullptr;
enum {AXI_GC_BASE = 0x100, AXI_GC_DATA, AXI_GC_CMD, AXI_DMA_DATA, AXI_DMA_CMD, AXI_SCSI_ANS, AXI_SCSI_CTL};
static std::deque<std::pair<uint32_t, uint32_t>> g_axi_wr;
static uint64_t g_gc_lds = 0, g_gc_sts = 0, g_sc_lds = 0, g_sc_sts = 0;
static gc_hw_t gc_rtl_hw() {
  gc_hw_t hw;
  hw.cmd = [](uint32_t data, uint32_t cmd) {
    g_axi_wr.push_back({AXI_GC_DATA, data});
    g_axi_wr.push_back({AXI_GC_CMD, cmd});
  };
  hw.stat = [](int i) -> uint32_t {
    return (i == 0) ? g_tb->gc_events : (i == 1) ? g_tb->gc_mask : g_tb->gc_levels;
  };
  hw.base = [](uint32_t base) {
    g_axi_wr.push_back({AXI_GC_BASE, base});
  };
  hw.dma_pending = []() {
    return not g_dma_lines.empty() or dma_rtl_busy();
  };
  return hw;
}

/* Curio's 53C94 and its channel in RTL (curio_scsi.sv, scsi_rtl.hh) */
static scsi_rtl_t *g_scsi = nullptr;
static scsi_hw_t scsi_rtl_hw() {
  scsi_hw_t hw;
  hw.cmd = [](uint32_t data, uint32_t cmd) {
    g_axi_wr.push_back({AXI_DMA_DATA, data});
    g_axi_wr.push_back({AXI_DMA_CMD, cmd});
  };
  hw.ack = []() -> uint32_t {
    return g_tb->scsi_ack;
  };
  hw.ack_data = []() -> uint32_t {
    return g_tb->scsi_ack_data;
  };
  hw.req = []() -> uint32_t {
    return g_tb->scsi_req;
  };
  hw.ans = [](uint32_t v) {
    g_axi_wr.push_back({AXI_SCSI_ANS, v});
  };
  hw.ctl = [](uint32_t v) {
    g_axi_wr.push_back({AXI_SCSI_CTL, v});
  };
  hw.stat = dma_rtl_hw().stat;
  hw.in = g_stg + DMA_STG_IN;
  hw.out = g_stg + DMA_STG_OUT;
  hw.snd = g_snd_rtl;
  return hw;
}

/* lane 0: the byte at a DDR offset */
static uint8_t *ddr_byte(uint32_t a) {
  if((a - WIN_STG_PA) < STG_SIZE) {
    return g_stg + (a - WIN_STG_PA);
  }
  if((a - SND_CAP_PA) < SND_CAP_SIZE) {
    if(g_snd_cap == nullptr) {
      g_snd_cap = new uint8_t[SND_CAP_SIZE]();
    }
    return g_snd_cap + (a - SND_CAP_PA);
  }
  if(a < RAM_SIZE) {
    return s->mem.mem + a;
  }
  if((a - ROM_DDR) < (4u << 20)) {
    return s->mem.mem + ROM_PA + (a - ROM_DDR);
  }
  if(s->mac and ((a - VRAM_DDR) < (4u << 20))) {
    return s->mac->soc_vram() + (a - VRAM_DDR);
  }
  fprintf(stderr, "kansas_soc: lane 0 access at DDR offset %08x\n", a);
  abort();
}

/* lane 1: the window's staging writes (16B under the mask, or a 64B burst),
 * answered the cycle after, then valid drops before the next */
static void lane1_step() {
  g_tb->mem2_rsp_valid = 0;
  if((g_l1_st == 0) and g_tb->mem2_req_valid) {
    const uint32_t pa = g_tb->mem2_req_addr;
    const int op = g_tb->mem2_req_opcode;
    const uint8_t *d = reinterpret_cast<const uint8_t*>(g_tb->mem2_req_store_data);
    if((pa < WIN_STG_PA) or ((pa - WIN_STG_PA + 64) > STG_SIZE) or ((op != 6) and (op != 7))) {
      fprintf(stderr, "kansas_soc: lane 1 opcode %d at %08x\n", op, pa);
      abort();
    }
    uint8_t *p = g_stg + (pa - WIN_STG_PA);
    for(int i = 0; i < ((op == 6) ? 64 : 16); i++) {
      if((op == 6) or ((g_tb->mem2_req_mask >> i) & 1)) {
	p[i] = d[i];
      }
    }
    g_l1_st = 1;
  }
  else if(g_l1_st == 1) {
    g_tb->mem2_rsp_valid = 1;
    g_l1_st = 2;
  }
  else if((g_l1_st == 2) and not g_tb->mem2_req_valid) {
    g_l1_st = 0;
  }
}

static void axi_write(uint32_t reg, uint32_t v) {
  switch(reg)
    {
    case WIN_DB_ANS_LO: g_tb->win_ans_lo = v; break;
    case WIN_DB_ANS_HI: g_tb->win_ans_hi = v; break;
    case WIN_DB_ANS_SEQ: g_tb->win_ans_seq = v; break;
    case WIN_DB_CONS: g_tb->win_cons = v; break;
    case AXI_GC_BASE: g_tb->gc_base = v; break;
    case AXI_GC_DATA: g_tb->gc_cmd_data = v; break;
    case AXI_GC_CMD: g_tb->gc_cmd = v; break;
    case AXI_DMA_DATA: g_tb->dma_cmd_data = v; break;
    case AXI_DMA_CMD: g_tb->dma_cmd = v; break;
    case AXI_SCSI_ANS: g_tb->scsi_ans = v; break;
    case AXI_SCSI_CTL: g_tb->scsi_ctl = v; break;
    default: abort();
    }
}
static void axi_step() {
  if(not g_axi_wr.empty()) {
    axi_write(g_axi_wr.front().first, g_axi_wr.front().second);
    g_axi_wr.pop_front();
  }
}
static void win_doorbell(void *, uint32_t reg, uint32_t v) {
  if(g_gc_rtl or g_scsi) {
    g_axi_wr.push_back({reg, v});
  }
  else {
    axi_write(reg, v);
  }
}
/* after the clock edge: a register access gc_intc or curio_scsi served.  The
 * checker replays the load, as the window's */
static void dev_cpu_sample() {
  if(not g_tb->dev_cpu_done) {
    return;
  }
  const bool gc = (g_tb->dev_cpu_addr & 0x1ffffu) == 0x20;
  if(g_tb->dev_cpu_store) {
    ++(gc ? g_gc_sts : g_sc_sts);
    return;
  }
  ++(gc ? g_gc_lds : g_sc_lds);
  if(g_dev_ld_on) {
    dev_ld_t rec;
    rec.la = g_tb->dev_cpu_addr & ~15u;
    rec.mask = g_tb->dev_cpu_mask;
    const uint32_t v = g_tb->dev_cpu_rdata;
    for(uint32_t o = 0; o < 16; o += 4) {
      memcpy(rec.by + o, &v, 4);
    }
    g_dev_ld.push_back(rec);
  }
}
/* a record's lanes are in address order; the board's values are big-endian */
static uint64_t win_dev_read(void *, uint64_t pa, uint32_t bytes) {
  const uint32_t a = static_cast<uint32_t>(pa);
  const uint64_t v = g_sysb ? g_sysb->ld(a, bytes) : s->mac->ld(a, bytes);
  dev_ld_t rec;
  rec.la = a & ~15u;
  uint64_t le = 0;
  for(uint32_t i = 0; i < bytes; i++) {
    const uint8_t by = static_cast<uint8_t>(v >> (8 * (bytes - 1 - i)));
    rec.by[(a & 15) + i] = by;
    rec.mask |= 1u << ((a & 15) + i);
    le |= static_cast<uint64_t>(by) << (8 * i);
  }
  if(g_dev_ld_on) {
    g_dev_ld.push_back(rec);
  }
  return le;
}
static void win_dev_write(void *, uint64_t pa, uint64_t v, uint32_t bytes) {
  uint64_t be = 0;
  for(uint32_t i = 0; i < bytes; i++) {
    be = (be << 8) | ((v >> (8 * i)) & 0xff);
  }
  if(g_sysb) {
    g_sysb->st(static_cast<uint32_t>(pa), bytes, be);
  }
  else {
    s->mac->st(static_cast<uint32_t>(pa), bytes, be);
  }
}
#endif

static uint32_t g_flag_prf[64] = {0};
static uint32_t g_flag_rrat[8] = {0, 1, 2, 3, 4, 5, 6, 7};
static uint32_t g_xer_prf[2][64] = {{0}};   /* [0] CA, [1] {SO, OV} */
static uint32_t g_xer_rrat[2] = {0, 0};
static uint64_t g_rtl_fp_prf[1024] = {0};
static uint32_t g_rtl_fpscr = 0;   /* exec.sv's committed FPSCR */
static uint32_t g_rtl_fp_rrat[32] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
				     16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31};

/* --system: core.sv's committed OEA state (rtl_oea_state, OEA_WORDS words in
 * oea_vec's layout) and the exceptions it took (rtl_exception: pc, vector) */
static const uint32_t OEA_WORDS = 60;
static const uint32_t OEA_CMP_WORDS = 52;   /* the PMU registers (52-59) are not compared */
static uint32_t g_rtl_oea[OEA_WORDS] = {0};
static bool g_rtl_oea_valid = false;
static std::vector<std::pair<uint32_t, uint32_t>> g_rtl_exc;
/* -s: the minimal board's interrupt timer: the cycle ext_irq rises (~0: off) */
static uint64_t g_irq_deadline = ~0ull;
/* --ff: the state the RTL resumes from, and the instructions run before it */
static const state_t *g_ckpt = nullptr;
static uint64_t g_ff_base = 0;

/* --ff: hand the fast-forwarded ISS state (s, RAM sm0) to the RTL (g_ckpt, at
 * reset) and the checker (ss, sm1), and seed the checker's mirrors of the
 * flag, XER and FP files under the reset rename maps */
static void ff_handoff(state_t *s, state_t *ss, sparse_mem *sm0, sparse_mem *sm1, uint32_t ram_size) {
  s->resv_valid = false;
  ss->pc = s->pc;
  memcpy(ss->r, s->r, sizeof(s->r));
  memcpy(ss->f, s->f, sizeof(s->f));
  ss->fpscr = s->fpscr;
  ss->msr = s->msr;
  ss->srr0 = s->srr0;
  ss->srr1 = s->srr1;
  memcpy(ss->sprg, s->sprg, sizeof(s->sprg));
  ss->dar = s->dar;
  ss->dsisr = s->dsisr;
  ss->sdr1 = s->sdr1;
  memcpy(ss->sr, s->sr, sizeof(s->sr));
  memcpy(ss->ibat, s->ibat, sizeof(s->ibat));
  memcpy(ss->dbat, s->dbat, sizeof(s->dbat));
  ss->hid0 = s->hid0;
  ss->hid1 = s->hid1;
  ss->pir = s->pir;
  ss->ear = s->ear;
  ss->iabr = s->iabr;
  ss->dabr = s->dabr;
  ss->tb = s->tb;
  ss->dec = s->dec;
  ss->dec_pending = s->dec_pending;
  ss->icnt = s->icnt;
  memcpy(sm1->mem, sm0->mem, ram_size);
  /* the checker's mirrors of the flag, XER and FP files (reset maps) */
  for(uint32_t f = 0; f < 8; f++) {
    g_flag_prf[f] = s->r[AR_CR0 + f] & 0xf;
  }
  g_xer_prf[0][0] = s->r[AR_CA] & 1;
  g_xer_prf[1][0] = ((s->r[AR_XER] & XER_SO) ? 2 : 0) | ((s->r[AR_XER] & XER_OV) ? 1 : 0);
  for(uint32_t i = 0; i < 32; i++) {
    g_rtl_fp_prf[i] = s->f[i];
  }
  g_rtl_fpscr = s->fpscr;
  g_ckpt = s;
  g_ff_base = s->icnt;
  std::cout << "fast-forwarded " << s->icnt << " instructions on the ISS: resuming at pc " << std::hex
    	<< s->pc << " msr " << s->msr << std::dec << "\n";
}

static void oea_vec(const state_t *st, uint32_t v[OEA_WORDS]) {
  v[0] = st->msr;
  v[1] = st->srr0;
  v[2] = st->srr1;
  v[3] = st->dar;
  v[4] = st->dsisr;
  v[5] = st->sdr1;
  v[6] = st->dec;
  v[7] = static_cast<uint32_t>(st->tb);
  v[8] = static_cast<uint32_t>(st->tb >> 32);
  for(uint32_t i = 0; i < 4; i++) {
    v[9 + i] = st->sprg[i];
  }
  v[13] = st->hid0;
  v[14] = st->hid1;
  v[15] = st->pir;
  v[16] = st->ear;
  v[17] = st->iabr;
  v[18] = st->dabr;
  v[19] = st->dec_pending ? 1 : 0;
  for(uint32_t i = 0; i < 16; i++) {
    v[20 + i] = st->sr[i];
  }
  for(uint32_t i = 0; i < 4; i++) {
    v[36 + 2 * i] = st->ibat[i][0];
    v[37 + 2 * i] = st->ibat[i][1];
    v[44 + 2 * i] = st->dbat[i][0];
    v[45 + 2 * i] = st->dbat[i][1];
  }
  for(uint32_t i = 52; i < OEA_WORDS; i++) {
    v[i] = 0;
  }
}
static const char *oea_name(uint32_t i) {
  static const char *names[20] = {"msr", "srr0", "srr1", "dar", "dsisr", "sdr1", "dec", "tbl", "tbu",
				  "sprg0", "sprg1", "sprg2", "sprg3", "hid0", "hid1", "pir", "ear",
				  "iabr", "dabr", "dec_pending"};
  static char buf[16];
  if(i < 20) {
    return names[i];
  }
  if(i < 36) {
    snprintf(buf, sizeof(buf), "sr%u", i - 20);
  }
  else if(i < 52) {
    snprintf(buf, sizeof(buf), "%cbat%u%c", (i < 44) ? 'i' : 'd', ((i - 36) & 7) >> 1, (i & 1) ? 'l' : 'u');
  }
  else {
    snprintf(buf, sizeof(buf), "pmu%u", i - 52);
  }
  return buf;
}

extern "C" {
  void rtl_oea_state(const svBitVecVal *v) {
    for(uint32_t i = 0; i < OEA_WORDS; i++) {
      g_rtl_oea[i] = v[i];
    }
    g_rtl_oea_valid = true;
  }
  void rtl_exception(int pc, int vec) {
    g_rtl_exc.emplace_back(static_cast<uint32_t>(pc), static_cast<uint32_t>(vec));
  }
  void flag_prf_wr(int ptr, int data) {
    g_flag_prf[ptr & 63] = static_cast<uint32_t>(data);
  }
  void xer_prf_wr(int file, int ptr, int data) {
    g_xer_prf[file & 1][ptr & 63] = static_cast<uint32_t>(data);
  }
  void xer_rrat_wr(int file, int preg) {
    g_xer_rrat[file & 1] = static_cast<uint32_t>(preg);
  }
  void flag_rrat_wr(int arch, int preg) {
    if(arch >= 0 and arch < 8) {
      g_flag_rrat[arch] = static_cast<uint32_t>(preg);
    }
  }
  void fp_prf_wr(int ptr, long long data) {
    g_rtl_fp_prf[ptr & 1023] = static_cast<uint64_t>(data);
  }
  void fpscr_wr(int v) {
    g_rtl_fpscr = static_cast<uint32_t>(v);
  }
  void fp_rrat_wr(int arch, int preg) {
    g_rtl_fp_rrat[arch & 31] = static_cast<uint32_t>(preg);
  }

  /* checkpoint resume (--ff): the RTL seeds its registers at reset from the
   * fast-forwarded state, g_ckpt (rf4r2w loadprf, fp_regfile loadfpr, exec.sv
   * and core.sv ckpt_reg).  Without one, every register starts at its reset
   * value (0) on both sides */
  int have_checkpoint() {
    return g_ckpt != nullptr;
  }
  /* the integer PRF under the reset rename map (arch i -> preg i) */
  long long loadprf(int preg, int) {
    if(g_ckpt == nullptr or preg <= 0 or preg >= static_cast<int>(N_ARCH_REGS)) {
      return 0;
    }
    if((preg >= static_cast<int>(AR_CR0)) and (preg < static_cast<int>(AR_XER))) {
      return 0;   /* the CR fields and CA are flag registers (ckpt_reg) */
    }
    if(preg == static_cast<int>(AR_XER)) {
      return g_ckpt->r[AR_XER] & XER_BC_MASK;   /* the byte count; SO/OV/CA are files */
    }
    return g_ckpt->r[preg];
  }
  long long loadfpr(int regid) {
    return g_ckpt ? static_cast<long long>(g_ckpt->f[regid & 31]) : 0;
  }
  /* 0-51: oea_vec; 64-71: CR field 0-7; 72: CA; 73: {SO, OV}; 74: FPSCR;
   * 75: XER's byte count */
  int ckpt_reg(int id) {
    if(g_ckpt == nullptr) {
      return 0;
    }
    const uint32_t xer = g_ckpt->r[AR_XER];
    if(id >= 0 and id < static_cast<int>(OEA_CMP_WORDS)) {
      uint32_t v[OEA_WORDS];
      oea_vec(g_ckpt, v);
      return static_cast<int>(v[id]);
    }
    if(id >= 64 and id < 72) {
      return static_cast<int>(g_ckpt->r[AR_CR0 + (id - 64)] & 0xf);
    }
    switch(id)
      {
      case 72: return static_cast<int>(g_ckpt->r[AR_CA] & 1);
      case 73: return ((xer & XER_SO) ? 2 : 0) | ((xer & XER_OV) ? 1 : 0);
      case 74: return static_cast<int>(g_ckpt->fpscr);
      case 75: return static_cast<int>(xer & XER_BC_MASK);
      default: return 0;
      }
  }
  /* the SRMMU control register the RTL resets to: MBus mode, data cache on
   * (DE), MMU-off accesses cacheable (AC) -- the RTL caches only with them */
  int mmu_preload(int regid) { return (regid == 0) ? 0x8900 : 0; }
  /* mmu_ppc.sv: a walk set R in a PTE (a wrong-path walk too): the same word
   * into the ISS's memory, so the two match (the ISS sets R itself only for the
   * accesses it executes) */
  void mmu_set_ref(long long pte_pa, int pte) {
    if(ss != nullptr) {
      ss->mem.set<uint32_t>(static_cast<uint32_t>(pte_pa), __builtin_bswap32(static_cast<uint32_t>(pte)));
    }
  }
  void tlb_fill(int, int, int, int, int, int, int) {}
  void l1i_fill_chk(long long, int, int, int, int, int, int) {}

  /* debug / perf hooks the RTL calls: nothing to do here yet */
  void l2_line_log(int, unsigned long long, unsigned long long, unsigned long long, int, int) {}
  void l2_chk_log(unsigned long long, int, int, int, int, unsigned long long, unsigned long long) {}
  void wr_log(long long, int, unsigned long long, unsigned long long, int) {}
  void l1d_wb_log(unsigned long long, unsigned long long, unsigned long long) {}
  void rd_log(long long, unsigned long long, unsigned long long, int) {}
  void l1d_fill(unsigned long long, long long, unsigned long long, unsigned long long, unsigned long long) {}
  void l1d_cacheop(unsigned long long, long long, unsigned long long, int) {}
  void dirtydrop(unsigned long long, long long, unsigned long long, int) {}
  void topdown_cycle(int, int, int, int, int, int) {}
  void topdown_fetch(int, int, int) {}
  void topdown_uop(int, int) {}
  void topdown_retire_uop(int, long long, long long, long long, int, int) {}
}

void record_branches(int) {}
void record_faults(int) {}
void record_restart(int) {}
void record_ds_restart(int) {}
void record_l1d(int, int, int, int, int) {}
void report_exec(int, int, int, int, int, int, int, int, int, int, int) {}
void record_alloc(int, int, int, int, int, int, int, int, int) {}
void record_fetch(int, int, int, int, long long, long long, long long, long long, int, int) {}
/* pipetrace (--pipelog): each retired instruction's fetch/alloc/complete/retire
 * cycles plus the stage events the +define+PIPETRACE hooks in core/exec/l1d
 * post (pt_event, keyed by rob index: cleared at allocation, attached to the
 * record when pt_retire names the slot record_retirement is about to retire).
 * gen_html renders the log.  Only inside the --pipestart/--pipeend window of
 * retired instructions. */
static pipeline_logger *pl = nullptr;
static uint64_t pipestart = 0, pipeend = ~0UL, pt_insns_retired = 0;
namespace pt {
  static std::list<std::pair<uint64_t, char>> ev[64];
  static int cur = -1;
}
/* --bplog: one line per retired branch from l1i's bp_retire hook: pc, taken,
 * mispredicted, the retired history it saw, the speculative history its fetch
 * group's T1/T2 lookup used, the T1/T2 hits and indices (all hex) */
static FILE *g_bplog = nullptr;
extern "C" void bp_retire(int pc, int took, int fault, long long arch_hist, long long fetch_hist,
			  int t1_hit, int t2_hit, int t1_idx, int t2_idx) {
  if(g_bplog != nullptr) {
    fprintf(g_bplog, "%x %d %d %llx %llx %d %d %x %x\n", pc, took, fault,
	    static_cast<unsigned long long>(arch_hist), static_cast<unsigned long long>(fetch_hist),
	    t1_hit, t2_hit, t1_idx, t2_idx);
  }
}
/* a DMA snoop took the reservation: the next stwcx. to retire fails, and the
 * ISS, which sees no snoops, is told */
static bool g_resv_lost = false, g_resv_lost_late = false;
static uint64_t g_resv_losses = 0, g_resv_late = 0, g_resv_at_retire = 0;
extern "C" void resv_snp_at_retire() {
  ++g_resv_at_retire;
}
/* in_l1d: after it allocated, translated and reached the l1d (MEM_STCX) */
extern "C" void resv_lost(int in_l1d) {
  g_resv_lost = true;
  g_resv_lost_late = (in_l1d != 0);
  ++g_resv_losses;
  g_resv_late += (in_l1d != 0);
}
extern "C" void pt_alloc(int rob_ptr) {
  pt::ev[rob_ptr & 63].clear();
}
extern "C" void pt_event(int rob_ptr, int letter, long long cycle) {
  if(pl != nullptr) {
    pt::ev[rob_ptr & 63].emplace_back(static_cast<uint64_t>(cycle), static_cast<char>(letter));
  }
}
extern "C" void pt_retire(int rob_ptr) {
  pt::cur = rob_ptr & 63;
}
void record_retirement(long long pc, long long fetch_cycle, long long alloc_cycle, long long complete_cycle,
		       long long retire_cycle, int faulted, int, int, int) {
  if((pl != nullptr) and (pt_insns_retired >= pipestart) and (pt_insns_retired < pipeend)) {
    static const std::list<std::pair<uint64_t, char>> no_events;
    pl->append(pt_insns_retired, getAsmString(get_insn(pc, s), pc), pc, fetch_cycle, alloc_cycle, complete_cycle,
	       retire_cycle, faulted, (pt::cur >= 0) ? pt::ev[pt::cur] : no_events);
  }
  pt::cur = -1;
  ++pt_insns_retired;
}

int check_insn_bytes(long long pc, int data) {
  const uint32_t insn = get_insn(pc, s);
  return static_cast<uint32_t>(data) == insn;
}

/* the RTL's committed flag registers into the arch layout (interpret.hh) */
static void sync_flags(state_t *st) {
  for(uint32_t f = 0; f < 8; f++) {
    st->r[AR_CR0 + f] = g_flag_prf[g_flag_rrat[f] & 63] & 0xf;
  }
  /* XER: CA and {SO, OV} from their files; the byte count is the integer
   * register AR_XER itself (mtxer's retire writes it) */
  const uint32_t so_ov = g_xer_prf[1][g_xer_rrat[1] & 63];
  st->r[AR_CA] = g_xer_prf[0][g_xer_rrat[0] & 63] & 1;
  st->r[AR_XER] = (st->r[AR_XER] & XER_BC_MASK) | ((so_ov & 2) ? XER_SO : 0) | ((so_ov & 1) ? XER_OV : 0);
}

static uint32_t perform_word_load(state_t *st, uint32_t addr, uint16_t m) {
  uint32_t d = 0;
  uint32_t k = addr & 15;
  for(int j = 0; j < 4; j++) {
    if(((m >> k) & 1)) {
      const uint32_t by = st->mem.get<uint8_t>(addr + j);
      d |= (by << (j*8));
    }
    k++;
  }
  return d;
}

static void perform_word_store(state_t *st, uint32_t addr, uint16_t m, uint32_t d) {
  uint32_t k = addr & 15;
  for(int j = 0; j < 4; j++) {
    if(((m >> k) & 1)) {
      st->mem.set<uint8_t>(addr + j, (d >> (8*j)) & 0xff);
    }
    k++;
  }
}

static inline void clock_tb(Vcore_l1d_l1i *tb) {
  tb->clk = 1;
  tb->eval();
  tb->clk = 0;
  tb->eval();
}

static void dump_regs(const state_t *st) {
  for(uint32_t i = 0; i < N_ARCH_REGS; i += 8) {
    std::cout << "r[" << std::dec << i << "]" << std::hex;
    for(uint32_t j = i; (j < (i + 8)) && (j < N_ARCH_REGS); j++) {
      std::cout << " " << st->r[j];
    }
    std::cout << std::dec << "\n";
  }
}

int main(int argc, char **argv) {
  namespace po = boost::program_options;
  bool enable_checker = true, user = false, sys = false;
  std::string binary, pipelog, bplog;
  std::string vcd;
  uint64_t vcd_start = 0, vcd_len = 20000;
  std::vector<std::string> args;
  std::string guest_stdout;
  std::string mac_rom, cdr, hd, input, fbdump, nvram, snd_wav;
  bool snd_model = false;
  uint64_t ff_icnt = 0;
  uint32_t nack_every = 0;
  bool dma_model = false, gc_model = false, scsi_model = false;
  uint32_t dma_every = 0, dma_line = 0x820;
  bool dma_no_win = false;
  uint32_t snoop_every = 0, snoop_line = 0x820, win_lat = 0;
  uint64_t win_next = 0;
  uint64_t max_cycle = 1UL << 34, max_icnt = 1UL << 40, mem_lat = 2, heartbeat = 1UL << 36;
  try {
    po::options_description desc("Options");
    desc.add_options()
      ("help", "Print help messages")
      ("file,f", po::value<std::string>(&binary), "ppc32 elf binary")
      ("checker,c", po::value<bool>(&enable_checker)->default_value(true), "co-simulate against the ISS")
      ("maxcycle", po::value<uint64_t>(&max_cycle), "stop after this many cycles")
      ("maxicnt,m", po::value<uint64_t>(&max_icnt), "stop after this many retired instructions")
      ("mem_lat", po::value<uint64_t>(&mem_lat)->default_value(2), "memory latency (cycles per beat)")
      ("heartbeat,h", po::value<uint64_t>(&heartbeat), "print a line every this many retired instructions")
      ("trace,t", po::bool_switch(&globals::trace_retirement), "print every retired instruction")
      ("user,u", po::bool_switch(&user), "linux ppc32 user-mode syscall emulation")
      ("system,s", po::bool_switch(&sys), "full system: the OEA, exceptions, the minimal board's devices")
      ("args,a", po::value<std::vector<std::string>>(&args)->multitoken(), "--user: the guest's arguments (argv[1..])")
      ("guest-stdout", po::value<std::string>(&guest_stdout), "--user: write the guest's stdout to this file")
      ("pipelog,p", po::value<std::string>(&pipelog), "pipeline trace log (render with gen_html)")
      ("bplog", po::value<std::string>(&bplog), "per-retired-branch predictor history log")
      ("snoop-every", po::value<uint32_t>(&snoop_every), "debug: snoop (WBINV) --snoop-line every N cycles, as kansas_arm's mouse steering does")
      ("snoop-line", po::value<uint32_t>(&snoop_line), "debug: the line --snoop-every snoops (default 0x820, the Mac's RawMouse)")
#ifndef KANSAS_SOC
      ("dma-every", po::value<uint32_t>(&dma_every), "debug: a device writes n << 16 to --dma-line, then n to the next line, every N cycles (PRE snoop, write, POST snoop; needs -c 0)")
      ("dma-line", po::value<uint32_t>(&dma_line), "debug: the line --dma-every writes")
      ("dma-no-win", po::bool_switch(&dma_no_win), "debug: --dma-every without dma_win (the fills from PRE to POST are not blocked)")
#endif
#ifdef KANSAS_SOC
      ("mac", po::value<std::string>(&mac_rom), "the Mac SoC: boot this 4MB Old World ROM (no ELF)")
      ("cdr", po::value<std::string>(&cdr), "--mac: a CD-ROM image (external SCSI ID 3)")
      ("hd", po::value<std::string>(&hd), "--mac: a hard disk image, written in place (external SCSI ID 0)")
      ("nvram", po::value<std::string>(&nvram), "--mac: the 8KB NVRAM image: read at start if it exists, written at exit")
      ("input", po::value<std::string>(&input), "--mac: a script of mouse/keyboard input")
      ("fbdump", po::value<std::string>(&fbdump), "--mac: at exit, write the screen as a PPM")
      ("nack-every", po::value<uint32_t>(&nack_every), "debug: NACK every Nth held window load (the L2 re-issues it), as a DMA's snoop does")
      ("win-lat", po::value<uint32_t>(&win_lat), "debug: serve a window record at most every N cycles, as the ARM's latency does")
      ("gc-model", po::bool_switch(&gc_model), "--mac: Grand Central's interrupt controller is the board model's, not the RTL's")
      ("dma-model", po::bool_switch(&dma_model), "--mac: Curio's DBDMA channel is the board model's (mac_dbdma.cc), not the RTL's")
      ("scsi-model", po::bool_switch(&scsi_model), "--mac: Curio's 53C94 is the board model's (mac_scsi.cc), not the RTL's")
      ("snd-model", po::bool_switch(&snd_model), "--mac: sound out (AWACS, channel 8) is the board model's, not the RTL's (gc_sound.sv)")
      ("snd-wav", po::value<std::string>(&snd_wav), "--mac: write the sound output as a .wav (the RTL's capture ring, or the model's)")
      ("ff", po::value<uint64_t>(&ff_icnt), "run this many instructions on the ISS first, then resume the RTL from there (--mac, or -s with a kernel)")
#endif
      ("vcd", po::value<std::string>(&vcd), "debug: dump a VCD window to this file (needs a --trace model: make VFLAGS_EXTRA=--trace)")
      ("vcdstart", po::value<uint64_t>(&vcd_start)->default_value(0), "debug: the VCD window's first cycle")
      ("vcdlen", po::value<uint64_t>(&vcd_len)->default_value(20000), "debug: the VCD window's length in cycles")
      ("pipestart", po::value<uint64_t>(&pipestart)->default_value(0), "first retired instruction to log")
      ("pipeend", po::value<uint64_t>(&pipeend)->default_value(~0UL), "stop logging at this retired instruction");
    po::variables_map vm;
    /* the guest's arguments may also follow the options (after --, for ones
     * that start with a dash) */
    po::positional_options_description pos;
    pos.add("args", -1);
    po::store(po::command_line_parser(argc, argv).options(desc).positional(pos).run(), vm);
    po::notify(vm);
    if(vm.count("help") or (binary.empty() and mac_rom.empty())) {
      std::cout << desc << "\n";
      return -1;
    }
  }
  catch(po::error &e) {
    std::cerr << "command-line error : " << e.what() << "\n";
    return -1;
  }
#ifdef KANSAS_SOC
  scsi_model = scsi_model or dma_model or gc_model;   /* the RTL's 53C94 needs both */
  g_snd_rtl = not (snd_model or scsi_model);          /* ... and sound out the 53C94 */
#endif
  if(not bplog.empty()) {
    g_bplog = fopen(bplog.c_str(), "w");
  }
  if(not pipelog.empty()) {
    pl = new pipeline_logger(pipelog);
  }

  const std::unique_ptr<VerilatedContext> contextp{new VerilatedContext};
  contextp->commandArgs(argc, argv);

  sparse_mem *sm0 = new sparse_mem();
  sparse_mem *sm1 = new sparse_mem();
  s = new state_t(*sm0);
  ss = new state_t(*sm1);
  initState(s);
  initState(ss);
  initCapstone();
  s->user_emu = ss->user_emu = user;
  if(not guest_stdout.empty()) {
    s->guest_stdout = ss->guest_stdout = open(guest_stdout.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if(s->guest_stdout < 0) {
      std::cerr << "cannot open " << guest_stdout << "\n";
      return -1;
    }
  }
  s->args = ss->args = args;
  if(not binary.empty()) {
    load_elf(binary.c_str(), s);
    load_elf(binary.c_str(), ss);
  }
#ifdef KANSAS_SOC
  if(mac_rom.empty() and not (sys and not binary.empty())) {
    std::cerr << "the Kansas SoC testbench needs --mac, or -s and a kernel (-f)\n";
    return -1;
  }
  sys = true;
#endif
  if(sys) {
    /* the hand-off state (iss_main.cc); the RTL resets to the same.  The
     * devices are the RTL's (s->uart); with the checker the ISS's device
     * loads replay the RTL's values (dev_ld_replay) */
    for(state_t *st : {s, ss}) {
      st->oea = true;
      st->msr = MSR_ME;
      st->dec = 0x7fffffff;
    }
    ss->irq_ext = true;
    s->uart = new uart16550_t();
    ss->io_ld_hook = dev_ld_replay;
  }
#ifdef KANSAS_SOC
  /* the Mac's hard reset (iss_main.cc --mac); the RTL resets to the same
   * (machine.vh KANSAS_SOC).  The board is the RTL's; the checker gets the ROM,
   * the board's DMA writes (dma_mirror) and the timebase rate (TB_DIV) */
  const uint32_t kernel_entry = s->pc;
  for(state_t *st : {s, ss}) {
    st->msr = MSR_IP;
    st->dec = 0xffffffffu;
    st->pc = mac_board_t::RESET_PC;
  }
  if(mac_rom.empty()) {
    /* Linux on the minimal board (sysboard.hh): the reset stub in the ROM's
     * place hands off to the kernel loaded in RAM (-f) */
    g_sysb = new sysboard_t();
    uint32_t w[8];
    sysboard_reset_stub(kernel_entry, w);
    for(sparse_mem *m : {sm0, sm1}) {
      for(uint32_t i = 0; i < 8; i++) {
	put_word(m, mac_board_t::RESET_PC + 4 * i, w[i]);
      }
    }
    ss->ram_top = RAM_SIZE;
    ss->tb_ext = true;
    ss->sys_ctl = true;
    g_dev_ld_on = enable_checker;
    if(ff_icnt) {
      /* fast-forward: the ISS runs the kernel on its own board (s->uart, no
       * ram_top: that is the checker's replay; the timebase ticking once per
       * instruction, as plain --system), then the
       * RTL resumes from there, the timebase and DEC carrying on as the
       * core's (TB_CYCLES) and the UART as the board's */
      s->pc = kernel_entry;   /* the reset stub's work (sysboard_reset_stub) */
      s->srr0 = kernel_entry;
      s->srr1 = MSR_ME;
      s->msr = MSR_ME;
      while(s->icnt < ff_icnt and not s->brk) {
	execPPC(s);
      }
      if(s->brk) {
	std::cerr << "the ISS halted at pc " << std::hex << s->pc << std::dec << " during --ff\n";
	return -1;
      }
      g_sysb->uart = *s->uart;
      ff_handoff(s, ss, sm0, sm1, RAM_SIZE);
    }
  }
  else {
    s->mac = new mac_board_t(s);
    /* the SoC's RAM (machine.vh PPC_RAM_TOP): the ROM sizes RAM by probing past
     * its end (ppc_iss keeps the board's 64MB, DingusPPC's lockstep size) */
    s->mac->ram_size = RAM_SIZE;
    if(not s->mac->load_rom(mac_rom)) {
      std::cerr << mac_rom << " is not a 4MB ROM image\n";
      return -1;
    }
    if(not s->mac->attach_cdrom(cdr)) {
      std::cerr << "cannot open CD-ROM image " << cdr << "\n";
      return -1;
    }
    if(not hd.empty() and not s->mac->attach_hd(hd)) {
      std::cerr << "cannot open hard disk image " << hd << "\n";
      return -1;
    }
    s->mac->serial_out = [](int ch, uint8_t v) {
      if(ch == 0) {
	fputc(v, stdout);
	fflush(stdout);
      }
    };
    if(not nvram.empty() and not s->mac->nvram_open(nvram)) {
      std::cerr << "cannot read NVRAM image " << nvram << "\n";
      return -1;
    }
    if(not snd_wav.empty() and not s->mac->snd_wav_open(snd_wav)) {
      std::cerr << "cannot write " << snd_wav << "\n";
      return -1;
    }
    if(not input.empty() and not s->mac->input_open(input)) {
      std::cerr << "cannot open input script " << input << "\n";
      return -1;
    }
    memcpy(sm1->mem + ROM_PA, sm0->mem + ROM_PA, 4u << 20);
    ss->ram_top = s->mac->ram_size;
    ss->tb_ext = true;
    if(ff_icnt) {
      /* fast-forward: the ISS runs with the board (iss_main.cc's loop), which
       * then simply carries on as the RTL's.  The RTL takes the CPU state at
       * reset (g_ckpt), the checker a copy of it and of RAM.  From here the
       * timebase and DEC are the core's (TB_CYCLES), starting from the board's.
       * (the RTL's 53C94 takes over only from an idle one) */
      while((s->icnt < ff_icnt or (not scsi_model and not s->mac->curio_idle())) and not s->brk) {
	const uint64_t ic = s->icnt;
	execPPC(s);
	s->mac->after_insn(s->icnt != ic, s->sync_exc);
	if(s->icnt >= s->mac->input_wake) {
	  s->mac->input_step();
	}
      }
      if(s->brk) {
	std::cerr << "the ISS halted at pc " << std::hex << s->pc << std::dec << " during --ff\n";
	return -1;
      }
      s->tb = s->mac->tb_read();
      s->dec = s->mac->dec_read();
      ff_handoff(s, ss, sm0, sm1, s->mac->ram_size);
    }
    /* from here the RTL runs: DMA writes are snooped in (kansas_dma_wr) */
    s->mac->dma_wr_hook = kansas_dma_wr;
    s->mac->dma_rd_ready_hook = kansas_dma_rd_ready;
    if(enable_checker) {
      s->mac->dma_mirror = ss;
      g_dev_ld_on = true;
    }
  }
#endif
  if(user) {
    for(sparse_mem *m : {sm0, sm1}) {
      put_word(m, ENTRY_STUB, 0xb8208200u);   /* lmw r1, -0x7e00(0) */
      put_word(m, ENTRY_STUB + 4, SC_INSN);
      for(uint32_t i = 1; i < 32; i++) {
	put_word(m, ENTRY_SLOT + 4 * (i - 1), s->gpr(i));
      }
    }
  }

#if VM_TRACE
  if(!vcd.empty()) {
    contextp->traceEverOn(true);
  }
#endif
  std::unique_ptr<Vcore_l1d_l1i> tb(new Vcore_l1d_l1i);
#if VM_TRACE
  VerilatedVcdC *tfp = nullptr;
  if(!vcd.empty()) {
    tfp = new VerilatedVcdC;
    tb->trace(tfp, 99);
    tfp->open(vcd.c_str());
  }
#else
  if(!vcd.empty()) {
    fprintf(stderr, "--vcd: this model was built without --trace (make VFLAGS_EXTRA=--trace)\n");
    return -1;
  }
#endif
  uint64_t insns_retired = 0, last_match_pc = 0, last_retire = 0, last_check = 0;
  uint64_t last_retired_pc = 0, n_checks = 0, n_branches = 0, n_mispredicts = 0;
  std::map<uint32_t, uint64_t> mispredict_pcs;   /* mispredicts by branch pc */
  int64_t mem_reply_cycle = -1;
  bool incorrect = false, passed = false;
  /* --user: a halt to resume from (sc_resume), at sc_resume_pc */
  bool sc_resume = false;
  uint32_t sc_resume_pc = 0, sc_return_pc = s->pc;
  /* the RTL is in a stub (it writes no memory: its halt needs no flush) */
  bool in_stub = user;
  uint32_t ret_stub = STUB_REGION;   /* the next return stub's address */
  uint64_t n_syscalls = 0, sc_cycles = 0, n_exceptions = 0;
  /* the RTL's memory against the ISS's (after a halt: the caches are flushed) */
  auto memory_matches = [&]() {
    uint64_t n_bad_pages = 0, first_bad = 0;
    for(uint64_t pa = 0; pa < sparse_mem::sz; pa += sparse_mem::pgsize) {
      if(memcmp(sm0->mem + pa, sm1->mem + pa, sparse_mem::pgsize) != 0) {
	if(n_bad_pages == 0) {
	  first_bad = pa;
	  while(sm0->mem[first_bad] == sm1->mem[first_bad]) {
	    ++first_bad;
	  }
	}
	++n_bad_pages;
      }
    }
    if(n_bad_pages != 0) {
      std::cout << "FAIL: memory differs in " << n_bad_pages << " pages, first at " << std::hex << first_bad
		<< " : rtl " << static_cast<uint32_t>(sm0->mem[first_bad]) << " simulator "
		<< static_cast<uint32_t>(sm1->mem[first_bad]) << std::dec << "\n";
    }
    return n_bad_pages == 0;
  };

  /* reset (>= 128 cycles: exec.sv seeds its backing RF one entry per cycle) */
  tb->retire_allowed = 1;
  tb->oea = sys;
  tb->ext_irq = 0;
#ifdef KANSAS_SOC
  g_tb = tb.get();
  g_stg = new uint8_t[STG_SIZE]();
  {
    win_dev_t dev;
    dev.ctx = nullptr;
    dev.read = win_dev_read;
    dev.write = win_dev_write;
    win_init(&g_win, g_stg, win_doorbell, nullptr, dev);
  }
  tb->win_cons = 0;
  tb->win_ans_lo = 0;
  tb->win_ans_hi = 0;
  tb->win_ans_seq = 0;
  tb->mem2_rsp_valid = 0;
  tb->vram_base = 0;
  tb->vram_wide = 0;
  tb->snoop_req_valid = 0;
  tb->snoop_req_wbinv = 0;
  tb->snoop_req_addr = 0;
  tb->dma_inval_req = 0;
  tb->dma_inval_addr = 0;
  tb->dma_cmd_data = 0;
  tb->dma_cmd = 0;
  tb->scsi_ctl = 0;
  tb->scsi_ans = 0;
  tb->gc_base = 0;
  tb->gc_cmd_data = 0;
  tb->gc_cmd = 0;
#else
  tb->mem_rsp_bad = 0;
#endif
  for(globals::cycle = 0; globals::cycle < 256; ++globals::cycle) {
    contextp->timeInc(1);
    tb->mem_rsp_valid = 0;
    tb->reset = 1;
    clock_tb(tb.get());
  }
  /* --user: the entry stub first (it halts; then sc_return_pc, the entry) */
  const uint32_t start_pc = user ? ENTRY_STUB : s->pc;
  tb->resume_pc = start_pc;
  contextp->timeInc(1);
  tb->reset = 0;
  clock_tb(tb.get());
  while(!tb->ready_for_resume) {
    ++globals::cycle;
    clock_tb(tb.get());
  }
#ifdef KANSAS_SOC
  if(s->mac and not dma_model) {
    if(not s->mac->curio_dma_rtl(dma_rtl_hw())) {
      std::cerr << "Curio's DBDMA channel is active at the --ff point: choose another, or --dma-model\n";
      return -1;
    }
    g_dma_rtl = s->mac->curio_rtl;
    while(g_dma_rtl->busy()) {   /* the ISS's channel registers, after --ff */
      g_dma_rtl->step();
      clock_tb(tb.get());
    }
    if(not scsi_model) {
      if(not s->mac->curio_scsi_rtl(scsi_rtl_hw())) {
	std::cerr << "Curio's 53C94 is not idle at the --ff point: choose another, or --scsi-model\n";
	return -1;
      }
      g_dma_rtl = nullptr;
      g_scsi = s->mac->curio_scsi;
      while(g_scsi->busy() or not g_axi_wr.empty()) {
	axi_step();
	g_scsi->step();
	tb->eval();
	clock_tb(tb.get());
      }
    }
  }
  if(s->mac and not gc_model) {
    s->mac->gc_intc_rtl(gc_rtl_hw());
    g_gc_rtl = s->mac->gc_rtl;
    while(not g_axi_wr.empty()) {
      axi_step();
      tb->eval();   /* the inputs settle before the edge */
      clock_tb(tb.get());
    }
  }
#endif
  for(int k = 0; k < 2; k++) {
    tb->resume = 1;
    tb->resume_pc = start_pc;
    clock_tb(tb.get());
    tb->resume = 0;
    clock_tb(tb.get());
  }
  globals::cycle = 0;
  tb->single_step = 0;
  tb->step = 0;
  const double t0 = timestamp();
#ifndef KANSAS_SOC
  bool snoop_busy = false;
  uint64_t n_snoops = 0;
  /* --dma-every: dma_snoop_shim.sv's steps */
  enum class dma_st {idle, pre, fwd, post};
  dma_st dma_state = dma_st::idle;
  bool dma_status = false;   /* writing the status line */
  uint32_t dma_n = 0, dma_rnd = 1;
  uint64_t dma_go = 0;
#endif

  while(!Verilated::gotFinish() && (globals::cycle < max_cycle) && (insns_retired < max_icnt)) {
    contextp->timeInc(1);
    tb->clk = 1;
    tb->eval();
#if VM_TRACE
    const bool vcd_on = (tfp != nullptr) && (globals::cycle >= vcd_start) && (globals::cycle < (vcd_start + vcd_len));
    if(vcd_on) {
      tfp->dump(2*globals::cycle);
    }
#endif
#ifdef KANSAS_SOC
    snoop_sample();
    dev_cpu_sample();
#endif

    if(tb->retire_reg_valid) {
      s->r[tb->retire_reg_ptr] = tb->retire_reg_data;
    }
    if(tb->branch_pc_valid) {
      ++n_branches;
    }
    if(tb->branch_fault) {
      ++n_mispredicts;
      ++mispredict_pcs[static_cast<uint32_t>(tb->branch_pc)];
    }

    /* the checker: the ISS must be at each retiring pc, then steps once */
    uint64_t retire_pcs[2];
    int n_retire = 0;
    if(tb->retire_valid) {
      retire_pcs[n_retire++] = tb->retire_pc;
      if(tb->retire_two_valid) {
	retire_pcs[n_retire++] = tb->retire_two_pc;
      }
    }
    bool stub_retired = false;
    for(int i = 0; i < n_retire; i++) {
      const uint32_t rpc = static_cast<uint32_t>(retire_pcs[i]);
      if(user and (rpc >= STUB_REGION)) {
	/* the stubs: not the program's, the ISS never runs them */
	stub_retired = true;
	last_retire = 0;
	continue;
      }
      ++insns_retired;
      last_retire = 0;
      last_retired_pc = rpc;
#ifdef KANSAS_SOC
      /* the board's time is the instructions retired (16 ns each) */
      s->icnt = g_ff_base + insns_retired;
      if(s->mac and not dma_rtl_busy()) {
	s->mac->after_insn(true, false);
	if(s->icnt >= s->mac->input_wake) {
	  s->mac->input_step();
	}
      }
#endif
      if(((insns_retired % heartbeat) == 0) or globals::trace_retirement) {
	std::cout << "retiring " << std::hex << rpc << std::dec << " cycle " << globals::cycle
		  << " " << getAsmString(get_insn(rpc, s), rpc) << "\n";
      }
      if(not enable_checker) {
	continue;
      }
      if(rpc != ss->pc) {
	if(++last_check > 2) {
	  incorrect = true;
	  std::cout << "COSIM DESYNC: rtl pc " << std::hex << rpc << " != sim pc " << ss->pc << std::dec
		    << " -- control flow diverged, last match " << std::hex << last_match_pc << std::dec << "\n";
	  break;
	}
	continue;
      }
      if(g_resv_lost and ((get_insn_word(ss) & 0xfc0007ffu) == 0x7c00012du)) {
	ss->resv_valid = false;
	ss->resv_lost_late = g_resv_lost_late;
	g_resv_lost = false;
      }
      execPPC(ss);
      ++n_checks;
      last_check = 0;
      last_match_pc = rpc;
      if(ss->brk and sys and not ss->error_mode) {
	/* the sim-control store: the run's end, its value the exit code */
	std::cout << "sim-control exit(" << ss->exit_code << ") at pc " << std::hex << rpc << std::dec << "\n";
	if(ss->exit_code == 0) {
	  std::cout << "PASS\n";
	  passed = true;
	}
	else {
	  incorrect = true;
	}
	break;
      }
      if(ss->brk) {
	std::cout << "FAIL: the RTL retired pc " << std::hex << rpc << std::dec
		  << ", where the ISS halted\n";
	incorrect = true;
	break;
      }
    }
    /* --system: the exceptions the RTL took this cycle (after its
     * retirements): the ISS takes each at the same pc -- the decrementer's
     * when told to (irq_ext) -- and must land on the same vector */
#ifdef KANSAS_SOC
    /* a synchronous exception runs no board events (mac_board_t::after_insn) */
    for(const auto &e : g_rtl_exc) {
      if(s->mac and (e.second != 0x500) and (e.second != 0x900)) {
	s->mac->after_insn(false, true);
      }
    }
#endif
    for(const auto &e : g_rtl_exc) {
      if(not enable_checker or incorrect or passed) {
	break;
      }
      const uint32_t n_before = ss->exc_count[(e.second >> 8) & 31];
      if(ss->pc != e.first) {
	std::cout << "FAIL: the RTL took exception " << std::hex << e.second << " at pc " << e.first
		  << ", the ISS is at pc " << ss->pc << std::dec << "\n";
	incorrect = true;
	break;
      }
      if(e.second == 0x900) {
#ifdef KANSAS_SOC
	/* the decrementer is the RTL's (TB_CYCLES): pending on its word */
	ss->dec_pending = true;
#endif
	if(not (ss->dec_pending and (ss->msr & MSR_EE))) {
	  std::cout << "FAIL: the RTL took the decrementer interrupt at pc " << std::hex << e.first
		    << std::dec << ", the ISS has none pending\n";
	  incorrect = true;
	  break;
	}
	ss->take_irq = 0x900;
      }
      /* the external interrupt: the RTL sampled the line at decode, so it
       * may be low again by now; the ISS takes it on the RTL's word, with EE */
      const bool ext = (e.second == 0x500);
      if(ext) {
	if(not (ss->msr & MSR_EE)) {
	  std::cout << "FAIL: the RTL took the external interrupt at pc " << std::hex << e.first
		    << std::dec << " with the ISS's MSR[EE] clear\n";
	  incorrect = true;
	  break;
	}
	ss->ext_int = true;
	ss->take_irq = 0x500;
      }
      execPPC(ss);
      ss->take_irq = 0;
      if(ext) {
	ss->ext_int = false;
      }
      ++n_exceptions;
      if(globals::trace_retirement) {
	std::cout << "exception " << std::hex << e.second << " at pc " << e.first << std::dec << "\n";
      }
      if(ss->exc_count[(e.second >> 8) & 31] != n_before + 1) {
	std::cout << "FAIL: the RTL took exception " << std::hex << e.second << " at pc " << e.first
		  << ", the ISS did not (now at pc " << ss->pc << ")" << std::dec << "\n";
	incorrect = true;
	break;
      }
    }
    g_rtl_exc.clear();
    if(incorrect or passed) {
      break;
    }
    if(tb->retire_reg_two_valid) {
      s->r[tb->retire_reg_two_ptr] = tb->retire_reg_two_data;
    }

    /* architectural compare once the cycle's writebacks have landed */
    if(enable_checker and (n_retire != 0) and not stub_retired) {
#ifdef KANSAS_SOC
      /* TB and DEC tick with the RTL's cycles (TB_CYCLES): a read of them
       * takes the RTL's value, and so do the ISS's copies */
      if(ss->tb_read_rd >= 0) {
	ss->gpr(ss->tb_read_rd) = s->gpr(ss->tb_read_rd);
	ss->tb_read_rd = -1;
      }
      if(g_rtl_oea_valid) {
	ss->dec = g_rtl_oea[6];
	ss->tb = (static_cast<uint64_t>(g_rtl_oea[8]) << 32) | g_rtl_oea[7];
	ss->dec_pending = g_rtl_oea[19] != 0;
      }
#endif
      sync_flags(s);
      s->r[AR_ZERO] = 0;
      for(uint32_t i = 0; i < N_ARCH_REGS; i++) {
	/* 45..47: the string ops' scratch registers (decode_ppc AR_T0..AR_T2) */
	if(i >= 45) {
	  continue;
	}
	if(s->r[i] != ss->r[i]) {
	  std::cout << "register r[" << i << "] does not match : rtl " << std::hex << s->r[i]
		    << " simulator " << ss->r[i] << std::dec << " after " << std::hex << last_match_pc << std::dec
		    << " : " << getAsmString(get_insn(last_match_pc, s), last_match_pc) << "\n";
	  incorrect = true;
	}
      }
      /* the FPRs: the committed physical register of each (core.sv FP retire RAT) */
      for(uint32_t i = 0; i < 32; i++) {
	const uint64_t rf = g_rtl_fp_prf[g_rtl_fp_rrat[i] & 1023];
	if(rf != ss->f[i]) {
	  std::cout << "fpr f[" << i << "] does not match : rtl " << std::hex << rf
		    << " simulator " << ss->f[i] << std::dec << " after " << std::hex << last_match_pc << std::dec
		    << " : " << getAsmString(get_insn(last_match_pc, s), last_match_pc) << "\n";
	  incorrect = true;
	}
      }
      if(g_rtl_fpscr != ss->fpscr) {
	std::cout << "fpscr does not match : rtl " << std::hex << g_rtl_fpscr
		  << " simulator " << ss->fpscr << std::dec << " after " << std::hex << last_match_pc << std::dec
		  << " : " << getAsmString(get_insn(last_match_pc, s), last_match_pc) << "\n";
	incorrect = true;
      }
      if(sys and g_rtl_oea_valid) {
	uint32_t iv[OEA_WORDS];
	oea_vec(ss, iv);
	for(uint32_t i = 0; i < OEA_CMP_WORDS; i++) {
	  if(iv[i] != g_rtl_oea[i]) {
	    std::cout << "OEA " << oea_name(i) << " does not match : rtl " << std::hex << g_rtl_oea[i]
		      << " simulator " << iv[i] << std::dec << " after " << std::hex << last_match_pc << std::dec
		      << " : " << getAsmString(get_insn(last_match_pc, s), last_match_pc) << "\n";
	    incorrect = true;
	  }
	}
	g_rtl_oea_valid = false;
      }
      if(incorrect) {
	std::cout << "rtl registers:\n";
	dump_regs(s);
	std::cout << "iss registers:\n";
	dump_regs(ss);
	break;
      }
    }

    ++last_retire;
    if(tb->core_state == 0) {
      last_retire = 0;   /* FLUSH_FOR_HALT walks the caches before got_break */
    }
    if(last_retire > (1U << 16) && not(tb->in_flush_mode)) {
      std::cout << "no retire in " << last_retire << " cycles, last retired " << std::hex << last_retired_pc
		<< std::dec << " " << getAsmString(get_insn(last_retired_pc, s), last_retired_pc)
		<< ", core state " << static_cast<int>(tb->core_state) << ", rob head pc " << std::hex
		<< tb->dbg_head_pc << std::dec << "\n";
      /* the checker is in lockstep with retirement: the architectural state
       * the stuck instruction sees */
      std::cout << std::hex << "  arch: pc " << ss->pc << " msr " << ss->msr << " srr0 " << ss->srr0
		<< " srr1 " << ss->srr1 << " dar " << ss->dar << " dsisr " << ss->dsisr << " sdr1 " << ss->sdr1 << "\n";
      for(uint32_t i = 0; i < 32; i++) {
	std::cout << "  r" << std::dec << i << " " << std::hex << ss->gpr(i) << (((i & 7) == 7) ? "\n" : "");
      }
      std::cout << std::dec;
      incorrect = true;
      break;
    }
    tb->resume = 0;
    /* a halt flushes the caches only when the syscall may write guest memory
     * (the ISS, in lockstep with retirement, is at the faulting instruction) */
    tb->halt_no_flush = user and enable_checker and
      (in_stub or ((get_insn(ss->pc, ss) == SC_INSN) and not syscall_writes_memory(ss->gpr(0))));
    if(user and ((tb->core_state == 0) or (tb->core_state == 1) or (tb->core_state == 7))) {
      ++sc_cycles;   /* FLUSH_FOR_HALT, HALT, HALT_WAIT_FOR_RESTART */
    }
    if(sc_resume) {
      if(tb->ready_for_resume) {
	tb->resume = 1;
	tb->resume_pc = sc_resume_pc;
	sc_resume = false;
	in_stub = (sc_resume_pc >= STUB_REGION);
      }
    }
    else if(tb->got_break and user and (tb->epc >= STUB_REGION)) {
      /* a stub has loaded the registers: back to the program */
      sc_resume = true;
      sc_resume_pc = sc_return_pc;
    }
    else if(tb->got_break and user and (get_insn(tb->epc, s) == SC_INSN)) {
      /* a syscall: the ISS runs it once */
      const uint32_t epc = static_cast<uint32_t>(tb->epc);
      ++n_syscalls;
      state_t *e = s;
      if(enable_checker) {
	if(ss->pc != epc) {
	  std::cout << "FAIL: the RTL halted at sc pc " << std::hex << epc << ", the ISS is at " << ss->pc
		    << std::dec << "\n";
	  incorrect = true;
	  break;
	}
	execPPC(ss);
	e = ss;
	/* the syscall's writes, into the RTL's memory */
	for(const auto &w : ss->sc_wr) {
	  for(uint32_t i = 0; i < w.second; i++) {
	    sm0->set<uint8_t>(w.first + i, sm1->get<uint8_t>(w.first + i));
	  }
	}
      }
      else {
	sync_flags(s);
	s->pc = epc;
	emu_syscall(s);
	s->pc = epc + 4;
      }
      if(e->brk) {
	std::cout << "exit(" << e->exit_code << ") at pc " << std::hex << epc << std::dec << "\n";
	if(enable_checker and not memory_matches()) {
	  incorrect = true;
	}
	else {
	  std::cout << "PASS: exit with " << n_syscalls << " syscalls\n";
	  passed = true;
	}
	break;
      }
      const uint32_t stub[5] = {0x3c600000u | ((e->r[AR_CR0] & 0xf) << 12),   /* lis r3, CR0 << 12 */
				0x7c680120u,                                 /* mtcrf 0x80, r3 */
				0x3c600000u | (e->gpr(3) >> 16),             /* lis r3, hi */
				0x60630000u | (e->gpr(3) & 0xffff),          /* ori r3, r3, lo */
				SC_INSN};
      for(sparse_mem *m : {sm0, sm1}) {
	for(uint32_t i = 0; i < 5; i++) {
	  put_word(m, ret_stub + 4 * i, stub[i]);
	}
      }
      sc_return_pc = epc + 4;
      sc_resume = true;
      sc_resume_pc = ret_stub;
      ret_stub = ((ret_stub + RET_STUB_STRIDE) >= RET_STUB_TOP) ? STUB_REGION : (ret_stub + RET_STUB_STRIDE);
    }
    else if(tb->got_break) {
      /* the RTL halted in error mode at epc without retiring it: the ISS must
       * halt there too, with the same memory (the caches were flushed first) */
      std::cout << "RTL error mode at pc " << std::hex << tb->epc << std::dec << " : "
		<< getAsmString(get_insn(tb->epc, s), tb->epc) << "\n";
      if(enable_checker) {
	if(ss->pc == static_cast<uint32_t>(tb->epc)) {
	  execPPC(ss);
	}
	if(not memory_matches()) {
	  incorrect = true;
	}
	else if(ss->error_mode and (ss->pc == static_cast<uint32_t>(tb->epc))) {
	  std::cout << "PASS: RTL and ISS halt in error mode at the same pc\n";
	  passed = true;
	}
	else {
	  std::cout << "FAIL: the ISS is at pc " << std::hex << ss->pc << std::dec
		    << ", not in error mode at the RTL's\n";
	  incorrect = true;
	}
      }
      break;
    }

#ifdef KANSAS_SOC
    /* what the ARM tells the SoC: the interrupt output (a board model's own
     * controller: --sys, --gc-model), and Control's frame buffer */
    axi_step();
    tb->ext_irq = s->ext_int and g_dma_lines.empty() and not dma_rtl_busy();
    tb->vram_base = s->mac ? s->mac->soc_vram_base() : 0;
    tb->vram_wide = s->mac ? s->mac->soc_vram_wide() : 0;
    /* negedge: lane 0, 16-byte lines of DDR; a VRAM load is uncached (the
     * checker replays it like a device's) */
    tb->mem_rsp_valid = 0;
    if(tb->mem_req_valid && (mem_reply_cycle == -1)) {
      mem_reply_cycle = globals::cycle + (tb->mem_req_opcode == 4 ? 1 : 2) * mem_lat;
    }
    if(mem_reply_cycle == static_cast<int64_t>(globals::cycle)) {
      const uint16_t m = tb->mem_req_mask;
      const uint32_t la = tb->mem_req_addr & ~15u;
      uint8_t *ld = reinterpret_cast<uint8_t*>(tb->mem_rsp_load_data);
      const uint8_t *st = reinterpret_cast<const uint8_t*>(tb->mem_req_store_data);
      mem_reply_cycle = -1;
      for(uint32_t b = 0; b < 16; b++) {
	if(not ((m >> b) & 1)) {
	  continue;
	}
	uint8_t *p = ddr_byte(la + b);
	if(tb->mem_req_opcode == 7) {
	  *p = st[b];
	}
	else {
	  ld[b] = *p;
	}
      }
      if((tb->mem_req_opcode == 4) and ((la - VRAM_DDR) < (4u << 20)) and g_dev_ld_on) {
	dev_ld_t rec;
	rec.any_line = true;
	rec.mask = m;
	memcpy(rec.by, ld, 16);
	g_dev_ld.push_back(rec);
      }
      tb->mem_rsp_valid = 1;
      tb->eval();
      if(tb->mem_req_dma and (tb->mem_req_opcode == 7) and enable_checker and (la < RAM_SIZE)) {
	/* the DBDMA engine's store to guest memory: the checker's copy */
	for(uint32_t b = 0; b < 16; b++) {
	  if((m >> b) & 1) {
	    ss->mem.set<uint8_t>(la + b, st[b]);
	  }
	}
      }
    }
    lane1_step();
    if(dma_rtl_busy()) {
      g_dma_rtl->step();
      last_retire = 0;
    }
    scsi_rtl_t::next_t scsi_next = scsi_rtl_t::GO;
    if(g_scsi) {
      if(g_scsi->target()) {
	last_retire = 0;
      }
      g_scsi->step();
      scsi_next = g_scsi->next(&g_win);
    }
    /* the ARM (kansas_arm's snoop_line): while a snoop waits, the window's held
     * load is NACKed so the L2 can take it; --nack-every NACKs some anyway */
    {
      const uint32_t held = (static_cast<uint32_t>(tb->win_pend) << 31) | (tb->win_pend_seq & 0x7fffffffu);
      static uint32_t last_held = 0, n_held = 0;
      if(held != last_held) {
	last_held = held;
	if(held >> 31) {
	  ++n_held;
	  if(nack_every and ((n_held % nack_every) == 0)) {
	    win_nack_held(&g_win, held);
	  }
	}
      }
      /* (with writes in flight the held load may be answered already) */
      if((g_snoop_req or dma_rtl_busy() or (scsi_next == scsi_rtl_t::NACK)) and g_axi_wr.empty()) {
	win_nack_held(&g_win, held);
      }
    }
    if(snoop_every and ((globals::cycle % snoop_every) == 0)) {
      dma_line_t d;
      d.line = snoop_line & ~15u;
      g_dma_lines.push_back(d);
    }
    /* the ARM: drain the capture ring into the board, once DMA has landed */
    while((scsi_next == scsi_rtl_t::GO_LOAD) or
	  ((scsi_next == scsi_rtl_t::GO) and g_dma_lines.empty() and not dma_rtl_busy())) {
      if(g_gc_rtl and g_dma_lines.empty()) {
	g_gc_rtl->flush();
      }
      if((scsi_next != scsi_rtl_t::GO_LOAD) and (not g_axi_wr.empty() or (globals::cycle < win_next))) {
	break;
      }
      if(not win_service_one(&g_win)) {
	break;
      }
      win_next = globals::cycle + win_lat;
      last_retire = 0;
      if(g_scsi) {
	scsi_next = g_scsi->next(&g_win);
      }
    }
    snoop_drive();
    if(not g_dma_lines.empty()) {
      last_retire = 0;   /* the core waits on the DMA, not hung */
    }
    /* --sys without the checker: poweroff's sim-control store ends the run
     * (with it, the checker's own copy of the store does) */
    if(g_sysb and g_sysb->halted and not enable_checker) {
      std::cout << "sim-control exit(" << g_sysb->exit_code << ")\n";
      passed = (g_sysb->exit_code == 0);
      incorrect = not passed;
      break;
    }
#else
    /* --snoop-every: one snoop at a time */
    if(tb->snoop_req_valid and tb->snoop_req_ack) {
      tb->snoop_req_valid = 0;
    }
    if(tb->snoop_done) {
      snoop_busy = false;
      ++n_snoops;
    }
    if(snoop_every and not snoop_busy and ((globals::cycle % snoop_every) == 0)) {
      tb->snoop_req_valid = 1;
      tb->snoop_req_wbinv = 1;
      tb->snoop_req_addr = snoop_line & ~15u;
      snoop_busy = true;
    }
    if(dma_every) {
      const uint32_t la = (dma_line & ~15u) + (dma_status ? 16 : 0);
      switch(dma_state)
	{
	case dma_st::idle:
	  if(dma_status or ((globals::cycle % dma_every) == 0)) {
	    dma_n += dma_status ? 0 : 1;
	    tb->snoop_req_valid = 1;
	    snoop_busy = true;
	    dma_state = dma_st::pre;
	  }
	  break;
	case dma_st::pre:
	  if(not snoop_busy) {
	    dma_rnd = dma_rnd * 1103515245u + 12345u;
	    dma_go = globals::cycle + 1 + ((dma_rnd >> 16) & 127);
	    dma_state = dma_st::fwd;
	  }
	  break;
	case dma_st::fwd:
	  if(globals::cycle >= dma_go) {
	    perform_word_store(s, la, 0xf, __builtin_bswap32(dma_status ? dma_n : (dma_n << 16)));
	    tb->snoop_req_valid = 1;
	    snoop_busy = true;
	    dma_state = dma_st::post;
	  }
	  break;
	case dma_st::post:
	  if(not snoop_busy) {
	    dma_state = dma_st::idle;
	    dma_status = not dma_status;
	  }
	  break;
	default:
	  break;
	}
      tb->snoop_req_wbinv = 1;
      tb->snoop_req_addr = (dma_line & ~15u) + (dma_status ? 16 : 0);
      tb->dma_win_valid = (dma_state != dma_st::idle) and not dma_no_win;
      tb->dma_win_addr = tb->snoop_req_addr;
    }
    if(globals::cycle >= g_irq_deadline) {
      tb->ext_irq = 1;
      g_irq_deadline = ~0ull;
    }
    /* negedge: the memory port (16-byte lines) */
    tb->mem_rsp_valid = 0;
    tb->mem_rsp_retry = 0;
    if(tb->mem_req_valid && (mem_reply_cycle == -1)) {
      mem_reply_cycle = globals::cycle + (tb->mem_req_opcode == 4 ? 1 : 2) * mem_lat;
    }
    if(mem_reply_cycle == static_cast<int64_t>(globals::cycle)) {
      const uint16_t m = tb->mem_req_mask;
      mem_reply_cycle = -1;
      assert(tb->mem_req_valid);
      tb->mem_rsp_bad = 0;
      const bool atomic = (tb->mem_req_opcode == 8) or (tb->mem_req_opcode == 9);
      if(atomic) {
	for(int i = 0; i < 4; i++) {
	  const uint32_t ea = (tb->mem_req_addr + 4*i) & (~0U);
	  tb->mem_rsp_load_data[i] = perform_word_load(s, ea, 0xffff);
	  perform_word_store(s, ea, m, tb->mem_req_store_data[i]);
	}
      }
      else if(sys and (tb->mem_req_addr >= 0xf0000000u)) {
	/* --system: an uncached device access, bytes by the mask.  Without
	 * the checker the RTL's side owns the devices (s->uart) */
	dev_ld_t rec;
	const uint32_t la = static_cast<uint32_t>(tb->mem_req_addr) & ~15u;
	uint8_t by[16] = {0};
	for(uint32_t b = 0; b < 16; b++) {
	  if(not ((m >> b) & 1)) {
	    continue;
	  }
	  const uint32_t pa = la + b;
	  if(tb->mem_req_opcode == 7) {
	    by[b] = static_cast<uint8_t>(tb->mem_req_store_data[b / 4] >> (8 * (b % 4)));
	    if(s->uart and ((pa & ~7u) == UART_PA)) {
	      s->uart->write_reg(pa & 7, by[b]);
	    }
	  }
	  else if(s->uart and ((pa & ~7u) == UART_PA)) {
	    by[b] = s->uart->read_reg(pa & 7);
	  }
	}
	if(tb->mem_req_opcode != 7) {
	  rec.la = la;
	  rec.mask = m;
	  memcpy(rec.by, by, 16);
	  g_dev_ld.push_back(rec);
	}
	/* the minimal board's interrupt timer (interpret.hh IRQTMR_PA): N > 0
	 * raises ext_irq after N cycles, 0 drops it */
	if((tb->mem_req_opcode == 7) and (la == SIMCTL_PA) and ((m & 0xf0) == 0xf0)) {
	  const uint32_t n = (by[4] << 24) | (by[5] << 16) | (by[6] << 8) | by[7];
	  tb->ext_irq = 0;
	  g_irq_deadline = (n == 0) ? ~0ull : globals::cycle + n;
	}
	if((tb->mem_req_opcode == 7) and (la == SIMCTL_PA) and ((m & 0xf) == 0xf) and not enable_checker) {
	  const int code = static_cast<int32_t>((by[0] << 24) | (by[1] << 16) | (by[2] << 8) | by[3]);
	  std::cout << "sim-control exit(" << code << ")\n";
	  passed = (code == 0);
	  incorrect = (code != 0);
	  break;
	}
	for(uint32_t i = 0; i < 4; i++) {
	  tb->mem_rsp_load_data[i] = by[4 * i] | (by[4 * i + 1] << 8) | (by[4 * i + 2] << 16) |
	    (static_cast<uint32_t>(by[4 * i + 3]) << 24);
	}
      }
      else if(tb->mem_req_opcode == 4) {   /* load line */
	for(int i = 0; i < 4; i++) {
	  const uint32_t ea = (tb->mem_req_addr + 4*i) & (~0U);
	  tb->mem_rsp_load_data[i] = perform_word_load(s, ea, m);
	}
      }
      else if(tb->mem_req_opcode == 7) {   /* store line */
	for(int i = 0; i < 4; i++) {
	  const uint32_t ea = (tb->mem_req_addr + 4*i) & (~0U);
	  perform_word_store(s, ea, m, tb->mem_req_store_data[i]);
	}
      }
      tb->mem_rsp_valid = 1;
    }
#endif
    tb->clk = 0;
    tb->eval();
#if VM_TRACE
    if(vcd_on) {
      tfp->dump(2*globals::cycle + 1);
    }
#endif
    ++globals::cycle;
  }
#if VM_TRACE
  if(tfp != nullptr) {
    tfp->close();
    delete tfp;
  }
#endif
  tb->final();
  if(pl != nullptr) {
    delete pl;   /* writes the log */
    pl = nullptr;
  }
  if(g_bplog != nullptr) {
    fclose(g_bplog);
  }
  const double t = timestamp() - t0;

  std::cout << "instructions retired = " << insns_retired << ", cycles = " << globals::cycle
	    << ", ipc = " << (globals::cycle ? static_cast<double>(insns_retired) / globals::cycle : 0.0) << "\n";
  if(sys) {
    std::cout << "exceptions taken = " << n_exceptions << "\n";
  }
  if(g_resv_losses) {
    std::cout << "stwcx. failed by a DMA snoop = " << g_resv_losses << " (" << g_resv_late
	      << " in the l1d; " << g_resv_at_retire << " lwarx snooped before they retired)\n";
  }
#ifndef KANSAS_SOC
  if(snoop_every or dma_every) {
    std::cout << "snoops = " << n_snoops << "\n";
  }
#endif
#ifdef KANSAS_SOC
  /* no exit: a clean run to --maxicnt passes */
  if(not incorrect and (insns_retired >= max_icnt)) {
    std::cout << "PASS: " << insns_retired << " instructions in lockstep\n";
    passed = true;
  }
  std::cout << "window: " << g_win.reads << " loads, " << g_win.stores << " stores, "
	    << g_win.bad_records << " bad records, " << g_win.nacks << " loads NACKed ("
	    << g_win.skipped << " skipped)\n";
  std::cout << "dma line snoops = " << g_snoops << ", " << g_out_snoops << " of them outbound ("
	    << g_dma_lines.size() << " still queued)\n";
  if(s->mac) {
    s->mac->report();
#ifdef KANSAS_SOC
    if(g_gc_rtl) {
      std::cout << "interrupt controller: " << g_gc_rtl->n_ops << " operations from the ARM, " << g_gc_lds
		<< " loads and " << g_gc_sts << " stores served in the SoC; events " << std::hex << tb->gc_events
		<< " mask " << tb->gc_mask << " levels " << tb->gc_levels << " base " << tb->gc_base << std::dec << "\n";
    }
    if(g_scsi) {
      fprintf(stderr, "53C94: %llu loads and %llu stores served in the SoC, %u loads retried; %llu register accesses from the window; "
	      "%llu requests to the targets, %llu bytes in, %llu out, %llu register quads\n",
	      static_cast<unsigned long long>(g_sc_lds), static_cast<unsigned long long>(g_sc_sts), tb->dev_cpu_retries,
	      static_cast<unsigned long long>(g_scsi->n_accs), static_cast<unsigned long long>(g_scsi->n_reqs),
	      static_cast<unsigned long long>(g_scsi->n_in), static_cast<unsigned long long>(g_scsi->n_out),
	      static_cast<unsigned long long>(g_scsi->n_quads));
    }
    if(g_dma_rtl) {
      fprintf(stderr, "DBDMA engine: %llu commands, %llu bytes in, %llu out, %llu register quads\n",
	      static_cast<unsigned long long>(g_dma_rtl->n_cmds), static_cast<unsigned long long>(g_dma_rtl->n_in),
	      static_cast<unsigned long long>(g_dma_rtl->n_out), static_cast<unsigned long long>(g_dma_rtl->n_quads));
    }
#endif
    s->mac->nvram_save();
  }
  if(s->mac and not fbdump.empty()) {
    s->mac->fb_dump(fbdump.c_str());
  }
  if(s->mac and s->mac->snd_rtl) {
    /* the capture ring, from its start (the run is under 16 MB of sound) */
    const uint32_t st = g_tb->snd_status;
    const uint32_t n = std::min(st & ~0xfu, SND_CAP_SIZE);
    fprintf(stderr, "sound out: %u bytes captured, rate %u%s\n", st & ~0xfu,
	    mac_board_t::snd_rate((st >> 1) & 7), (st & 1) ? ", a register quad was asked for" : "");
    if(n and g_snd_cap) {
      s->mac->snd_wav_put(g_snd_cap, n, mac_board_t::snd_rate((st >> 1) & 7));
    }
  }
  if(s->mac) {
    s->mac->snd_wav_close();
  }
#endif
  std::cout << "branches = " << n_branches << ", mispredicts = " << n_mispredicts
	    << ", checked = " << n_checks << "\n";
  if(user) {
    std::cout << "syscalls = " << n_syscalls << ", cycles in flush/halt for them = " << sc_cycles << "\n";
  }
  {
    /* the most-mispredicted branches */
    std::vector<std::pair<uint64_t, uint32_t>> v;
    for(const auto &p : mispredict_pcs) {
      v.emplace_back(p.second, p.first);
    }
    std::sort(v.rbegin(), v.rend());
    for(size_t k = 0; k < v.size() and k < 8; k++) {
      std::cout << "mispredicts at " << std::hex << v[k].second << std::dec << " : " << v[k].first
		<< " " << getAsmString(get_insn(v[k].second, s), v[k].second) << "\n";
    }
  }
  std::cout << "simulation took " << t << " seconds, " << (insns_retired / t) << " insns per second\n";
  stopCapstone();
  delete s;
  delete ss;
  delete sm0;
  delete sm1;
  return (incorrect or not passed) ? 1 : 0;
}
