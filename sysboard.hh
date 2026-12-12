#ifndef __SYSBOARD_HH__
#define __SYSBOARD_HH__

#include <cstdint>
#include "interpret.hh"
#include "uart16550.hh"

/* the somerset minimal board (somerset.dts) behind the Kansas SoC's window:
 * the 16550 at UART_PA and sim-control at SIMCTL_PA (a word store there is
 * poweroff's exit code).  ONE source for the ARM board program and the co-sim
 * testbench (kansas_core --sys), as win_service.h.  The window hands the board
 * big-endian values, one access per record.  No interrupt line: Linux's 8250
 * driver polls. */
struct sysboard_t {
  uart16550_t uart;
  bool halted = false;
  int32_t exit_code = 0;

  uint64_t ld(uint32_t pa, uint32_t bytes) {
    if((bytes == 1) and ((pa & ~7u) == UART_PA)) {
      return uart.read_reg(pa & 7);
    }
    return 0;
  }
  void st(uint32_t pa, uint32_t bytes, uint64_t v) {
    if((bytes == 1) and ((pa & ~7u) == UART_PA)) {
      uart.write_reg(pa & 7, static_cast<uint8_t>(v));
    }
    else if((bytes == 4) and (pa == SIMCTL_PA)) {
      exit_code = static_cast<int32_t>(v);
      halted = true;
    }
  }
};

/* the Kansas reset is the Mac's (MSR[IP]: vectors at 0xfff00000, pc
 * 0xfff00100); for Linux, the board puts this stub at the reset vector, in
 * the ROM's place: firmware's hand-off (iss_main.cc --system) -- real mode,
 * vectors at 0, machine checks on -- then the kernel's entry, r4/r5 zero */
static inline void sysboard_reset_stub(uint32_t entry, uint32_t w[8]) {
  w[0] = 0x3ca00000u | (entry >> 16);       /* lis r5, entry@h */
  w[1] = 0x60a50000u | (entry & 0xffffu);   /* ori r5, r5, entry@l */
  w[2] = 0x7cba03a6u;                       /* mtsrr0 r5 */
  w[3] = 0x38801000u;                       /* li r4, MSR_ME */
  w[4] = 0x7c9b03a6u;                       /* mtsrr1 r4 */
  w[5] = 0x38800000u;                       /* li r4, 0 */
  w[6] = 0x38a00000u;                       /* li r5, 0 */
  w[7] = 0x4c000064u;                       /* rfi */
}

#endif
