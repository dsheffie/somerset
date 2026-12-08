#include "top.hh"
#include <cstring>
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
 * superdupersparc's top.cc. */

bool globals::enClockFuncts = false;
uint64_t globals::cycle = 0;
bool globals::trace_retirement = false;
bool globals::trace_fp = false;
bool globals::report_syscalls = false;

static state_t *s = nullptr;
static state_t *ss = nullptr;

/* ---- checker mirrors of the registers that do not leave through the retire
 * ports: the flag registers (CR fields: exec.sv flag_prf_wr, core.sv
 * flag_rrat_wr), XER's CA and {SO, OV} files (xer_prf_wr, xer_rrat_wr) and the FP registers (fp_regfile.sv, core.sv) ---- */
static uint32_t g_flag_prf[64] = {0};
static uint32_t g_flag_rrat[8] = {0, 1, 2, 3, 4, 5, 6, 7};
static uint32_t g_xer_prf[2][64] = {{0}};   /* [0] CA, [1] {SO, OV} */
static uint32_t g_xer_rrat[2] = {0, 0};
static uint64_t g_rtl_fp_prf[1024] = {0};
static uint32_t g_rtl_fp_rrat[32] = {0};

extern "C" {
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
  void fp_rrat_wr(int arch, int preg) {
    g_rtl_fp_rrat[arch & 31] = static_cast<uint32_t>(preg);
  }

  /* no checkpoints: every register starts at 0 on both sides (fp_regfile.sv) */
  long long loadfpr(int) { return 0; }
  /* the SRMMU control register the RTL resets to: MBus mode, data cache on
   * (DE), MMU-off accesses cacheable (AC) -- the RTL caches only with them */
  int mmu_preload(int regid) { return (regid == 0) ? 0x8900 : 0; }
  void mmu_set_ref(long long, int) {}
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
  bool enable_checker = true;
  std::string binary, pipelog, bplog;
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
      ("pipelog,p", po::value<std::string>(&pipelog), "pipeline trace log (render with gen_html)")
      ("bplog", po::value<std::string>(&bplog), "per-retired-branch predictor history log")
      ("pipestart", po::value<uint64_t>(&pipestart)->default_value(0), "first retired instruction to log")
      ("pipeend", po::value<uint64_t>(&pipeend)->default_value(~0UL), "stop logging at this retired instruction");
    po::variables_map vm;
    po::store(po::parse_command_line(argc, argv, desc), vm);
    po::notify(vm);
    if(vm.count("help") or binary.empty()) {
      std::cout << desc << "\n";
      return -1;
    }
  }
  catch(po::error &e) {
    std::cerr << "command-line error : " << e.what() << "\n";
    return -1;
  }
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
  load_elf(binary.c_str(), s);
  load_elf(binary.c_str(), ss);

  std::unique_ptr<Vcore_l1d_l1i> tb(new Vcore_l1d_l1i);
  uint64_t insns_retired = 0, last_match_pc = 0, last_retire = 0, last_check = 0;
  uint64_t last_retired_pc = 0, n_checks = 0, n_branches = 0, n_mispredicts = 0;
  std::map<uint32_t, uint64_t> mispredict_pcs;   /* mispredicts by branch pc */
  int64_t mem_reply_cycle = -1;
  bool incorrect = false, passed = false;

  /* reset (>= 128 cycles: exec.sv seeds its backing RF one entry per cycle) */
  tb->retire_allowed = 1;
  tb->mem_rsp_bad = 0;
  for(globals::cycle = 0; globals::cycle < 256; ++globals::cycle) {
    contextp->timeInc(1);
    tb->mem_rsp_valid = 0;
    tb->reset = 1;
    clock_tb(tb.get());
  }
  tb->resume_pc = s->pc;
  contextp->timeInc(1);
  tb->reset = 0;
  clock_tb(tb.get());
  while(!tb->ready_for_resume) {
    ++globals::cycle;
    clock_tb(tb.get());
  }
  for(int k = 0; k < 2; k++) {
    tb->resume = 1;
    tb->resume_pc = s->pc;
    clock_tb(tb.get());
    tb->resume = 0;
    clock_tb(tb.get());
  }
  globals::cycle = 0;
  tb->single_step = 0;
  tb->step = 0;
  const double t0 = timestamp();

  while(!Verilated::gotFinish() && (globals::cycle < max_cycle) && (insns_retired < max_icnt)) {
    contextp->timeInc(1);
    tb->clk = 1;
    tb->eval();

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
    for(int i = 0; i < n_retire; i++) {
      const uint32_t rpc = static_cast<uint32_t>(retire_pcs[i]);
      ++insns_retired;
      last_retire = 0;
      last_retired_pc = rpc;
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
      execPPC(ss);
      ++n_checks;
      last_check = 0;
      last_match_pc = rpc;
      if(ss->brk) {
	std::cout << "FAIL: the RTL retired pc " << std::hex << rpc << std::dec
		  << ", where the ISS halted\n";
	incorrect = true;
	break;
      }
    }
    if(incorrect) {
      break;
    }
    if(tb->retire_reg_two_valid) {
      s->r[tb->retire_reg_two_ptr] = tb->retire_reg_two_data;
    }

    /* architectural compare once the cycle's writebacks have landed */
    if(enable_checker and (n_retire != 0)) {
      sync_flags(s);
      s->r[AR_ZERO] = 0;
      for(uint32_t i = 0; i < N_ARCH_REGS; i++) {
	if(s->r[i] != ss->r[i]) {
	  std::cout << "register r[" << i << "] does not match : rtl " << std::hex << s->r[i]
		    << " simulator " << ss->r[i] << std::dec << " after " << std::hex << last_match_pc << std::dec
		    << " : " << getAsmString(get_insn(last_match_pc, s), last_match_pc) << "\n";
	  incorrect = true;
	}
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
      incorrect = true;
      break;
    }
    if(tb->got_break) {
      /* the RTL halted in error mode at epc without retiring it: the ISS must
       * halt there too, with the same memory (the caches were flushed first) */
      std::cout << "RTL error mode at pc " << std::hex << tb->epc << std::dec << " : "
		<< getAsmString(get_insn(tb->epc, s), tb->epc) << "\n";
      if(enable_checker) {
	if(ss->pc == static_cast<uint32_t>(tb->epc)) {
	  execPPC(ss);
	}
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
    tb->clk = 0;
    tb->eval();
    ++globals::cycle;
  }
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
  std::cout << "branches = " << n_branches << ", mispredicts = " << n_mispredicts
	    << ", checked = " << n_checks << "\n";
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
