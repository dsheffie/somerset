#ifndef __GDB_STUB_HH__
#define __GDB_STUB_HH__

#include <cstdint>
#include <string>
#include <vector>

class state_t;

/* ppc_iss --gdb PORT: a gdb remote-protocol stub (gdb-multiarch, "target
 * remote :PORT").  The ISS waits for gdb before the first instruction and
 * stops on a breakpoint, after a step, or on ^C.  Registers are gdb's
 * powerpc:common set (target.xml: r0-r31, f0-f31, pc msr cr lr ctr xer
 * fpscr); memory goes through the data MMU, never to a device.  Breakpoints
 * are a PC list checked before each instruction (no code patching). */
class gdb_stub_t {
public:
  gdb_stub_t(state_t *s, int port);
  ~gdb_stub_t();
  /* before each instruction: stop here?  (the fast path is the two tests) */
  bool check(uint32_t pc) {
    hist[hist_n++ & (HIST_N - 1)] = pc;   /* "monitor pchist" */
    ++poll_ctr;   /* counted here only: check_slow tests it */
    if(not stepping and bps.empty() and (poll_ctr & POLL_MASK) != 0) {
      return false;
    }
    return check_slow(pc);
  }
  /* stopped: serve gdb until it continues, steps, kills or detaches */
  void stopped(int sig);
  /* the ISS is done (exit, error, -m): tell gdb */
  void exited(int code);
  bool attached() const {
    return fd >= 0;
  }

private:
  static const uint32_t POLL_MASK = (1u << 20) - 1;   /* look for ^C every 1M insns */
  static const uint32_t HIST_N = 256;                 /* power of two */
  uint32_t hist[HIST_N] = {0};
  uint64_t hist_n = 0;
  state_t *s;
  int listen_fd = -1, fd = -1;
  std::vector<uint32_t> bps;
  bool stepping = false;   /* stop before the next instruction */
  uint32_t poll_ctr = 0;
  int stop_sig = 0;

  bool check_slow(uint32_t pc);
  bool interrupted();
  bool get_packet(std::string &pkt);
  void put_packet(const std::string &body);
  bool handle(const std::string &pkt);
  std::string monitor(const std::string &cmd);
  std::string read_reg(int n);
  void write_reg(int n, const char *hex);
  void close_conn();
};

#endif
