#ifndef __UART16550_HH__
#define __UART16550_HH__

#include <cstdint>
#include <cstdio>
#include <poll.h>
#include <unistd.h>

/* --system: the minimal board's console, a 16550 with byte-wide registers
 * (reg-shift 0).  Transmit goes straight to the host's stdout; receive polls
 * the host's stdin.  The FIFOs are not modeled (bytes move one at a time),
 * there is no interrupt line (Linux's 8250 driver polls when the device tree
 * gives no interrupt), and no modem lines. */
class uart16550_t {
public:
  uint8_t ier = 0, fcr = 0, lcr = 0, mcr = 0, scr = 0, dll = 0, dlm = 0;
  int rx = -1;   /* the received byte not yet read, or -1 */

  bool rx_ready() {
    if(rx < 0) {
      struct pollfd p = {0, POLLIN, 0};
      uint8_t c = 0;
      if(poll(&p, 1, 0) == 1 and (p.revents & POLLIN) and read(0, &c, 1) == 1) {
	rx = c;
      }
    }
    return rx >= 0;
  }
  uint8_t read_reg(uint32_t r) {
    const bool dlab = (lcr & 0x80) != 0;
    switch(r & 7)
      {
      case 0:
	if(dlab) {
	  return dll;
	}
	if(rx_ready()) {
	  const uint8_t c = static_cast<uint8_t>(rx);
	  rx = -1;
	  return c;
	}
	return 0;
      case 1:
	return dlab ? dlm : ier;
      case 2: { /* IIR: received data, else THR empty, if IER enables them.
		 * There is no interrupt line, but the 8250 driver's poll
		 * timer reads IIR and only moves bytes when it names a
		 * source.  The transmitter is always empty, so THRI stays
		 * up while IER asks for it. */
	const uint8_t fifo = (fcr & 1) ? 0xc0 : 0x00;
	if((ier & 0x01) and rx_ready()) {
	  return fifo | 0x04;
	}
	if(ier & 0x02) {
	  return fifo | 0x02;
	}
	return fifo | 0x01;
      }
      case 3:
	return lcr;
      case 4:
	return mcr;
      case 5:   /* LSR: THRE | TEMT, DR when a byte is waiting */
	return 0x60 | (rx_ready() ? 0x01 : 0x00);
      case 6:   /* MSR: CTS DSR DCD */
	return 0xb0;
      default:
	return scr;
      }
  }
  void write_reg(uint32_t r, uint8_t v) {
    const bool dlab = (lcr & 0x80) != 0;
    switch(r & 7)
      {
      case 0:
	if(dlab) {
	  dll = v;
	}
	else {
	  fputc(v, stdout);
	  fflush(stdout);
	}
	break;
      case 1:
	if(dlab) {
	  dlm = v;
	}
	else {
	  ier = v;
	}
	break;
      case 2:
	fcr = v;
	break;
      case 3:
	lcr = v;
	break;
      case 4:
	mcr = v;
	break;
      case 7:
	scr = v;
	break;
      default:
	break;
      }
  }
};

#endif
