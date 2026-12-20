#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <string>
#include <vector>
#include <cerrno>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#include "interpret.hh"
#include "disassemble.hh"
#include "helper.hh"
#include "globals.hh"
#include "uart16550.hh"
#include "mac_board.hh"
#include "fp_iss.hh"

/* somerset PowerPC user-level ISS (see interpret.hh).  Instruction fields use
 * the PowerPC books' big-endian bit numbering only in comments; the code
 * shifts from the LSB end. */

state_t::~state_t() {}

void initState(state_t *s) {
  s->pc = 0;
  for(uint32_t i = 0; i < N_ARCH_REGS; i++) {
    s->r[i] = 0;
  }
  for(uint32_t i = 0; i < 32; i++) {
    s->f[i] = 0;
  }
  s->fpscr = 0;
  s->resv_valid = false;
  s->brk = false;
  s->error_mode = false;
  s->icnt = 0;
}

std::ostream &operator<<(std::ostream &out, const state_t &s) {
  out << std::hex;
  out << "pc " << s.pc << "\n";
  for(uint32_t i = 0; i < 32; i++) {
    out << "r" << std::dec << i << std::hex << " " << s.gpr(i) << ((i % 4 == 3) ? "\n" : "  ");
  }
  out << "cr " << s.get_cr() << "  lr " << s.r[AR_LR] << "  ctr " << s.r[AR_CTR]
      << "  xer " << s.get_xer() << "  fpscr " << s.fpscr << "\n";
  if(s.oea) {
    out << "msr " << s.msr << "  srr0 " << s.srr0 << "  srr1 " << s.srr1 << "  dec " << s.dec
	<< "  dec_pending " << s.dec_pending << "  tb " << s.tb << "\n";
    out << std::dec << "exceptions:";
    for(uint32_t v = 0; v < 32; v++) {
      if(s.exc_count[v]) {
	out << " 0x" << std::hex << (v << 8) << std::dec << "=" << s.exc_count[v];
      }
    }
    out << "\n";
  }
  out << std::dec;
  return out;
}

/* memory: sparse_mem holds the big-endian image */
static inline uint8_t be(uint8_t x) {
  return x;
}
static inline uint16_t be(uint16_t x) {
  return __builtin_bswap16(x);
}
static inline uint32_t be(uint32_t x) {
  return __builtin_bswap32(x);
}
static inline uint64_t be(uint64_t x) {
  return __builtin_bswap64(x);
}
/* an exception raised partway through an instruction (translation,
 * alignment): execPPC vectors to it.  DAR/DSISR are already set; the cause
 * bits go to SRR1. */
struct ppc_exc_t {
  uint32_t vec;
  uint32_t cause;
};

/* the exception the executing instruction raised (vec 0: none).  A helper
 * that faults records it and returns; the decoder checks after each access
 * and does goto handle_exception before any write-back, and execPPC takes it
 * (interp_rv64's structure: a C++ throw per guest exception made fault-heavy
 * code orders of magnitude slower).  EXC_HALT: the ISS stops (error_mode). */
#define EXC_HALT 1u
static ppc_exc_t g_exc = {0, 0};
static inline void raise_exc(uint32_t vec, uint32_t cause) {
  if(g_exc.vec == 0) {
    g_exc = ppc_exc_t{vec, cause};
  }
}

static void halt_error(state_t *s, const char *why, uint32_t insn);

static void halt_unsupported(state_t *s, const char *why, uint32_t addr) {
  std::cerr << "ISS: " << why << " (address " << std::hex << addr << ") at pc " << s->pc << std::dec << "\n";
  s->brk = true;
  s->error_mode = true;
  raise_exc(EXC_HALT, 0);
}

/* --system: physical accesses above 0xf0000000 go to the board's devices */
static uint32_t io_ld(state_t *s, uint32_t pa, uint32_t size) {
  if(s->io_ld_hook) {
    return static_cast<uint32_t>(s->io_ld_hook(pa, size));
  }
  if(size == 1 and (pa & ~7u) == UART_PA) {
    return s->uart->read_reg(pa & 7);
  }
  halt_unsupported(s, "bus error (load)", pa);
  return 0;
}
static void io_st(state_t *s, uint32_t pa, uint32_t size, uint32_t v) {
  if(size == 1 and (pa & ~7u) == UART_PA) {
    if(not s->io_ld_hook) {
      s->uart->write_reg(pa & 7, static_cast<uint8_t>(v));
    }
    return;
  }
  if(size == 4 and pa == SIMCTL_PA) {
    s->exit_code = static_cast<int32_t>(v);
    s->brk = true;
    return;
  }
  if(size == 4 and pa == IRQTMR_PA) {
    /* under the checker the RTL's side owns the line (top.cc) */
    if(not s->io_ld_hook) {
      s->ext_int = false;
      s->irq_deadline = (v == 0) ? ~0ull : s->icnt + v;
    }
    return;
  }
  halt_unsupported(s, "bus error (store)", pa);
}
static inline bool is_io(state_t *s, uint32_t pa) {
  return s->oea and pa >= 0xf0000000u;
}
template <typename T>
static T phys_ld(state_t *s, uint32_t pa) {
  if(s->mac and pa >= s->mac->ram_size) {
    if(pa >= 0xff000000u) {
      /* the ROM, seen four times */
      return be(s->mem.get<T>(0xffc00000u | (pa & 0x3fffffu)));
    }
    return static_cast<T>(s->mac->ld(pa, sizeof(T)));
  }
  if(s->ram_top and pa >= s->ram_top) {
    if(pa >= 0xff000000u) {
      return be(s->mem.get<T>(0xffc00000u | (pa & 0x3fffffu)));
    }
    return static_cast<T>(s->io_ld_hook(pa, sizeof(T)));
  }
  if(is_io(s, pa)) {
    return static_cast<T>(io_ld(s, pa, sizeof(T)));
  }
  return be(s->mem.get<T>(pa));
}
template <typename T>
static void phys_st(state_t *s, uint32_t pa, T v) {
  if(((pa ^ s->watch_pa) & ~3u) == 0 or (((pa + sizeof(T) - 1) ^ s->watch_pa) & ~3u) == 0) {
    std::cerr << std::hex << "WATCH st pa " << pa << " size " << sizeof(T) << " val "
	      << static_cast<uint64_t>(v) << " pc " << s->pc << std::dec << " icnt " << s->icnt << "\n";
  }
  if(s->mac and pa >= s->mac->ram_size) {
    if(pa < 0xff000000u) {
      s->mac->st(pa, sizeof(T), static_cast<uint64_t>(v));
    }
    return;   /* a ROM store is dropped */
  }
  if(s->ram_top and pa >= s->ram_top) {
    if(s->sys_ctl and (sizeof(T) == 4) and (pa == SIMCTL_PA)) {
      io_st(s, pa, 4, static_cast<uint32_t>(v));
    }
    return;
  }
  if(is_io(s, pa)) {
    io_st(s, pa, sizeof(T), static_cast<uint32_t>(v));
    return;
  }
  s->mem.set<T>(pa, be(v));
}

/* ---- translation (OEA, the 604's: BATs, segments, hashed page table) ---- */
enum class acc_t { fetch, load, store };

/* ISI cause bits (SRR1) and DSI cause bits (DSISR) */
#define XC_NOXLATE 0x40000000u   /* no BAT, no PTE */
#define XC_NOEXEC  0x10000000u   /* ISI: N=1 segment or guarded page */
#define XC_PROT    0x08000000u   /* protection */
#define XC_STORE   0x02000000u   /* DSI: the access was a store */

static void xlate_fault(state_t *s, uint32_t ea, acc_t acc, uint32_t cause) {
  if(acc == acc_t::fetch) {
    raise_exc(0x400, cause);
    return;
  }
  s->dar = ea;
  s->dsisr = cause | ((acc == acc_t::store) ? XC_STORE : 0);
  raise_exc(0x300, 0);
}

/* BAT n maps ea when its valid bit for the current privilege is set and ea
 * matches BEPI outside the block-length mask; PA = BRPN with the masked EA
 * bits passed through.  *pp = the block's PP. */
static bool bat_xlate(state_t *s, const uint32_t (*bat)[2], uint32_t ea, uint32_t *pa, uint32_t *pp) {
  for(uint32_t n = 0; n < 4; n++) {
    const uint32_t u = bat[n][0], l = bat[n][1];
    if(not (u & ((s->msr & MSR_PR) ? 1u : 2u))) {
      continue;
    }
    const uint32_t mask = ~(((u >> 2) & 0x7ffu) << 17) & 0xfffe0000u;
    if((ea & mask) != (u & mask)) {
      continue;
    }
    *pa = (l & mask) | (ea & ~mask);
    *pp = l & 3;
    return true;
  }
  return false;
}

/* EA -> PA for one access of a page (the caller splits page crossers).  The
 * walk sets R on every permitted access and C on every permitted store, by
 * rewriting PTE word 1 (no R/C update when the access faults). */
/* set while the gdb stub translates: no R/C update (a debugger read must not
 * change what the guest sees) */
static bool g_dbg_xlate = false;
static uint32_t xlate(state_t *s, uint32_t ea, acc_t acc) {
  const bool fetch = (acc == acc_t::fetch);
  const bool store = (acc == acc_t::store);
  if(not (s->msr & (fetch ? MSR_IR : MSR_DR))) {
    return ea;
  }
  uint32_t pa = 0, pp = 0;
  if(bat_xlate(s, fetch ? s->ibat : s->dbat, ea, &pa, &pp)) {
    if(pp == 0 or (store and pp != 2)) {
      xlate_fault(s, ea, acc, XC_PROT);
      return 0;
    }
    return pa;
  }
  const uint32_t srv = s->sr[ea >> 28];
  if(srv & 0x80000000u) {
    if(fetch) {
      xlate_fault(s, ea, acc, XC_NOEXEC);
      return 0;
    }
    halt_unsupported(s, "direct-store segment (T=1)", ea);
    return 0;
  }
  if(fetch and (srv & 0x10000000u)) {
    xlate_fault(s, ea, acc, XC_NOEXEC);
    return 0;
  }
  const uint32_t vsid = srv & 0xffffffu;
  const uint32_t pi = (ea >> 12) & 0xffffu;
  const uint32_t key = (s->msr & MSR_PR) ? ((srv >> 29) & 1) : ((srv >> 30) & 1);
  const uint32_t hash = (vsid & 0x7ffffu) ^ pi;
  for(uint32_t h = 0; h < 2; h++) {
    const uint32_t hh = h ? (~hash & 0x7ffffu) : hash;
    const uint32_t pteg = (s->sdr1 & 0xfe000000u) |
      ((((s->sdr1 >> 16) & 0x1ffu) | ((hh >> 10) & s->sdr1 & 0x1ffu)) << 16) | ((hh & 0x3ffu) << 6);
    const uint32_t want = 0x80000000u | (vsid << 7) | (h << 6) | (pi >> 10);
    for(uint32_t i = 0; i < 8; i++) {
      const uint32_t pte = pteg + 8 * i;
      if(phys_ld<uint32_t>(s, pte) != want) {
	continue;
      }
      const uint32_t w1 = phys_ld<uint32_t>(s, pte + 4);
      pp = w1 & 3;
      const bool ok = key ? (pp != 0 and (not store or pp == 2)) : (not store or pp != 3);
      if(not ok) {
	xlate_fault(s, ea, acc, XC_PROT);
	return 0;
      }
      if(fetch and (w1 & 0x8)) {   /* G: no fetch from guarded storage */
	xlate_fault(s, ea, acc, XC_NOEXEC);
	return 0;
      }
      const uint32_t nw1 = w1 | 0x100u | (store ? 0x80u : 0);
      if(nw1 != w1 and not g_dbg_xlate) {
	phys_st<uint32_t>(s, pte + 4, nw1);
      }
      return (w1 & 0xfffff000u) | (ea & 0xfffu);
    }
  }
  xlate_fault(s, ea, acc, XC_NOXLATE);
  return 0;
}

/* a data access of sizeof(T) bytes.  A page crosser translates both pages
 * before touching either (a store faults whole); a fault on the second page
 * reports that page's first byte in DAR, so the OS maps the page that
 * missed. */
/* --watchva: an access of size n at ea touching the watched logical word */
static inline bool watch_hit(const state_t *s, uint32_t ea, uint32_t n) {
  return ((ea ^ s->watch_va) & ~3u) == 0 or (((ea + n - 1) ^ s->watch_va) & ~3u) == 0;
}
static void align_fault(state_t *s, uint32_t ea, uint32_t insn);
/* the executing instruction (execPPC): an LE alignment fault's DSISR */
static uint32_t g_insn = 0;
/* MSR[LE], the 604's "PowerPC little-endian" (PEM 3.1.4): an access of n < 8
 * bytes goes to ea ^ (8 - n) inside its doubleword, with no byte swap, and one
 * that is not naturally aligned takes the alignment exception (DAR = the
 * instruction's EA, before the munge) */
template <typename T>
static uint32_t le_ea(state_t *s, uint32_t ea) {
  if(not (s->msr & MSR_LE)) {
    return ea;
  }
  if(ea & (sizeof(T) - 1)) {
    align_fault(s, ea, g_insn);
    return ea;
  }
  return (sizeof(T) < 8) ? (ea ^ static_cast<uint32_t>(8 - sizeof(T))) : ea;
}
/* the fetch address: in LE mode the two words of a doubleword swap */
static inline uint32_t fetch_ea(const state_t *s) {
  return (s->msr & MSR_LE) ? (s->pc ^ 4u) : s->pc;
}
template <typename T>
static T ld_mem(state_t *s, uint32_t ea) {
  ea = le_ea<T>(s, ea);
  if(g_exc.vec) {
    return 0;
  }
  const uint32_t pa = xlate(s, ea, acc_t::load);
  if(g_exc.vec) {
    return 0;
  }
  if((ea & 0xfffu) + sizeof(T) <= 0x1000u) {
    const T v = phys_ld<T>(s, pa);
    if(watch_hit(s, ea, sizeof(T))) {
      std::cerr << std::hex << "WATCHVA ld ea " << ea << " pa " << pa << " size " << sizeof(T) << " val "
		<< static_cast<uint64_t>(v) << " pc " << s->pc << " r1 " << s->gpr(1) << std::dec
		<< " icnt " << s->icnt << "\n";
    }
    return v;
  }
  const uint32_t pa2 = xlate(s, (ea + sizeof(T) - 1) & ~0xfffu, acc_t::load);
  if(g_exc.vec) {
    return 0;
  }
  T v = 0;
  for(uint32_t i = 0; i < sizeof(T); i++) {
    const uint32_t b = ea + i;
    const uint32_t bpa = ((b ^ ea) & ~0xfffu) ? (pa2 | (b & 0xfffu)) : (pa + i);
    s->io_ld_cont = (i != 0);
    v = static_cast<T>((v << 8) | phys_ld<uint8_t>(s, bpa));
  }
  s->io_ld_cont = false;
  return v;
}
template <typename T>
static void st_mem(state_t *s, uint32_t ea, T v) {
  ea = le_ea<T>(s, ea);
  if(g_exc.vec) {
    return;
  }
  const uint32_t pa = xlate(s, ea, acc_t::store);
  if(g_exc.vec) {
    return;
  }
  if(watch_hit(s, ea, sizeof(T))) {
    std::cerr << std::hex << "WATCHVA st ea " << ea << " pa " << pa << " size " << sizeof(T) << " val "
	      << static_cast<uint64_t>(v) << " pc " << s->pc << " r1 " << s->gpr(1) << std::dec
	      << " icnt " << s->icnt << "\n";
  }
  if((ea & 0xfffu) + sizeof(T) <= 0x1000u) {
    phys_st<T>(s, pa, v);
    return;
  }
  const uint32_t pa2 = xlate(s, (ea + sizeof(T) - 1) & ~0xfffu, acc_t::store);
  if(g_exc.vec) {
    return;
  }
  for(uint32_t i = 0; i < sizeof(T); i++) {
    const uint32_t b = ea + i;
    const uint32_t bpa = ((b ^ ea) & ~0xfffu) ? (pa2 | (b & 0xfffu)) : (pa + i);
    phys_st<uint8_t>(s, bpa, static_cast<uint8_t>(v >> (8 * (sizeof(T) - 1 - i))));
  }
}

/* the decoder's loads and stores: a fault stops the instruction at its
 * handle_exception label before any write-back (dst keeps its old value, so
 * a faulting lwz r3,0(r3) can be restarted).  LDF applies f to the loaded
 * value; LD applies nothing. */
#define LDF(T, ea, dst, f) do {			\
    const T t_ld = ld_mem<T>(s, (ea));		\
    if(g_exc.vec) {				\
      goto handle_exception;			\
    }						\
    (dst) = f(t_ld);				\
  } while(0)
#define LD(T, ea, dst) LDF(T, ea, dst, )
#define ST(T, ea, v) do {			\
    st_mem<T>(s, (ea), (v));			\
    if(g_exc.vec) {				\
      goto handle_exception;			\
    }						\
  } while(0)

/* the timebase: --mac's from the time, else one tick per call of execPPC */
static uint64_t tb_now(state_t *s) {
  return s->mac ? s->mac->tb_read() : s->tb;
}

uint32_t get_insn_word(state_t *s) {
  const ppc_exc_t saved = g_exc;
  g_exc = ppc_exc_t{0, 0};
  const uint32_t pa = xlate(s, fetch_ea(s), acc_t::fetch);
  const uint32_t w = g_exc.vec ? 0 : phys_ld<uint32_t>(s, pa);
  g_exc = saved;
  return w;
}

/* --dumpva: a data address's translation and word, as a load would see them */
void debug_va(state_t *s, uint32_t va) {
  const uint32_t pa = xlate(s, va, acc_t::load);
  if(g_exc.vec) {
    g_exc = ppc_exc_t{0, 0};
    std::cerr << std::hex << "va " << va << " faults" << std::dec << "\n";
    return;
  }
  std::cerr << std::hex << "va " << va << " -> pa " << pa << " = " << phys_ld<uint32_t>(s, pa) << std::dec << "\n";
}

/* --dumppa: the word at a physical address */
void debug_pa(state_t *s, uint32_t pa) {
  std::cerr << std::hex << "pa " << pa << " = " << phys_ld<uint32_t>(s, pa) << std::dec << "\n";
}

/* the gdb stub: a byte at a data address, translated as a load or store
 * would (MSR[DR]), without raising anything.  false: it would fault, or it
 * is a device (a debugger read must not have a device's side effects). */
static bool dbg_pa(state_t *s, uint32_t va, bool store, uint32_t *pa) {
  const ppc_exc_t saved = g_exc;
  const uint32_t dar = s->dar, dsisr = s->dsisr;
  g_exc = ppc_exc_t{0, 0};
  g_dbg_xlate = true;
  *pa = xlate(s, va, store ? acc_t::store : acc_t::load);
  g_dbg_xlate = false;
  const bool ok = (g_exc.vec == 0);
  g_exc = saved;
  s->dar = dar;
  s->dsisr = dsisr;
  if(not ok) {
    return false;
  }
  if(s->mac) {
    return *pa < s->mac->ram_size or *pa >= 0xff000000u;
  }
  if(s->ram_top) {
    return *pa < s->ram_top;
  }
  return not is_io(s, *pa);
}
bool dbg_rd8(state_t *s, uint32_t va, uint8_t &v) {
  uint32_t pa = 0;
  if(not dbg_pa(s, va, false, &pa)) {
    return false;
  }
  v = phys_ld<uint8_t>(s, pa);
  return true;
}
bool dbg_wr8(state_t *s, uint32_t va, uint8_t v) {
  uint32_t pa = 0;
  if(not dbg_pa(s, va, true, &pa)) {
    return false;
  }
  phys_st<uint8_t>(s, pa, v);
  return true;
}

/* the instruction at pc, if its fetch would not fault (an ISI is not an
 * instruction started, for --bintrace) */
bool fetch_insn_word(state_t *s, uint32_t &inst) {
  const uint32_t pa = xlate(s, fetch_ea(s), acc_t::fetch);
  if(g_exc.vec) {
    g_exc = ppc_exc_t{0, 0};
    return false;
  }
  inst = phys_ld<uint32_t>(s, pa);
  return true;
}

/* --system: vector to an exception.  SRR1 = the saved MSR bits plus the
 * cause; the new MSR keeps ME, IP and ILE and clears the rest (LE = ILE). */
static void take_exc(state_t *s, uint32_t vec, uint32_t srr0, uint32_t cause) {
  s->exc_count[(vec >> 8) & 31]++;
  s->srr0 = srr0;
  s->srr1 = (s->msr & MSR_SRR1_MASK) | cause;
  s->msr &= (MSR_ME | MSR_IP | MSR_ILE);
  if(s->msr & MSR_ILE) {
    s->msr |= MSR_LE;
  }
  s->pc = ((s->msr & MSR_IP) ? 0xfff00000u : 0) | vec;
}

/* program exception SRR1 causes */
#define PX_ILLEGAL 0x00080000u
#define PX_PRIV    0x00040000u
#define PX_TRAP    0x00020000u

/* the alignment exception's DSISR (PEM 6.4.6): the instruction's opcode
 * bits, rD/rS, and rA for the update forms */
static uint32_t align_dsisr(uint32_t insn) {
  const uint32_t opcd = insn >> 26;
  uint32_t v = 0;
  if(opcd == 31) {
    v |= ((insn >> 1) & 3) << 15;          /* insn[29:30] -> DSISR[15:16] */
    v |= ((insn >> 6) & 1) << 14;          /* insn[25] -> DSISR[17] */
    v |= ((insn >> 7) & 0xf) << 10;        /* insn[21:24] -> DSISR[18:21] */
  }
  else {
    v |= ((insn >> 26) & 1) << 14;         /* insn[5] -> DSISR[17] */
    v |= ((insn >> 27) & 0xf) << 10;       /* insn[1:4] -> DSISR[18:21] */
  }
  v |= ((insn >> 21) & 31) << 5;           /* rD/rS -> DSISR[22:26] */
  v |= (insn >> 16) & 31;                  /* rA -> DSISR[27:31] */
  return v;
}
static void align_fault(state_t *s, uint32_t ea, uint32_t insn) {
  s->dar = ea;
  s->dsisr = align_dsisr(insn);
  raise_exc(0x600, 0);
}

/* --system: a supervisor-only instruction in problem state */
static bool need_sup(state_t *s) {
  if(s->msr & MSR_PR) {
    raise_exc(0x700, PX_PRIV);
    return true;
  }
  return false;
}

/* --system: mfspr/mtspr of an OEA SPR (XER, LR and CTR stay in exec_x31).  SPR
 * numbers with bit 4 set are supervisor-only.  An SPR the 604e lacks is an
 * illegal instruction (reported once, to see what an OS pokes). */
static bool oea_spr(state_t *s, uint32_t spr, bool mt, uint32_t rd) {
  if(spr & 0x10) {
    if(need_sup(s)) {
      return true;
    }
  }
  const uint32_t v = s->gpr(rd);
  uint32_t *reg = nullptr;
  static uint32_t pmu[8] = {0};   /* MMCR0/1, PMC1-4, SIA, SDA: storage only */
  switch(spr)
    {
    case 18:  reg = &s->dsisr; break;
    case 19:  reg = &s->dar; break;
    case 22:
      if(s->mac) {   /* --mac: from the time */
	if(mt) {
	  s->mac->dec_write(v);
	}
	else {
	  s->gpr(rd) = s->mac->dec_read();
	}
	return true;
      }
      reg = &s->dec;
      if(s->tb_ext and not mt) {
	s->tb_read_rd = static_cast<int32_t>(rd);
      }
      break;
    case 25:  reg = &s->sdr1; break;
    case 26:  reg = &s->srr0; break;
    case 27:  reg = &s->srr1; break;
    case 272: case 273: case 274: case 275:
      reg = &s->sprg[spr - 272];
      break;
    case 282: reg = &s->ear; break;
    case 268: case 269:   /* TBL/TBU: read only (mftb's numbers) */
      if(mt) {
	raise_exc(0x700, PX_ILLEGAL);
	return true;
      }
      s->gpr(rd) = static_cast<uint32_t>((spr == 268) ? tb_now(s) : (tb_now(s) >> 32));
      if(s->tb_ext) {
	s->tb_read_rd = static_cast<int32_t>(rd);
      }
      return true;
    case 284: case 285:   /* TBL/TBU: write only */
      if(not mt) {
	raise_exc(0x700, PX_ILLEGAL);
	return true;
      }
      if(s->mac) {
	if(spr == 284) {
	  s->mac->tb_write(~0xffffffffull, v);
	}
	else {
	  s->mac->tb_write(0xffffffffull, static_cast<uint64_t>(v) << 32);
	}
	return true;
      }
      s->tb = (spr == 284) ? ((s->tb & ~0xffffffffull) | v) :
	((s->tb & 0xffffffffull) | (static_cast<uint64_t>(v) << 32));
      return true;
    case 287:             /* PVR: read only */
      if(not mt) {
	s->gpr(rd) = PVR_CPU;
      }
      return true;
    case 1008: reg = &s->hid0; break;
    case 1009: reg = &s->hid1; break;
    case 1010: reg = &s->iabr; break;
    case 1013: reg = &s->dabr; break;
    case 1023: reg = &s->pir; break;
#ifdef PPC_750
    case 1017:            /* L2CR: no L2 model; a global invalidate (L2I) is
			   * done at once, so L2IP (bit 31) always reads 0 */
      if(mt) {
	s->l2cr = v & ~1u;
      }
      else {
	s->gpr(rd) = s->l2cr;
      }
      return true;
    case 1019: reg = &s->ictc; break;
    case 1020: case 1021: /* THRM1/2: a valid (V) threshold compares at once,
			   * the junction never past it: TIV set, TIN clear */
      if(mt) {
	s->thrm[spr - 1020] = v & ~(THRM_TIN | THRM_TIV);
      }
      else {
	const uint32_t t = s->thrm[spr - 1020];
	s->gpr(rd) = (t & THRM_V) ? (t | THRM_TIV) : t;
      }
      return true;
    case 1022: reg = &s->thrm[2]; break;
#endif
    case 952: case 953: case 954: case 955: case 956: case 957: case 958: case 959:
      reg = &pmu[spr - 952];
      break;
    default:
      if(spr >= 528 and spr <= 543) {
	const uint32_t n = (spr - 528) & 7;
	reg = (spr < 536) ? &s->ibat[n >> 1][n & 1] : &s->dbat[n >> 1][n & 1];
	break;
      }
      {
	static bool reported[1024] = {false};
	if(not reported[spr]) {
	  reported[spr] = true;
	  fprintf(stderr, "ISS: %s of unimplemented spr %u at pc 0x%x\n", mt ? "mtspr" : "mfspr", spr, s->pc);
	}
      }
      raise_exc(0x700, PX_ILLEGAL);
      return true;
    }
  if(mt) {
    *reg = v;
  }
  else {
    s->gpr(rd) = *reg;
  }
  return true;
}

static inline uint32_t sext16(uint32_t x) {
  return static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(x)));
}
static inline uint32_t sext8(uint32_t x) {
  return static_cast<uint32_t>(static_cast<int32_t>(static_cast<int8_t>(x)));
}

/* MASK(mb, me) of rlwinm & co: bits mb..me in IBM numbering, wrapping when mb > me */
static inline uint32_t rot_mask(uint32_t mb, uint32_t me) {
  const uint32_t a = 0xffffffffu >> mb;
  const uint32_t b = 0xffffffffu << (31 - me);
  return (mb <= me) ? (a & b) : (a | b);
}
static inline uint32_t rotl32(uint32_t x, uint32_t n) {
  n &= 31;
  return (n == 0) ? x : ((x << n) | (x >> (32 - n)));
}

/* CR field f (field 0 = the architected CR's bits 31:28) */
static inline void set_crf(state_t *s, uint32_t f, uint32_t v4) {
  s->r[AR_CR0 + f] = v4 & 0xf;
}
static inline uint32_t get_crf(state_t *s, uint32_t f) {
  return s->r[AR_CR0 + f] & 0xf;
}
/* CR bit b in IBM numbering (0 = CR0[LT]): field b/4, bit 3 - b%4 of it */
static inline uint32_t get_crb(state_t *s, uint32_t b) {
  return (get_crf(s, b >> 2) >> (3 - (b & 3))) & 1;
}
static inline void set_crb(state_t *s, uint32_t b, uint32_t v) {
  const uint32_t m = 1u << (3 - (b & 3));
  const uint32_t old = get_crf(s, b >> 2);
  set_crf(s, b >> 2, v ? (old | m) : (old & ~m));
}
/* the CR field a signed compare against 0 makes, plus XER.SO (record forms) */
static inline uint32_t cmp_bits(state_t *s, int32_t a, int32_t b) {
  const uint32_t so = (s->xer() & XER_SO) ? 1 : 0;
  return ((a < b) ? 8 : (a > b) ? 4 : 2) | so;
}
static inline uint32_t cmpl_bits(state_t *s, uint32_t a, uint32_t b) {
  const uint32_t so = (s->xer() & XER_SO) ? 1 : 0;
  return ((a < b) ? 8 : (a > b) ? 4 : 2) | so;
}
static inline void record(state_t *s, uint32_t v) {
  set_crf(s, 0, cmp_bits(s, static_cast<int32_t>(v), 0));
}
static inline void set_ca(state_t *s, bool ca) {
  s->r[AR_CA] = ca ? 1 : 0;
}
static inline uint32_t get_ca(state_t *s) {
  return s->r[AR_CA] & 1;
}
/* OE=1 forms: OV = this result's overflow, SO |= OV */
static inline void set_ov(state_t *s, bool ov) {
  if(ov) {
    s->xer() |= (XER_OV | XER_SO);
  }
  else {
    s->xer() &= ~XER_OV;
  }
}

/* a + b + cin: the sum, with CA and signed overflow */
static inline uint32_t add3(uint32_t a, uint32_t b, uint32_t cin, bool *ca, bool *ov) {
  const uint64_t w = static_cast<uint64_t>(a) + b + cin;
  const uint32_t r = static_cast<uint32_t>(w);
  *ca = (w >> 32) != 0;
  *ov = ((~(a ^ b) & (a ^ r)) >> 31) != 0;
  return r;
}

static void halt_error(state_t *s, const char *why, uint32_t insn) {
  std::cerr << "ISS: " << why << " at pc " << std::hex << s->pc << ": insn " << insn
	    << " " << getAsmString(insn, s->pc) << std::dec << "\n";
  s->brk = true;
  s->error_mode = true;
}

/* --user: a guest NUL-terminated string */
static std::string guest_str(state_t *s, uint32_t a) {
  std::string r;
  for(char c = static_cast<char>(s->mem.get<uint8_t>(a)); c != 0; c = static_cast<char>(s->mem.get<uint8_t>(++a))) {
    r.push_back(c);
  }
  return r;
}

/* --user: host struct statx -> the guest's (big-endian, same layout) */
static void put_statx(state_t *s, uint32_t a, const struct statx &x) {
  for(uint32_t i = 0; i < 256; i++) {
    s->mem.set<uint8_t>(a + i, 0);
  }
  st_mem<uint32_t>(s, a + 0, x.stx_mask);
  st_mem<uint32_t>(s, a + 4, x.stx_blksize);
  st_mem<uint64_t>(s, a + 8, x.stx_attributes);
  st_mem<uint32_t>(s, a + 16, x.stx_nlink);
  st_mem<uint32_t>(s, a + 20, x.stx_uid);
  st_mem<uint32_t>(s, a + 24, x.stx_gid);
  st_mem<uint16_t>(s, a + 28, x.stx_mode);
  st_mem<uint64_t>(s, a + 32, x.stx_ino);
  st_mem<uint64_t>(s, a + 40, x.stx_size);
  st_mem<uint64_t>(s, a + 48, x.stx_blocks);
  st_mem<uint64_t>(s, a + 56, x.stx_attributes_mask);
  const struct statx_timestamp *ts[4] = {&x.stx_atime, &x.stx_btime, &x.stx_ctime, &x.stx_mtime};
  for(uint32_t i = 0; i < 4; i++) {
    st_mem<uint64_t>(s, a + 64 + 16 * i, static_cast<uint64_t>(ts[i]->tv_sec));
    st_mem<uint32_t>(s, a + 72 + 16 * i, ts[i]->tv_nsec);
  }
  st_mem<uint32_t>(s, a + 128, x.stx_rdev_major);
  st_mem<uint32_t>(s, a + 132, x.stx_rdev_minor);
  st_mem<uint32_t>(s, a + 136, x.stx_dev_major);
  st_mem<uint32_t>(s, a + 140, x.stx_dev_minor);
}

/* --user: the ppc32 open flags the host spells differently (O_DIRECTORY,
 * O_NOFOLLOW, O_LARGEFILE, O_DIRECT); the low ones and O_CLOEXEC agree */
static int host_open_flags(uint32_t f) {
  int h = static_cast<int>(f & (03 | 0100 | 0200 | 0400 | 01000 | 02000 | 04000 | 010000 | 02000000));
  if(f & 040000) {
    h |= O_DIRECTORY;
  }
  if(f & 0100000) {
    h |= O_NOFOLLOW;
  }
  return h;
}

/* --user: Linux ppc32 syscall emulation, enough for static glibc and gfortran
 * programs (CFP95).  Number in r0, args in r3-r8, result in r3; an error
 * returns the positive errno with CR0.SO set.  File descriptors are the
 * host's (0-2 shared).  A 64-bit argument takes an aligned register pair. */
bool syscall_writes_memory(uint32_t num) {
  switch(num)
    {
    case 1:     /* exit, exit_group: the final memory compare */
    case 234:
    case 3:     /* read */
    case 140:   /* _llseek */
    case 383:   /* statx */
    case 45:    /* brk */
    case 192:   /* mmap2 */
    case 173:   /* rt_sigaction */
    case 190:   /* ugetrlimit */
    case 359:   /* getrandom */
      return true;
    default:
      return false;
    }
}

void emu_syscall(state_t *s) {
  s->sc_wr.clear();
  const uint32_t num = s->gpr(0);
  const uint32_t a0 = s->gpr(3), a1 = s->gpr(4), a2 = s->gpr(5), a3 = s->gpr(6);
  const uint32_t a4 = s->gpr(7);
  int64_t r = 0;   /* host-style: negative = -errno */
  auto host = [](int64_t v) {
    return (v < 0) ? -static_cast<int64_t>(errno) : v;
  };
  switch(num)
    {
    case 1:     /* exit */
    case 234:   /* exit_group */
      s->exit_code = static_cast<int32_t>(a0);
      s->brk = true;
      return;
    case 3: {   /* read */
      std::vector<uint8_t> b(a2);
      r = host(read(static_cast<int>(a0), b.data(), a2));
      for(int64_t i = 0; i < r; i++) {
	s->mem.set<uint8_t>(a1 + i, b[i]);
      }
      if(r > 0) {
	s->sc_wr.emplace_back(a1, static_cast<uint32_t>(r));
      }
      break;
    }
    case 4: {   /* write */
      std::vector<uint8_t> b(a2);
      for(uint32_t i = 0; i < a2; i++) {
	b[i] = s->mem.get<uint8_t>(a1 + i);
      }
      if(a0 == 1) {
	fflush(stdout);
      }
      r = host(write((a0 == 1) ? s->guest_stdout : static_cast<int>(a0), b.data(), a2));
      break;
    }
    case 6:     /* close */
      r = (a0 <= 2) ? 0 : host(close(static_cast<int>(a0)));
      break;
    case 286:   /* openat */
      r = host(openat(static_cast<int32_t>(a0) == -100 ? AT_FDCWD : static_cast<int>(a0),
		      guest_str(s, a1).c_str(), host_open_flags(a2), a3));
      break;
    case 140: { /* _llseek(fd, hi, lo, *result, whence) */
      const off_t off = static_cast<off_t>((static_cast<uint64_t>(a1) << 32) | a2);
      r = host(lseek(static_cast<int>(a0), off, static_cast<int>(a4)));
      if(r >= 0) {
	st_mem<uint64_t>(s, a3, static_cast<uint64_t>(r));
	s->sc_wr.emplace_back(a3, 8);
	r = 0;
      }
      break;
    }
    case 194:   /* ftruncate64(fd, pad, hi, lo) */
      r = host(ftruncate(static_cast<int>(a0), static_cast<off_t>((static_cast<uint64_t>(a2) << 32) | a3)));
      break;
    case 383: { /* statx(dirfd, path, flags, mask, *buf) */
      struct statx x;
      r = host(statx(static_cast<int32_t>(a0) == -100 ? AT_FDCWD : (a0 == 1) ? s->guest_stdout : static_cast<int>(a0),
		     guest_str(s, a1).c_str(), static_cast<int>(a2), a3, &x));
      if(r == 0) {
	put_statx(s, a4, x);
	s->sc_wr.emplace_back(a4, 256);
      }
      break;
    }
    case 54:    /* ioctl: no terminals here */
      r = -ENOTTY;
      break;
    case 296:   /* readlinkat (/proc/self/exe for gfortran's backtrace) */
      r = -ENOENT;
      break;
    case 45:    /* brk: grow or shrink, never below the image */
      if(a0 >= s->brk_base) {
	for(uint32_t p = s->brk_cur; p < a0; p++) {
	  s->mem.set<uint8_t>(p, 0);
	}
	if(a0 > s->brk_cur) {
	  s->sc_wr.emplace_back(s->brk_cur, a0 - s->brk_cur);
	}
	s->brk_cur = a0;
      }
      r = s->brk_cur;
      break;
    case 192: { /* mmap2: anonymous only, a bump allocator */
      if(static_cast<int32_t>(a4) != -1) {
	r = -ENODEV;
	break;
      }
      const uint32_t len = (a1 + 4095) & ~4095u;
      const uint32_t at = (a3 & 0x10) ? a0 : s->mmap_cur;   /* MAP_FIXED */
      for(uint32_t i = 0; i < len; i++) {
	s->mem.set<uint8_t>(at + i, 0);
      }
      s->sc_wr.emplace_back(at, len);
      if(not (a3 & 0x10)) {
	s->mmap_cur += len;
      }
      r = at;
      break;
    }
    case 91:    /* munmap */
    case 125:   /* mprotect */
    case 300:   /* set_robust_list */
      r = 0;
      break;
    case 232:   /* set_tid_address */
      r = 1000;
      break;
    case 173:   /* rt_sigaction: no handlers; the old action reads as default */
      if(a2 != 0) {
	for(uint32_t i = 0; i < 20; i++) {
	  s->mem.set<uint8_t>(a2 + i, 0);
	}
	s->sc_wr.emplace_back(a2, 20);
      }
      r = 0;
      break;
    case 174:   /* rt_sigprocmask */
      r = 0;
      break;
    case 190:   /* ugetrlimit: unlimited, an 8MB stack */
      st_mem<uint32_t>(s, a1, (a0 == 3) ? (8u << 20) : ~0u);
      st_mem<uint32_t>(s, a1 + 4, ~0u);
      s->sc_wr.emplace_back(a1, 8);
      r = 0;
      break;
    case 359:   /* getrandom: deterministic bytes */
      for(uint32_t i = 0; i < a1; i++) {
	s->mem.set<uint8_t>(a0 + i, static_cast<uint8_t>(0xa5 ^ (i * 13)));
      }
      s->sc_wr.emplace_back(a0, a1);
      r = a1;
      break;
    default:
      fprintf(stderr, "ISS: unimplemented syscall %u at pc 0x%x\n", num, s->pc);
      r = -ENOSYS;
      break;
    }
  const bool err = (r < 0) and (r > -4096);
  s->gpr(3) = err ? static_cast<uint32_t>(-r) : static_cast<uint32_t>(r);
  /* CR0.SO is the error flag; the kernel leaves the rest of CR0 alone */
  set_crf(s, 0, err ? (get_crf(s, 0) | 1) : (get_crf(s, 0) & ~1u));
}

/* tw/twi: does TO trap a vs b? */
static bool trap_cond(uint32_t to, uint32_t a, uint32_t b) {
  const int32_t sa = static_cast<int32_t>(a), sb = static_cast<int32_t>(b);
  return ((to & 0x10) and sa < sb) or ((to & 0x08) and sa > sb) or ((to & 0x04) and a == b) or
    ((to & 0x02) and a < b) or ((to & 0x01) and a > b);
}

/* bc/bclr/bcctr: the BO test (decrements CTR when BO[2] is clear) */
static bool branch_taken(state_t *s, uint32_t bo, uint32_t bi) {
  bool ctr_ok = true;
  if(not (bo & 0x04)) {
    s->ctr() = s->ctr() - 1;
    ctr_ok = ((s->ctr() != 0) != ((bo & 0x02) != 0));
  }
  const bool cond_ok = (bo & 0x10) or (get_crb(s, bi) == ((bo >> 3) & 1));
  return ctr_ok and cond_ok;
}

/* opcode 31 */
static bool exec_x31(state_t *s, uint32_t insn, uint32_t *npc) {
  const uint32_t rd = (insn >> 21) & 31, ra = (insn >> 16) & 31, rb = (insn >> 11) & 31;
  const bool rc = (insn & 1) != 0;
  const bool oe = ((insn >> 10) & 1) != 0;
  const uint32_t xo = (insn >> 1) & 0x3ff;
  const uint32_t a0 = (ra == 0) ? 0 : s->gpr(ra);   /* (rA|0) */
  const uint32_t va = s->gpr(ra), vb = s->gpr(rb), vs = s->gpr(rd);
  (void)npc;

  /* XO-form arithmetic: 9-bit XO, OE in bit 21 (IBM) */
  switch(xo & 0x1ff)
    {
    case 266: case 10: case 138: case 234: case 202:
    case 40: case 8: case 136: case 232: case 200: case 104: {
      uint32_t x = 0, y = 0, cin = 0;
      bool carry = false;   /* writes CA */
      switch(xo & 0x1ff)
	{
	case 266: x = va; y = vb; cin = 0; break;                          /* add */
	case 10:  x = va; y = vb; cin = 0; carry = true; break;            /* addc */
	case 138: x = va; y = vb; cin = get_ca(s); carry = true; break;    /* adde */
	case 234: x = va; y = 0xffffffffu; cin = get_ca(s); carry = true; break;  /* addme */
	case 202: x = va; y = 0; cin = get_ca(s); carry = true; break;     /* addze */
	case 40:  x = ~va; y = vb; cin = 1; break;                         /* subf */
	case 8:   x = ~va; y = vb; cin = 1; carry = true; break;           /* subfc */
	case 136: x = ~va; y = vb; cin = get_ca(s); carry = true; break;   /* subfe */
	case 232: x = ~va; y = 0xffffffffu; cin = get_ca(s); carry = true; break; /* subfme */
	case 200: x = ~va; y = 0; cin = get_ca(s); carry = true; break;    /* subfze */
	case 104: x = ~va; y = 0; cin = 1; break;                          /* neg */
	default: break;
	}
      bool ca = false, ov = false;
      const uint32_t res = add3(x, y, cin, &ca, &ov);
      if(carry) {
	set_ca(s, ca);
      }
      if(oe) {
	set_ov(s, ov);
      }
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 235: {   /* mullw */
      const int64_t p = static_cast<int64_t>(static_cast<int32_t>(va)) * static_cast<int32_t>(vb);
      const uint32_t res = static_cast<uint32_t>(p);
      if(oe) {
	set_ov(s, p != static_cast<int64_t>(static_cast<int32_t>(res)));
      }
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 75: {    /* mulhw (no OE form) */
      const int64_t p = static_cast<int64_t>(static_cast<int32_t>(va)) * static_cast<int32_t>(vb);
      const uint32_t res = static_cast<uint32_t>(static_cast<uint64_t>(p) >> 32);
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 11: {    /* mulhwu */
      const uint64_t p = static_cast<uint64_t>(va) * vb;
      const uint32_t res = static_cast<uint32_t>(p >> 32);
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 491: {   /* divw: the undefined cases (x/0, INT_MIN/-1) give 0 here -- TBD: match the RTL */
      const bool undef = (vb == 0) or (va == 0x80000000u and vb == 0xffffffffu);
      const uint32_t res = undef ? 0 :
	static_cast<uint32_t>(static_cast<int32_t>(va) / static_cast<int32_t>(vb));
      if(oe) {
	set_ov(s, undef);
      }
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 459: {   /* divwu */
      const bool undef = (vb == 0);
      const uint32_t res = undef ? 0 : (va / vb);
      if(oe) {
	set_ov(s, undef);
      }
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    default:
      break;
    }

  uint32_t res = 0;
  switch(xo)
    {
      /* compares */
    case 0:     /* cmp */
      set_crf(s, rd >> 2, cmp_bits(s, static_cast<int32_t>(va), static_cast<int32_t>(vb)));
      return true;
    case 32:    /* cmpl */
      set_crf(s, rd >> 2, cmpl_bits(s, va, vb));
      return true;
    case 4:     /* tw */
      if(trap_cond(rd, va, vb)) {
	if(s->oea) {
	  raise_exc(0x700, PX_TRAP);
	  return true;
	}
	halt_error(s, "trap (tw)", insn);
      }
      return true;

      /* logical: rS is the rd field, the result goes to rA */
    case 28:  res = vs & vb; goto logical;           /* and */
    case 60:  res = vs & ~vb; goto logical;          /* andc */
    case 124: res = ~(vs | vb); goto logical;        /* nor */
    case 284: res = ~(vs ^ vb); goto logical;        /* eqv */
    case 316: res = vs ^ vb; goto logical;           /* xor */
    case 412: res = vs | ~vb; goto logical;          /* orc */
    case 444: res = vs | vb; goto logical;           /* or */
    case 476: res = ~(vs & vb); goto logical;        /* nand */
    case 26:  res = (vs == 0) ? 32 : __builtin_clz(vs); goto logical;   /* cntlzw */
    case 922: res = sext16(vs); goto logical;        /* extsh */
    case 954: res = sext8(vs); goto logical;         /* extsb */
    case 24: {  /* slw */
      const uint32_t n = vb & 0x3f;
      res = (n >= 32) ? 0 : (vs << n);
      goto logical;
    }
    case 536: { /* srw */
      const uint32_t n = vb & 0x3f;
      res = (n >= 32) ? 0 : (vs >> n);
      goto logical;
    }
    case 792: { /* sraw */
      const uint32_t n = vb & 0x3f;
      const int32_t sv = static_cast<int32_t>(vs);
      if(n >= 32) {
	res = (sv < 0) ? 0xffffffffu : 0;
	set_ca(s, sv < 0);
      }
      else {
	res = static_cast<uint32_t>(sv >> n);
	set_ca(s, (sv < 0) and n != 0 and (vs & ((1u << n) - 1)) != 0);
      }
      goto logical;
    }
    case 824: { /* srawi */
      const uint32_t n = rb;
      const int32_t sv = static_cast<int32_t>(vs);
      res = static_cast<uint32_t>(sv >> n);
      set_ca(s, (sv < 0) and n != 0 and (vs & ((1u << n) - 1)) != 0);
      goto logical;
    }

      /* special registers */
    case 19:    /* mfcr */
      s->gpr(rd) = s->get_cr();
      return true;
    case 144:   /* mtcrf */
      s->set_cr(vs, (insn >> 12) & 0xff);
      return true;
    case 512: { /* mcrxr */
      set_crf(s, rd >> 2, s->get_xer() >> 28);
      s->set_xer(s->get_xer() & 0x0fffffffu);
      return true;
    }
    case 339:   /* mfspr */
    case 467: { /* mtspr */
      const uint32_t spr = ra | (rb << 5);
      if(s->oea and spr != 1 and spr != 8 and spr != 9) {
	return oea_spr(s, spr, xo == 467, rd);
      }
      if(spr != 1 and spr != 8 and spr != 9) {
	halt_error(s, "unimplemented spr", insn);
	return true;
      }
      if(xo == 339) {
	s->gpr(rd) = (spr == 1) ? s->get_xer() : (spr == 8) ? s->lr() : s->ctr();
      }
      else if(spr == 1) {
	s->set_xer(vs);
      }
      else if(spr == 8) {
	s->lr() = vs;
      }
      else {
	s->ctr() = vs;
      }
      return true;
    }

      /* loads and stores, X-form */
    case 23:  LD(uint32_t, a0 + vb, s->gpr(rd)); return true;          /* lwzx */
    case 87:  LD(uint8_t, a0 + vb, s->gpr(rd)); return true;           /* lbzx */
    case 279: LD(uint16_t, a0 + vb, s->gpr(rd)); return true;          /* lhzx */
    case 343: LDF(uint16_t, a0 + vb, s->gpr(rd), sext16); return true;  /* lhax */
    case 534: LDF(uint32_t, a0 + vb, s->gpr(rd), __builtin_bswap32); return true;  /* lwbrx */
    case 790: LDF(uint16_t, a0 + vb, s->gpr(rd), __builtin_bswap16); return true;  /* lhbrx */
    case 151: ST(uint32_t, a0 + vb, vs); return true;                   /* stwx */
    case 215: ST(uint8_t, a0 + vb, static_cast<uint8_t>(vs)); return true;    /* stbx */
    case 407: ST(uint16_t, a0 + vb, static_cast<uint16_t>(vs)); return true;  /* sthx */
    case 662: ST(uint32_t, a0 + vb, __builtin_bswap32(vs)); return true;      /* stwbrx */
    case 918: ST(uint16_t, a0 + vb, __builtin_bswap16(static_cast<uint16_t>(vs))); return true; /* sthbrx */
    case 55: case 119: case 311: case 375:
    case 183: case 247: case 439: {   /* lwzux lbzux lhzux lhaux stwux stbux sthux */
      const bool is_ld = (xo == 55 or xo == 119 or xo == 311 or xo == 375);
      if(ra == 0 or (is_ld and ra == rd)) {
	halt_error(s, "invalid update form", insn);
	return true;
      }
      const uint32_t ea = va + vb;
      switch(xo)
	{
	case 55:  LD(uint32_t, ea, s->gpr(rd)); break;
	case 119: LD(uint8_t, ea, s->gpr(rd)); break;
	case 311: LD(uint16_t, ea, s->gpr(rd)); break;
	case 375: LDF(uint16_t, ea, s->gpr(rd), sext16); break;
	case 183: ST(uint32_t, ea, vs); break;
	case 247: ST(uint8_t, ea, static_cast<uint8_t>(vs)); break;
	case 439: ST(uint16_t, ea, static_cast<uint16_t>(vs)); break;
	default: break;
	}
      s->gpr(ra) = ea;
      return true;
    }
    case 20: {  /* lwarx */
      const uint32_t ea = a0 + vb;
      if(s->oea and (ea & 3)) {
	align_fault(s, ea, insn);
	return true;
      }
      LD(uint32_t, ea, s->gpr(rd));
      s->resv_valid = true;
      s->resv_addr = ea;
      return true;
    }
    case 150: { /* stwcx. */
      const uint32_t ea = a0 + vb;
      /* without the reservation there is no access, so no alignment exception
       * (as the RTL, which drops the store half) */
      if(s->oea and s->resv_valid and (ea & 3)) {
	align_fault(s, ea, insn);
	return true;
      }
      /* the reservation's address is not compared (the architecture leaves a
       * mismatch undefined): as the RTL (core.sv r_resv), not qemu */
      const bool ok = s->resv_valid;
      if(ok) {
	ST(uint32_t, ea, vs);
      }
      else if(s->resv_lost_late) {
	xlate(s, ea, acc_t::store);   /* the PTE's R and C, as the RTL's walk set them */
      }
      s->resv_lost_late = false;
      s->resv_valid = false;
      set_crf(s, 0, (ok ? 2 : 0) | ((s->xer() & XER_SO) ? 1 : 0));
      return true;
    }
    case 533: case 597: {   /* lswx lswi */
      uint32_t ea = (xo == 597) ? a0 : (a0 + vb);
      if(s->msr & MSR_LE) {   /* string ops are illegal in LE mode: alignment */
	align_fault(s, ea, insn);
	return true;
      }
      uint32_t n = (xo == 597) ? ((rb == 0) ? 32 : rb) : (s->xer() & XER_BC_MASK);
      uint32_t r = rd;
      uint32_t word = 0, k = 0;
      while(n != 0) {
	uint8_t b = 0;
	LD(uint8_t, ea, b);
	word |= static_cast<uint32_t>(b) << (24 - 8 * k);
	ea++;
	n--;
	k++;
	if(k == 4 or n == 0) {
	  s->gpr(r) = word;
	  r = (r + 1) & 31;
	  word = 0;
	  k = 0;
	}
      }
      return true;
    }
    case 661: case 725: {   /* stswx stswi */
      uint32_t ea = (xo == 725) ? a0 : (a0 + vb);
      if(s->msr & MSR_LE) {
	align_fault(s, ea, insn);
	return true;
      }
      uint32_t n = (xo == 725) ? ((rb == 0) ? 32 : rb) : (s->xer() & XER_BC_MASK);
      uint32_t r = rd, k = 0;
      while(n != 0) {
	ST(uint8_t, ea, static_cast<uint8_t>(s->gpr(r) >> (24 - 8 * k)));
	ea++;
	n--;
	k++;
	if(k == 4) {
	  r = (r + 1) & 31;
	  k = 0;
	}
      }
      return true;
    }

      /* FP loads/stores, X-form (no FP arithmetic yet) */
    case 535: case 567: case 599: case 631:
    case 663: case 695: case 727: case 759: case 983: {
      const bool upd = (xo == 567 or xo == 631 or xo == 695 or xo == 759);
      if(upd and ra == 0) {
	halt_error(s, "invalid update form", insn);
	return true;
      }
      const uint32_t ea = (upd ? va : a0) + vb;
      if(s->oea and (ea & 3)) {
	align_fault(s, ea, insn);
	return true;
      }
      switch(xo)
	{
	case 535: case 567: {   /* lfsx lfsux */
	  LDF(uint32_t, ea, s->f[rd], fp_single_to_double);
	  break;
	}
	case 599: case 631:     /* lfdx lfdux */
	  LD(uint64_t, ea, s->f[rd]);
	  break;
	case 663: case 695: {   /* stfsx stfsux */
	  ST(uint32_t, ea, fp_double_to_single(s->f[rd]));
	  break;
	}
	case 727: case 759:     /* stfdx stfdux */
	  ST(uint64_t, ea, s->f[rd]);
	  break;
	case 983:               /* stfiwx */
	  ST(uint32_t, ea, static_cast<uint32_t>(s->f[rd]));
	  break;
	default:
	  break;
	}
      if(upd) {
	s->gpr(ra) = ea;
      }
      return true;
    }

      /* cache and ordering ops: no caches in the ISS.  With the OEA they
       * still translate: dcbst, dcbf and icbi fault as loads, dcbi as a
       * store; dcbt and dcbtst never fault */
    case 54: case 86: case 982:   /* dcbst dcbf icbi */
      /* --mac (and the Kansas checker, ram_top): DingusPPC's are no-ops that
       * never translate; match it so the trace diff stays in lockstep (a
       * real 604 would DSI on an unmapped page; the RTL's are NOPs) */
      if(s->oea and not s->mac and not s->ram_top) {
	(void)xlate(s, a0 + vb, acc_t::load);
      }
      return true;
    case 470:                     /* dcbi */
      if(s->oea) {
	if(need_sup(s)) {
	  return true;
	}
	(void)xlate(s, a0 + vb, acc_t::store);
      }
      return true;
    case 246: case 278:           /* dcbtst dcbt */
    case 598: case 854:           /* sync eieio */
      return true;

      /* OEA: MSR, segment registers, TLB management, timebase */
    case 83: case 146: case 210: case 242: case 595: case 659:
    case 306: case 566: case 371: {
      if(not s->oea) {
	return false;
      }
      if(xo != 371) {
	if(need_sup(s)) {
	  return true;
	}
      }
      switch(xo)
	{
	case 83:  s->gpr(rd) = s->msr; break;                     /* mfmsr */
	case 146:                                                 /* mtmsr */
	  s->msr = vs & MSR_MTMSR_MASK;
	  break;
	case 210: s->sr[(insn >> 16) & 15] = vs; break;           /* mtsr */
	case 242: s->sr[vb >> 28] = vs; break;                    /* mtsrin */
	case 595: s->gpr(rd) = s->sr[(insn >> 16) & 15]; break;   /* mfsr */
	case 659: s->gpr(rd) = s->sr[vb >> 28]; break;            /* mfsrin */
	case 306: case 566: break;                 /* tlbie tlbsync: no TLB in the ISS */
	case 371: {                                               /* mftb */
	  const uint32_t tbr = ra | (rb << 5);
	  if(tbr != 268 and tbr != 269) {
	    return false;
	  }
	  s->gpr(rd) = static_cast<uint32_t>((tbr == 268) ? tb_now(s) : (tb_now(s) >> 32));
	  if(s->tb_ext) {
	    s->tb_read_rd = static_cast<int32_t>(rd);
	  }
	  break;
	}
	default: break;
	}
      return true;
    }
    case 1014: {   /* dcbz */
      const uint32_t ea = (a0 + vb) & ~(DCBZ_BLOCK - 1u);
      for(uint32_t i = 0; i < DCBZ_BLOCK; i += 4) {
	ST(uint32_t, ea + i, 0);
      }
      return true;
    }
    default:
      return false;
    }

logical:
  s->gpr(ra) = res;
  if(rc) {
    record(s, res);
  }
  return true;
handle_exception:
  return true;   /* exec_one sees g_exc */
}

/* opcode 19: CR logical and branch-to-register */
static bool exec_x19(state_t *s, uint32_t insn, uint32_t *npc) {
  const uint32_t bt = (insn >> 21) & 31, ba = (insn >> 16) & 31, bb = (insn >> 11) & 31;
  const uint32_t xo = (insn >> 1) & 0x3ff;
  const bool lk = (insn & 1) != 0;
  const uint32_t a = get_crb(s, ba), b = get_crb(s, bb);
  switch(xo)
    {
    case 0:     /* mcrf */
      set_crf(s, bt >> 2, get_crf(s, ba >> 2));
      return true;
    case 16: {  /* bclr */
      const uint32_t target = s->lr() & ~3u;
      if(branch_taken(s, bt, ba)) {
	*npc = target;
      }
      if(lk) {
	s->lr() = s->pc + 4;
      }
      return true;
    }
    case 528: { /* bcctr */
      if(not (bt & 0x04)) {
	halt_error(s, "bcctr with BO[2] clear", insn);
	return true;
      }
      const uint32_t target = s->ctr() & ~3u;
      if(branch_taken(s, bt, ba)) {
	*npc = target;
      }
      if(lk) {
	s->lr() = s->pc + 4;
      }
      return true;
    }
    case 257: set_crb(s, bt, a & b); return true;          /* crand */
    case 129: set_crb(s, bt, a & ~b & 1); return true;     /* crandc */
    case 289: set_crb(s, bt, ~(a ^ b) & 1); return true;   /* creqv */
    case 225: set_crb(s, bt, ~(a & b) & 1); return true;   /* crnand */
    case 33:  set_crb(s, bt, ~(a | b) & 1); return true;   /* crnor */
    case 449: set_crb(s, bt, a | b); return true;          /* cror */
    case 417: set_crb(s, bt, (a | ~b) & 1); return true;   /* crorc */
    case 193: set_crb(s, bt, a ^ b); return true;          /* crxor */
    case 150:   /* isync */
      return true;
    case 50:    /* rfi: the saved MSR bits back from SRR1, pc from SRR0 */
      if(not s->oea) {
	return false;
      }
      if(need_sup(s)) {
        return true;
      }
      s->msr = (s->msr & ~MSR_SRR1_MASK) | (s->srr1 & MSR_SRR1_MASK);
      *npc = s->srr0 & ~3u;
      return true;
    default:
      return false;
    }
}

/* --system: every FP instruction (loads and stores included) raises FP
 * unavailable while MSR[FP] is clear */
static bool is_fp_insn(uint32_t insn) {
  const uint32_t opcd = insn >> 26;
  if(opcd >= 48 and opcd <= 55) {
    return true;
  }
  if(opcd == 59 or opcd == 63) {
    return true;
  }
  if(opcd == 31) {
    switch((insn >> 1) & 0x3ff)
      {
      case 535: case 567: case 599: case 631:
      case 663: case 695: case 727: case 759: case 983:
	return true;
      default:
	return false;
      }
  }
  return false;
}

/* FP arithmetic, compares, conversions and FPSCR moves (opcodes 59 and 63);
 * the IEEE and FPSCR rules are in fp_iss.cc.  Rc = 1 copies FPSCR[FX FEX VX OX]
 * to CR1. */
static bool exec_fp(state_t *s, uint32_t insn) {
  const uint32_t opcd = insn >> 26;
  const uint32_t rd = (insn >> 21) & 31, ra = (insn >> 16) & 31;
  const uint32_t rb = (insn >> 11) & 31, rc = (insn >> 6) & 31;
  const uint32_t xo5 = (insn >> 1) & 31, xo10 = (insn >> 1) & 0x3ff;
  const bool single = (opcd == 59);
  bool arith = true;
  fp_op_t op = fp_op_t::add;
  switch(xo5)
    {
    case 18: op = fp_op_t::div; break;
    case 20: op = fp_op_t::sub; break;
    case 21: op = fp_op_t::add; break;
    case 22: op = fp_op_t::sqrt; break;
    case 24: op = fp_op_t::fres; arith = single; break;
    case 25: op = fp_op_t::mul; break;
    case 26: op = fp_op_t::frsqrte; arith = not single; break;
    case 28: op = fp_op_t::msub; break;
    case 29: op = fp_op_t::madd; break;
    case 30: op = fp_op_t::nmsub; break;
    case 31: op = fp_op_t::nmadd; break;
    default: arith = false; break;
    }

  if(arith) {
    const fp_out_t o = fp_arith(op, single, s->f[ra], s->f[rb], s->f[rc], s->fpscr);
    if(o.unimpl) {
      halt_error(s, "FP overflow/underflow with OE/UE enabled (scaled result not modeled)", insn);
      return true;
    }
    if(o.write) {
      s->f[rd] = o.v;
    }
    s->fpscr = o.fpscr;
  }
  else if(single) {
    return false;
  }
  else if(xo5 == 23) {   /* fsel: no FPSCR change; a NaN frA picks frB */
    const uint64_t fa = s->f[ra];
    const bool nan = ((fa >> 52) & 0x7ff) == 0x7ff and (fa & ((1ull << 52) - 1)) != 0;
    const bool ge0 = not nan and (not (fa >> 63) or (fa << 1) == 0);
    s->f[rd] = ge0 ? s->f[rc] : s->f[rb];
  }
  else {
    switch(xo10)
      {
      case 0:      /* fcmpu */
      case 32:     /* fcmpo */
	set_crf(s, rd >> 2, fp_fcmp(s->f[ra], s->f[rb], xo10 == 32, &s->fpscr));
	return true;   /* no Rc */
      case 12: {   /* frsp */
	const fp_out_t o = fp_arith(fp_op_t::frsp, true, 0, s->f[rb], 0, s->fpscr);
	if(o.unimpl) {
	  halt_error(s, "FP overflow/underflow with OE/UE enabled (scaled result not modeled)", insn);
	  return true;
	}
	if(o.write) {
	  s->f[rd] = o.v;
	}
	s->fpscr = o.fpscr;
	break;
      }
      case 14:     /* fctiw */
      case 15: {   /* fctiwz */
	const fp_out_t o = fp_fctiw(s->f[rb], xo10 == 15, s->fpscr);
	if(o.write) {
	  s->f[rd] = o.v;
	}
	s->fpscr = o.fpscr;
	break;
      }
      case 40:     /* fneg */
	s->f[rd] = s->f[rb] ^ (1ull << 63);
	break;
      case 72:     /* fmr */
	s->f[rd] = s->f[rb];
	break;
      case 136:    /* fnabs */
	s->f[rd] = s->f[rb] | (1ull << 63);
	break;
      case 264:    /* fabs */
	s->f[rd] = s->f[rb] & ~(1ull << 63);
	break;
      case 64: {   /* mcrfs: copy a field to the CR, clear its exception bits */
	const uint32_t sh = 28 - 4 * (ra >> 2);
	set_crf(s, rd >> 2, (s->fpscr >> sh) & 0xf);
	s->fpscr = fpscr_summary(s->fpscr & ~((0xfu << sh) & (FPSCR_EXC_ALL | FPSCR_FX)));
	return true;   /* no Rc */
      }
      case 583:    /* mffs */
	s->f[rd] = FPR_UNDEF_HI | s->fpscr;
	break;
      case 711: {  /* mtfsf: FM fields from frB's low word; FEX and VX are computed */
	const uint32_t fm = (insn >> 17) & 0xff;
	uint32_t m = 0;
	for(uint32_t i = 0; i < 8; i++) {
	  if(fm & (0x80u >> i)) {
	    m |= 0xf0000000u >> (4 * i);
	  }
	}
	s->fpscr = fpscr_summary(((s->fpscr & ~m) | (static_cast<uint32_t>(s->f[rb]) & m)) & ~FPSCR_RSVD);
	break;
      }
      case 134: {  /* mtfsfi */
	const uint32_t sh = 28 - 4 * (rd >> 2);
	const uint32_t imm = (insn >> 12) & 0xf;
	s->fpscr = fpscr_summary(((s->fpscr & ~(0xfu << sh)) | (imm << sh)) & ~FPSCR_RSVD);
	break;
      }
      case 38:     /* mtfsb1: FEX and VX can't be set; an exception bit 0 -> 1 sets FX */
      case 70: {   /* mtfsb0 */
	const uint32_t m = FPSCR_BIT(rd);
	if(rd != 1 and rd != 2 and rd != 20) {
	  if(xo10 == 38) {
	    if((m & FPSCR_EXC_ALL) and not (s->fpscr & m)) {
	      s->fpscr |= FPSCR_FX;
	    }
	    s->fpscr |= m;
	  }
	  else {
	    s->fpscr &= ~m;
	  }
	}
	s->fpscr = fpscr_summary(s->fpscr);
	break;
      }
      default:
	return false;
      }
  }
  if(s->oea and (s->msr & (MSR_FE0 | MSR_FE1)) and (s->fpscr & FPSCR_FEX)) {
    halt_error(s, "enabled FP exception (FE0/FE1 set): program interrupt not modeled", insn);
    return true;
  }
  if(insn & 1) {
    set_crf(s, 1, s->fpscr >> 28);
  }
  return true;
}

static void exec_one(state_t *s) {
  for(uint32_t wpc : s->watch_pcs) {
    if(wpc == s->pc) {
      uint32_t w = 0xdeadbeef;
      const uint32_t wpa = xlate(s, s->gpr(1) + 20, acc_t::load);
      if(g_exc.vec) {
	g_exc = ppc_exc_t{0, 0};
      }
      else {
	w = phys_ld<uint32_t>(s, wpa);
      }
      std::cerr << std::hex << "WATCHPC pc " << s->pc << " r1 " << s->gpr(1) << " r2 " << s->gpr(2)
		<< " lr " << s->lr() << " 20(r1) " << w << std::dec << " icnt " << s->icnt << "\n";
      std::cerr << std::hex << "WATCHPC gprs";
      for(int r = 0; r < 32; r++) {
	std::cerr << " " << s->gpr(r);
      }
      std::cerr << std::dec << "\n";
    }
  }
  const uint32_t fpa = xlate(s, fetch_ea(s), acc_t::fetch);
  if(g_exc.vec) {
    return;   /* ISI: execPPC vectors */
  }
  const uint32_t insn = phys_ld<uint32_t>(s, fpa);
  g_insn = insn;
  uint32_t npc = s->pc + 4;
  const uint32_t opcd = insn >> 26;
  const uint32_t rd = (insn >> 21) & 31, ra = (insn >> 16) & 31;
  const uint32_t uimm = insn & 0xffff, simm = sext16(insn);
  const uint32_t a0 = (ra == 0) ? 0 : s->gpr(ra);   /* (rA|0) */
  const uint32_t va = s->gpr(ra), vs = s->gpr(rd);
  bool ok = true;

  if(globals::trace_retirement) {
    std::cout << std::hex << s->pc << " " << insn << " " << getAsmString(insn, s->pc) << std::dec << "\n";
  }
  if(s->oea and not (s->msr & MSR_FP) and is_fp_insn(insn)) {
    raise_exc(0x800, 0);
    goto handle_exception;
  }

  switch(opcd)
    {
    case 3:     /* twi */
      if(trap_cond(rd, va, simm)) {
	if(s->oea) {
	  raise_exc(0x700, PX_TRAP);
	  goto handle_exception;
	}
	halt_error(s, "trap (twi)", insn);
      }
      break;
    case 7: {   /* mulli */
      const int64_t p = static_cast<int64_t>(static_cast<int32_t>(va)) * static_cast<int32_t>(simm);
      s->gpr(rd) = static_cast<uint32_t>(p);
      break;
    }
    case 8: {   /* subfic */
      bool ca, ov;
      s->gpr(rd) = add3(~va, simm, 1, &ca, &ov);
      set_ca(s, ca);
      break;
    }
    case 10:    /* cmpli */
      set_crf(s, rd >> 2, cmpl_bits(s, va, uimm));
      break;
    case 11:    /* cmpi */
      set_crf(s, rd >> 2, cmp_bits(s, static_cast<int32_t>(va), static_cast<int32_t>(simm)));
      break;
    case 12:    /* addic */
    case 13: {  /* addic. */
      bool ca, ov;
      const uint32_t res = add3(va, simm, 0, &ca, &ov);
      s->gpr(rd) = res;
      set_ca(s, ca);
      if(opcd == 13) {
	record(s, res);
      }
      break;
    }
    case 14:    /* addi */
      s->gpr(rd) = a0 + simm;
      break;
    case 15:    /* addis */
      s->gpr(rd) = a0 + (uimm << 16);
      break;
    case 16: {  /* bc */
      const uint32_t bd = static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(insn & 0xfffc)));
      const uint32_t target = ((insn & 2) ? 0 : s->pc) + bd;
      if(branch_taken(s, rd, ra)) {
	npc = target;
      }
      if(insn & 1) {
	s->lr() = s->pc + 4;
      }
      break;
    }
    case 17:    /* sc */
      if(s->user_emu) {
	emu_syscall(s);
      }
      else if(s->oea) {
	raise_exc(0xc00, 0);
	goto handle_exception;
      }
      else {
	halt_error(s, "sc", insn);
      }
      break;
    case 18: {  /* b */
      uint32_t li = insn & 0x03fffffcu;
      if(li & 0x02000000u) {
	li |= 0xfc000000u;
      }
      npc = ((insn & 2) ? 0 : s->pc) + li;
      if(insn & 1) {
	s->lr() = s->pc + 4;
      }
      break;
    }
    case 19:
      ok = exec_x19(s, insn, &npc);
      break;
    case 20: {  /* rlwimi */
      const uint32_t sh = (insn >> 11) & 31, mb = (insn >> 6) & 31, me = (insn >> 1) & 31;
      const uint32_t m = rot_mask(mb, me);
      const uint32_t res = (rotl32(vs, sh) & m) | (va & ~m);
      s->gpr(ra) = res;
      if(insn & 1) {
	record(s, res);
      }
      break;
    }
    case 21:    /* rlwinm */
    case 23: {  /* rlwnm */
      const uint32_t sh = (opcd == 21) ? ((insn >> 11) & 31) : (s->gpr((insn >> 11) & 31) & 31);
      const uint32_t mb = (insn >> 6) & 31, me = (insn >> 1) & 31;
      const uint32_t res = rotl32(vs, sh) & rot_mask(mb, me);
      s->gpr(ra) = res;
      if(insn & 1) {
	record(s, res);
      }
      break;
    }
    case 24: s->gpr(ra) = vs | uimm; break;                 /* ori */
    case 25: s->gpr(ra) = vs | (uimm << 16); break;         /* oris */
    case 26: s->gpr(ra) = vs ^ uimm; break;                 /* xori */
    case 27: s->gpr(ra) = vs ^ (uimm << 16); break;         /* xoris */
    case 28: s->gpr(ra) = vs & uimm; record(s, s->gpr(ra)); break;           /* andi. */
    case 29: s->gpr(ra) = vs & (uimm << 16); record(s, s->gpr(ra)); break;   /* andis. */
    case 31:
      ok = exec_x31(s, insn, &npc);
      break;

      /* D-form loads and stores */
    case 32: LD(uint32_t, a0 + simm, s->gpr(rd)); break;           /* lwz */
    case 34: LD(uint8_t, a0 + simm, s->gpr(rd)); break;            /* lbz */
    case 40: LD(uint16_t, a0 + simm, s->gpr(rd)); break;           /* lhz */
    case 42: LDF(uint16_t, a0 + simm, s->gpr(rd), sext16); break;   /* lha */
    case 36: ST(uint32_t, a0 + simm, vs); break;                    /* stw */
    case 38: ST(uint8_t, a0 + simm, static_cast<uint8_t>(vs)); break;     /* stb */
    case 44: ST(uint16_t, a0 + simm, static_cast<uint16_t>(vs)); break;   /* sth */
    case 33: case 35: case 41: case 43:          /* lwzu lbzu lhzu lhau */
    case 37: case 39: case 45: {                 /* stwu stbu sthu */
      const bool is_ld = (opcd == 33 or opcd == 35 or opcd == 41 or opcd == 43);
      if(ra == 0 or (is_ld and ra == rd)) {
	halt_error(s, "invalid update form", insn);
	break;
      }
      const uint32_t ea = va + simm;
      switch(opcd)
	{
	case 33: LD(uint32_t, ea, s->gpr(rd)); break;
	case 35: LD(uint8_t, ea, s->gpr(rd)); break;
	case 41: LD(uint16_t, ea, s->gpr(rd)); break;
	case 43: LDF(uint16_t, ea, s->gpr(rd), sext16); break;
	case 37: ST(uint32_t, ea, vs); break;
	case 39: ST(uint8_t, ea, static_cast<uint8_t>(vs)); break;
	case 45: ST(uint16_t, ea, static_cast<uint16_t>(vs)); break;
	default: break;
	}
      s->gpr(ra) = ea;
      break;
    }
    case 46: {  /* lmw: rA in the range rD..r31 is an invalid form, rA = 0 included */
      if(ra >= rd) {
	halt_error(s, "invalid lmw (rA in range)", insn);
	break;
      }
      uint32_t ea = a0 + simm;
      if(s->msr & MSR_LE) {   /* multiple ops in LE mode: alignment */
	align_fault(s, ea, insn);
	goto handle_exception;
      }
      for(uint32_t r = rd; r < 32; r++, ea += 4) {
	LD(uint32_t, ea, s->gpr(r));
      }
      break;
    }
    case 47: {  /* stmw */
      uint32_t ea = a0 + simm;
      if(s->msr & MSR_LE) {
	align_fault(s, ea, insn);
	goto handle_exception;
      }
      for(uint32_t r = rd; r < 32; r++, ea += 4) {
	ST(uint32_t, ea, s->gpr(r));
      }
      break;
    }

    case 59: case 63:
      ok = exec_fp(s, insn);
      break;
      /* FP loads/stores, D-form */
    case 48: case 49: case 50: case 51:
    case 52: case 53: case 54: case 55: {
      const bool upd = (opcd & 1) != 0;
      if(upd and ra == 0) {
	halt_error(s, "invalid update form", insn);
	break;
      }
      const uint32_t ea = (upd ? va : a0) + simm;
      /* the 604 takes the alignment exception for an FP load/store that is not
       * word-aligned (604 UM 4.5.6); the RTL splits word-aligned ones */
      if(s->oea and (ea & 3)) {
	align_fault(s, ea, insn);
	goto handle_exception;
      }
      switch(opcd & ~1u)
	{
	case 48: {   /* lfs */
	  LDF(uint32_t, ea, s->f[rd], fp_single_to_double);
	  break;
	}
	case 50:     /* lfd */
	  LD(uint64_t, ea, s->f[rd]);
	  break;
	case 52: {   /* stfs */
	  ST(uint32_t, ea, fp_double_to_single(s->f[rd]));
	  break;
	}
	case 54:     /* stfd */
	  ST(uint64_t, ea, s->f[rd]);
	  break;
	default:
	  break;
	}
      if(upd) {
	s->gpr(ra) = ea;
      }
      break;
    }
    default:
      ok = false;
      break;
    }

  if(g_exc.vec) {
    goto handle_exception;   /* raised in exec_x31 / exec_x19 / exec_fp */
  }
  if(not ok) {
    if(s->oea) {
      raise_exc(0x700, PX_ILLEGAL);
      goto handle_exception;
    }
    halt_error(s, "unimplemented instruction", insn);
  }
  if(s->error_mode) {
    return;   /* the pc stays on the offending instruction */
  }
  s->pc = npc;
  s->icnt++;
  return;
handle_exception:
  return;   /* nothing written back, pc unchanged: execPPC vectors */
}

/* one instruction, or one exception.  The timebase and the decrementer tick
 * once per call; the decrementer exception is requested when DEC[0] goes 0 ->
 * 1, held until MSR[EE], and cleared when taken.  An exception does not count
 * as an instruction: SRR0 = the faulting instruction, or the next one for sc
 * (and for an interrupt, the one not yet executed). */
/* execPPC's next step takes an interrupt instead of an instruction */
bool irq_next(const state_t *s) {
  if(not s->oea or not (s->msr & MSR_EE)) {
    return false;
  }
  if(s->irq_ext) {
    return s->take_irq != 0;
  }
  return s->ext_int or s->dec_pending;
}

void execPPC(state_t *s) {
  s->sync_exc = false;
  /* --mac: the board keeps the time (mac_board_t::after_insn) */
  if(not s->mac) {
    if(not s->tb_ext) {
      s->tb++;
      const uint32_t odec = s->dec--;
      if(not (odec >> 31) and (s->dec >> 31)) {
	s->dec_pending = true;
      }
    }
    if(s->icnt >= s->irq_deadline) {
      s->ext_int = true;
      s->irq_deadline = ~0ull;
    }
  }
  /* the external interrupt outranks the decrementer (604e) */
  if(s->oea and s->ext_int and (s->msr & MSR_EE) and (not s->irq_ext or s->take_irq == 0x500)) {
    take_exc(s, 0x500, s->pc, 0);
    return;
  }
  if(s->oea and s->dec_pending and (s->msr & MSR_EE) and (not s->irq_ext or s->take_irq == 0x900)) {
    s->dec_pending = false;
    take_exc(s, 0x900, s->pc, 0);
    return;
  }
  exec_one(s);
  if(g_exc.vec == 0) {
    return;
  }
  const ppc_exc_t e = g_exc;
  g_exc = ppc_exc_t{0, 0};
  if(s->error_mode) {
    return;
  }
  if(not s->oea) {
    halt_error(s, "exception without --system", get_insn_word(s));
    return;
  }
  s->sync_exc = true;
  take_exc(s, e.vec, (e.vec == 0xc00) ? (s->pc + 4) : s->pc, e.cause);
}
