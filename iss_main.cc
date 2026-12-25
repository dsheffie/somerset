#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>
#include <boost/program_options.hpp>

#include "interpret.hh"
#include "gdb_stub.hh"
#include "loadelf.hh"
#include "disassemble.hh"
#include "helper.hh"
#include "globals.hh"
#include "uart16550.hh"
#include "mac_board.hh"
#include "mac_sst1.hh"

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
  std::string savepa, filename, pctrace, mac_rom, bintrace, dumpva, dumppa, watchpa, watchva, watchpc, cdr, hd, input, fbdump, nvram;
  std::string snd_wav, sst1_dump;
  bool snd_paced = false;
  uint32_t icnt_shift = 4;
  uint64_t max_icnt = ~0ULL;
  int gdb_port = 0;
  uint64_t stop_rec = ~0ULL, n_rec = 0;
  uint64_t scsi_irq_delay_ns = 0;
  std::string scsi_log;
  bool user = false, sys = false, trace = false, dump = false, mouse_rel = false, scsi_fsm = false, sst1 = false;
  mac_sst1_t *sst1_card = nullptr;
  std::vector<std::string> args;
  try {
    po::options_description desc("Options");
    desc.add_options()
      ("help", "print help")
      ("file,f", po::value<std::string>(&filename), "ppc32 elf binary")
      ("pctrace", po::value<std::string>(&pctrace), "write every executed pc (hex, one per line) to this file")
      ("bintrace", po::value<std::string>(&bintrace), "write {pc, insn} (two big-endian words) per instruction started, as DingusPPC's DPPC_TRACE")
      ("mac", po::value<std::string>(&mac_rom), "boot a Power Macintosh 8600 from this 4MB Old World ROM (no ELF)")
      ("cdr", po::value<std::string>(&cdr), "--mac: a CD-ROM image on the external SCSI bus (ID 3)")
      ("hd", po::value<std::string>(&hd), "--mac: a hard disk image (written in place) on the external SCSI bus (ID 0)")
      ("nvram", po::value<std::string>(&nvram), "--mac: the 8KB NVRAM image: read at start if it exists, written at exit")
      ("icnt-shift", po::value<uint32_t>(&icnt_shift), "--mac: one instruction takes 1 << N ns of guest time (default 4, as DingusPPC; 2 for Rhapsody's timebase calibration)")
      ("input", po::value<std::string>(&input), "--mac: a script of mouse/keyboard input (mac_board.cc input_step; may be a FIFO)")
      ("scsi-irq-delay-ns", po::value<uint64_t>(&scsi_irq_delay_ns), "--mac debug: hold each rising 53C94 interrupt this many ns")
      ("scsi-fsm", po::bool_switch(&scsi_fsm), "--mac: Curio's 53C94 is the state machine model (mac_53c94.hh), the RTL's reference")
      ("scsi-log", po::value<std::string>(&scsi_log), "--mac debug: write the 53C94's register accesses, interrupts, DMA and the CDBs to this file (mac_scsi.hh log_ev)")
      ("mouse-rel", po::bool_switch(&mouse_rel), "--input: move sends the pointer's motion as ADB moves, open loop (a guest without the Mac OS RawMouse global, e.g. Rhapsody)")
      ("gdb", po::value<int>(&gdb_port), "wait for gdb (target remote :PORT) on this localhost port before the first instruction")
      ("maxicnt,m", po::value<uint64_t>(&max_icnt), "max instructions to execute")
      ("user,u", po::bool_switch(&user), "linux ppc32 user-mode syscall emulation")
      ("system,s", po::bool_switch(&sys), "full system: OEA state, exceptions, MMU, the minimal board's UART and sim-control devices")
      ("args,a", po::value<std::vector<std::string>>(&args)->multitoken(), "--user: the guest's arguments (argv[1..])")
      ("trace,t", po::bool_switch(&trace), "print every executed instruction")
      ("dump,d", po::bool_switch(&dump), "dump register state at exit")
      ("watchpa", po::value<std::string>(&watchpa), "report every store to this physical word (hex)")
      ("watchva", po::value<std::string>(&watchva), "report every load and store touching this logical word (hex)")
      ("watchpc", po::value<std::string>(&watchpc), "before these PCs execute (hex, comma separated), report r1, r2, LR and 20(r1)")
      ("stoprec", po::value<uint64_t>(&stop_rec), "stop before --bintrace record N (the trace-diff index)")
      ("fbdump", po::value<std::string>(&fbdump), "--mac: at exit, write the screen as a PPM")
      ("snd-wav", po::value<std::string>(&snd_wav), "--mac: write the sound output as a .wav")
      ("snd-paced", po::bool_switch(&snd_paced), "--mac: take the sound output at its sample rate (rate / 100 frames each 10ms), as the RTL sink, not the whole queue")
      ("sst1", po::bool_switch(&sst1), "--mac: a 3dfx Voodoo Graphics (SST-1) card in PCI slot A1")
      ("sst1-dump", po::value<std::string>(&sst1_dump), "--sst1: write each displayed frame to DIR/sst1_NNNN.ppm")
      ("dumppa", po::value<std::string>(&dumppa), "at exit, print the words at these physical addresses (hex, comma separated)")
      ("savepa", po::value<std::string>(&savepa), "at exit, write physical memory START,LEN (hex) to FILE: START,LEN,FILE")
      ("dumpva", po::value<std::string>(&dumpva), "at exit, translate these data addresses (hex, comma separated) and print the words");
    po::variables_map vm;
    /* the guest's arguments may also follow the options (after --, for ones
     * that start with a dash) */
    po::positional_options_description pos;
    pos.add("args", -1);
    po::store(po::command_line_parser(argc, argv).options(desc).positional(pos).run(), vm);
    po::notify(vm);
    if(vm.count("help") or (filename.empty() and mac_rom.empty())) {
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
  /* --mac: hard reset -- real mode, vectors at 0xfff00000, the ROM's reset
   * vector; DEC all ones (as DingusPPC) */
  if(not mac_rom.empty()) {
    s->oea = true;
    s->msr = MSR_IP;
    s->dec = 0xffffffffu;
    s->mac = new mac_board_t(s);
    s->mac->icnt_shift = icnt_shift;
    s->mac->snd_paced = snd_paced;
    if(not snd_wav.empty() and not s->mac->snd_wav_open(snd_wav)) {
      std::cerr << "ISS: cannot write " << snd_wav << "\n";
      return 1;
    }
    if(not s->mac->load_rom(mac_rom)) {
      std::cerr << "ISS: " << mac_rom << " is not a 4MB ROM image\n";
      return 1;
    }
    if(sst1) {
      sst1_card = new mac_sst1_t(s->mac, sst1_dump);
      s->mac->attach_card(sst1_card);
    }
    if(not s->mac->attach_cdrom(cdr)) {
      std::cerr << "ISS: cannot open CD-ROM image " << cdr << "\n";
      return 1;
    }
    if(not hd.empty() and not s->mac->attach_hd(hd)) {
      std::cerr << "ISS: cannot open hard disk image " << hd << "\n";
      return 1;
    }
    /* both ports to stdout: A is Open Firmware's ttya, B AIX's console */
    s->mac->serial_out = [](int ch, uint8_t v) {
      (void)ch;
      fputc(v, stdout);
      fflush(stdout);
    };
    if(not nvram.empty() and not s->mac->nvram_open(nvram)) {
      std::cerr << "ISS: cannot read NVRAM image " << nvram << "\n";
      return 1;
    }
    s->mac->host_mouse_rel(mouse_rel);
    if(scsi_fsm) {
      if(scsi_irq_delay_ns) {
	std::cerr << "ISS: --scsi-irq-delay-ns needs the other 53C94 model\n";
	return 1;
      }
      s->mac->scsi_fsm();
    }
    s->mac->scsi_irq_delay(scsi_irq_delay_ns);
    if(not scsi_log.empty() and not s->mac->scsi_log_open(scsi_log)) {
      std::cerr << "ISS: cannot open " << scsi_log << "\n";
      return 1;
    }
    if(not input.empty() and not s->mac->input_open(input)) {
      std::cerr << "ISS: cannot open input script " << input << "\n";
      return 1;
    }
    s->pc = mac_board_t::RESET_PC;
  }
  if(not watchpc.empty()) {
    std::stringstream ss(watchpc);
    std::string tok;
    while(std::getline(ss, tok, ',')) {
      s->watch_pcs.push_back(static_cast<uint32_t>(std::stoul(tok, nullptr, 16)));
    }
  }
  if(not watchva.empty()) {
    s->watch_va = static_cast<uint32_t>(std::stoul(watchva, nullptr, 16));
  }
  if(not watchpa.empty()) {
    s->watch_pa = static_cast<uint32_t>(std::stoul(watchpa, nullptr, 16));
  }
  s->args = args;
  if(not filename.empty()) {
    load_elf(filename.c_str(), s);
  }
  FILE *pcfp = pctrace.empty() ? nullptr : fopen(pctrace.c_str(), "w");
  FILE *btfp = bintrace.empty() ? nullptr : fopen(bintrace.c_str(), "wb");
  initCapstone();
  gdb_stub_t *gdb = gdb_port ? new gdb_stub_t(s, gdb_port) : nullptr;

  while(not s->brk and s->icnt < max_icnt) {
    if(gdb and gdb->check(s->pc)) {
      gdb->stopped(0);
      if(s->brk) {
	break;
      }
    }
    if(pcfp) {
      fprintf(pcfp, "%08x\n", s->pc);
    }
    /* an interrupt is not an instruction started (DingusPPC takes it the
     * moment it is raised) */
    if(btfp and not irq_next(s)) {
      uint32_t inst;
      if(fetch_insn_word(s, inst)) {
	if(n_rec++ == stop_rec) {
	  break;
	}
	const uint32_t rec[2] = {__builtin_bswap32(s->pc), __builtin_bswap32(inst)};
	fwrite(rec, sizeof(rec), 1, btfp);
      }
    }
    if(trace) {
      const uint32_t inst = get_insn_word(s);
      fprintf(stderr, "%08x %08x : %s\n", s->pc, inst, getAsmString(inst, s->pc).c_str());
    }
    const uint64_t ic = s->icnt;
    execPPC(s);
    if(s->mac) {
      s->mac->after_insn(s->icnt != ic, s->sync_exc);
      if(s->icnt >= s->mac->input_wake) {
	s->mac->input_step();
      }
    }
  }

  if(dump) {
    std::cerr << *s;
  }
  for(size_t p = 0; p < dumpva.size(); ) {
    size_t e = dumpva.find(',', p);
    if(e == std::string::npos) {
      e = dumpva.size();
    }
    debug_va(s, static_cast<uint32_t>(std::stoul(dumpva.substr(p, e - p), nullptr, 16)));
    p = e + 1;
  }
  for(size_t p = 0; p < dumppa.size(); ) {
    size_t e = dumppa.find(',', p);
    if(e == std::string::npos) {
      e = dumppa.size();
    }
    debug_pa(s, static_cast<uint32_t>(std::stoul(dumppa.substr(p, e - p), nullptr, 16)));
    p = e + 1;
  }
  if(not savepa.empty()) {
    const size_t c1 = savepa.find(','), c2 = savepa.find(',', c1 + 1);
    const uint32_t start = static_cast<uint32_t>(std::stoul(savepa.substr(0, c1), nullptr, 16));
    const uint32_t len = static_cast<uint32_t>(std::stoul(savepa.substr(c1 + 1, c2 - c1 - 1), nullptr, 16));
    FILE *fp = fopen(savepa.substr(c2 + 1).c_str(), "wb");
    if(fp) {
      for(uint32_t i = 0; i < len; i++) {
	const uint8_t b = s->mem.get<uint8_t>(start + i);
	fwrite(&b, 1, 1, fp);
      }
      fclose(fp);
    }
  }
  if(gdb) {
    gdb->exited(s->exit_code);
    delete gdb;
  }
  std::cerr << "ISS: " << s->icnt << " insns, exit code " << s->exit_code
	    << (s->error_mode ? " (error mode)" : "") << "\n";
  stopCapstone();
  if(pcfp) {
    fclose(pcfp);
  }
  if(btfp) {
    fclose(btfp);
  }
  if(s->mac) {
    s->mac->report();
    if(not fbdump.empty()) {
      s->mac->fb_dump(fbdump.c_str());
    }
    s->mac->nvram_save();
    delete s->mac;
    delete sst1_card;
  }
  const int rc = s->error_mode ? 125 : s->exit_code;
  delete s->uart;
  delete s;
  return rc;
}
