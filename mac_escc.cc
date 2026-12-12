/* The Power Mac 8600's ESCC: a port of DingusPPC's (see mac_escc.hh) */
#include <cstdio>
#include "mac_escc.hh"

enum {
  WR0 = 0, WR2 = 2, WR3 = 3, WR4 = 4, WR7 = 7, WR8 = 8, WR9 = 9, WR10 = 10, WR11 = 11,
  WR14 = 14, WR15 = 15, WR7_PRIME = 16, RX_GAP = 2000,
  RR0 = 0, RR1 = 1, RR2 = 2, RR3 = 3, RR8 = 8, RR10 = 10,
  RR0_RX_CHAR_AVAIL = 1 << 0, RR0_SYNC_HUNT = 1 << 4, RR1_ALL_SENT = 1 << 0,
  RR10_TWO_CLOCKS_MISSING = 1 << 6, RR10_ONE_CLOCK_MISSING = 1 << 7,
  WR0_COMMAND_CODES = 7 << 3, WR0_POINT_HIGH = 1 << 3, WR0_REG_SEL = 7,
  WR3_RX_ENABLE = 1 << 0, WR3_ENTER_HUNT = 1 << 4,
  WR4_SYNC_MODE = 3 << 4, WR4_SDLC_MODE = 2 << 4, WR4_STOP_BITS = 3 << 2, WR4_SYNC_MODES_ENABLE = 0,
  WR9_RESET_BITS = 3 << 6, WR9_CHANNEL_RESET_B = 1 << 6, WR9_CHANNEL_RESET_A = 2 << 6,
  WR9_FORCE_HW_RESET = 3 << 6, WR9_INT_CONTROL_BITS = 0x3f, WR9_MASK_WITHOUT_INTACK = 1 << 5,
  WR9_NO_VECTOR = 1 << 1, WR9_VECTOR_INCLUDES_STATUS = 1 << 0,
  WR14_DPLL_COMMAND_BITS = 7 << 5, WR14_DPLL_ENTER_SEARCH = 1 << 5, WR14_DPLL_RESET_MISSING = 2 << 5,
  WR15_SDLC_ENHANCEMENT = 1 << 0,
  /* MacRISC register order, then the LocalTalk registers */
  PORT_B_CMD = 0, PORT_B_DATA, PORT_A_CMD, PORT_A_DATA, ENH_REG_B, ENH_REG_A,
  REC_COUNT = 8, START_A, START_B, DETECT_AB,
};

const uint8_t mac_escc_t::COMPAT_TO_MACRISC[6] = {
  PORT_B_CMD, PORT_A_CMD, PORT_B_DATA, PORT_A_DATA, ENH_REG_B, ENH_REG_A
};

mac_escc_t::mac_escc_t() {
  reset();
}

void mac_escc_t::reset() {
  master_int_cntrl &= (WR9_NO_VECTOR | WR9_VECTOR_INCLUDES_STATUS);
  master_int_cntrl |= WR9_FORCE_HW_RESET;
  reg_ptr = WR0;
  ch_a.reset(true);
  ch_b.reset(true);
}

uint8_t mac_escc_t::read(uint8_t reg) {
  switch(reg)
    {
    case PORT_B_CMD: return read_internal(ch_b);
    case PORT_A_CMD: return read_internal(ch_a);
    case PORT_B_DATA: return ch_b.receive_byte();
    case PORT_A_DATA: return ch_a.receive_byte();
    case ENH_REG_B: return ch_b.enh_reg;
    case ENH_REG_A: return ch_a.enh_reg;
    case REC_COUNT: return recovery_counter;
    case START_A: return start_a;
    case START_B: return start_b;
    case DETECT_AB: return detect_ab;
    default:
      fprintf(stderr, "MAC: ESCC read of register %x\n", reg);
      return 0;
    }
}

/* the LocalTalk start bits also drive the TX DMA channel's s5 (end of
 * packet), which is not modeled: no DMA */
void mac_escc_t::write(uint8_t reg, uint8_t v) {
  switch(reg)
    {
    case PORT_B_CMD: write_internal(ch_b, v); break;
    case PORT_A_CMD: write_internal(ch_a, v); break;
    case PORT_B_DATA: case PORT_A_DATA:
      if(tx) {
	tx(reg == PORT_A_DATA ? 0 : 1, v);
      }
      break;
    case ENH_REG_B: case ENH_REG_A: {
      channel_t &ch = (reg == ENH_REG_A) ? ch_a : ch_b;
      if((v ^ ch.enh_reg) & 0x10) {
	ch.enh_reg = v & 0x10;
      }
      break;
    }
    case REC_COUNT: recovery_counter = v; break;
    case START_A:
      start_a = v & 1;
      detect_ab = start_a ? (detect_ab | 2) : (detect_ab & ~2);
      break;
    case START_B:
      start_b = v & 1;
      detect_ab = start_b ? (detect_ab | 1) : (detect_ab & ~1);
      break;
    default:
      fprintf(stderr, "MAC: ESCC write %02x to register %x\n", v, reg);
      break;
    }
}

uint8_t mac_escc_t::read_internal(channel_t &ch) {
  const uint8_t v = (reg_ptr == RR2) ? int_vec : ch.read_reg(reg_ptr);
  reg_ptr = RR0;
  return v;
}

void mac_escc_t::write_internal(channel_t &ch, uint8_t v) {
  switch(reg_ptr)
    {
    case WR0:
      reg_ptr = v & WR0_REG_SEL;
      if((v & WR0_COMMAND_CODES) == WR0_POINT_HIGH) {
	reg_ptr |= WR8;
      }
      return;
    case WR2:
      int_vec = v;
      break;
    case WR9:
      switch(v & WR9_RESET_BITS)
	{
	case WR9_CHANNEL_RESET_B:
	  master_int_cntrl &= ~WR9_MASK_WITHOUT_INTACK;
	  ch_b.reset(false);
	  break;
	case WR9_CHANNEL_RESET_A:
	  master_int_cntrl &= ~WR9_MASK_WITHOUT_INTACK;
	  ch_a.reset(false);
	  break;
	case WR9_FORCE_HW_RESET:
	  reset();
	  break;
	default:
	  break;
	}
      master_int_cntrl = v & WR9_INT_CONTROL_BITS;
      break;
    case WR8:
      if(tx) {
	tx(&ch == &ch_a ? 0 : 1, v);
      }
      ch.write_reg(reg_ptr, v);
      break;
    default:
      ch.write_reg(reg_ptr, v);
      break;
    }
  reg_ptr = WR0;
}

void mac_escc_t::channel_t::reset(bool hw) {
  write_regs[WR0] = 0;
  write_regs[1] &= 0x24;
  write_regs[WR3] &= 0xfe;
  write_regs[WR4] |= 0x04;
  write_regs[5] &= 0x61;
  write_regs[WR15] = 0xf8;
  read_regs[RR0] &= 0x38;
  read_regs[RR0] |= 0x44;
  read_regs[RR1] = 0x06 | RR1_ALL_SENT;   /* DingusPPC's hack: ALL_SENT */
  read_regs[RR3] = 0;
  read_regs[RR10] = 0;
  if(hw) {
    write_regs[WR9] &= 0x03;
    write_regs[WR9] |= 0xc0;
    write_regs[WR10] = 0;
    write_regs[WR11] = 8;
    write_regs[WR14] &= 0xc0;
  }
  else {
    write_regs[WR9] &= ~0x20;
    write_regs[WR10] &= 0x60;
    write_regs[WR14] &= 0xc3;
  }
  write_regs[WR14] |= 0x20;
}

/* the DPLL and baud rate generator state is never read back: only RR10's
 * missing-clock bits are kept */
void mac_escc_t::channel_t::write_reg(int r, uint8_t v) {
  if(r == WR7 and (write_regs[WR15] & WR15_SDLC_ENHANCEMENT)) {
    r = WR7_PRIME;
  }
  switch(r)
    {
    case WR3:
      if((write_regs[WR3] ^ v) & WR3_ENTER_HUNT) {
	write_regs[WR3] |= WR3_ENTER_HUNT;
	read_regs[RR0] |= RR0_SYNC_HUNT;
      }
      if((write_regs[WR3] ^ v) & WR3_RX_ENABLE) {
	if(v & WR3_RX_ENABLE) {
	  write_regs[WR3] |= WR3_RX_ENABLE;
	}
	else {
	  write_regs[WR3] ^= WR3_RX_ENABLE;
	  write_regs[WR3] |= WR3_ENTER_HUNT;
	  read_regs[RR0] |= RR0_SYNC_HUNT;
	}
      }
      write_regs[WR3] = static_cast<uint8_t>((write_regs[WR3] & (WR3_RX_ENABLE | WR3_ENTER_HUNT)) |
					     (v & ~(WR3_RX_ENABLE | WR3_ENTER_HUNT)));
      return;
    case WR4:
      if((v & WR4_STOP_BITS) == WR4_SYNC_MODES_ENABLE and (v & WR4_SYNC_MODE) == WR4_SDLC_MODE and
	 not (write_regs[WR3] & WR3_RX_ENABLE)) {
	read_regs[RR0] |= RR0_SYNC_HUNT;
      }
      break;
    case WR8:
      write_regs[WR8] = v;   /* send_byte: write_internal calls tx */
      return;
    case WR14: {
      const uint8_t cmd = v & WR14_DPLL_COMMAND_BITS;
      if(cmd == WR14_DPLL_ENTER_SEARCH or cmd == WR14_DPLL_RESET_MISSING) {
	read_regs[RR10] &= ~(RR10_TWO_CLOCKS_MISSING | RR10_ONE_CLOCK_MISSING);
      }
      return;
    }
    default:
      break;
    }
  write_regs[r] = v;
}

uint8_t mac_escc_t::channel_t::read_reg(int r) {
  if(r == RR0) {
    read_regs[RR0] &= ~RR0_RX_CHAR_AVAIL;
    rx_polls++;
    if(not rx.empty() and (rx_polls > RX_GAP)) {
      read_regs[RR0] |= RR0_RX_CHAR_AVAIL;
    }
    return read_regs[RR0];
  }
  if(r == RR8) {
    return receive_byte();
  }
  return read_regs[r];
}

uint8_t mac_escc_t::channel_t::receive_byte() {
  read_regs[RR0] &= ~RR0_RX_CHAR_AVAIL;
  read_regs[RR8] = 0;
  if(not rx.empty() and (rx_polls > RX_GAP)) {
    read_regs[RR8] = rx.front();
    rx.pop_front();
    rx_polls = 0;
  }
  return read_regs[RR8];
}
