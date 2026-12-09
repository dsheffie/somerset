#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <string>
#include <vector>
#include <boost/program_options.hpp>

#include "interpret.hh"
#include "loadelf.hh"
#include "disassemble.hh"
#include "helper.hh"
#include "globals.hh"
#include "uart16550.hh"

/* Standalone somerset (32-bit PowerPC) ISS driver: run a static ELF, optionally
 * under Linux ppc32 user-mode syscall emulation (--user) so the same binary
 * can be diffed against qemu-ppc. */

namespace globals {
  bool enClockFuncts = false;
  uint64_t cycle = 0;
  bool trace_retirement = false;
  bool trace_fp = false;
  bool report_syscalls = false;
};

int main(int argc, char *argv[]) {
  namespace po = boost::program_options;
  std::string filename, pctrace;
  uint64_t max_icnt = ~0ULL;
  bool user = false, sys = false, trace = false, dump = false;
  std::vector<std::string> args;
  try {
    po::options_description desc("Options");
    desc.add_options()
      ("help", "print help")
      ("file,f", po::value<std::string>(&filename), "ppc32 elf binary")
      ("pctrace", po::value<std::string>(&pctrace), "write every executed pc (hex, one per line) to this file")
      ("maxicnt,m", po::value<uint64_t>(&max_icnt), "max instructions to execute")
      ("user,u", po::bool_switch(&user), "linux ppc32 user-mode syscall emulation")
      ("system,s", po::bool_switch(&sys), "full system: OEA state, exceptions, MMU, the minimal board's UART and sim-control devices")
      ("args,a", po::value<std::vector<std::string>>(&args)->multitoken(), "--user: the guest's arguments (argv[1..])")
      ("trace,t", po::bool_switch(&trace), "print every executed instruction")
      ("dump,d", po::bool_switch(&dump), "dump register state at exit");
    po::variables_map vm;
    /* the guest's arguments may also follow the options (after --, for ones
     * that start with a dash) */
    po::positional_options_description pos;
    pos.add("args", -1);
    po::store(po::command_line_parser(argc, argv).options(desc).positional(pos).run(), vm);
    po::notify(vm);
    if(vm.count("help") or filename.empty()) {
      std::cout << desc << "\n";
      return 1;
    }
  }
  catch(po::error &e) {
    std::cerr << "command line error : " << e.what() << "\n";
    return 1;
  }

  sparse_mem mem;
  state_t *s = new state_t(mem);
  initState(s);
  s->user_emu = user;
  /* --system: firmware's hand-off state -- real mode, vectors at 0, machine
   * checks on; DEC positive so no decrementer exception at time zero */
  if(sys) {
    s->oea = true;
    s->msr = MSR_ME;
    s->dec = 0x7fffffffu;
    s->uart = new uart16550_t();
  }
  s->args = args;
  load_elf(filename.c_str(), s);
  FILE *pcfp = pctrace.empty() ? nullptr : fopen(pctrace.c_str(), "w");
  initCapstone();

  while(not s->brk and s->icnt < max_icnt) {
    if(pcfp) {
      fprintf(pcfp, "%08x\n", s->pc);
    }
    if(trace) {
      const uint32_t inst = get_insn_word(s);
      fprintf(stderr, "%08x %08x : %s\n", s->pc, inst, getAsmString(inst, s->pc).c_str());
    }
    execPPC(s);
  }

  if(dump) {
    std::cerr << *s;
  }
  std::cerr << "ISS: " << s->icnt << " insns, exit code " << s->exit_code
	    << (s->error_mode ? " (error mode)" : "") << "\n";
  stopCapstone();
  if(pcfp) {
    fclose(pcfp);
  }
  const int rc = s->error_mode ? 125 : s->exit_code;
  delete s->uart;
  delete s;
  return rc;
}
