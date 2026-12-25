/* mac_cuda.cc: the VIA and Cuda of ppc_iss --mac (mac_board.hh).  The VIA is
 * a 6522 (Apple's cell: T1LH writes clear the T1 flag, port A unused); Cuda
 * talks to the host over the VIA's shift register with three port B lines --
 * TIP and BYTEACK from the host, TREQ from Cuda -- and answers each packet
 * (ADB, pseudo commands) after DingusPPC's delays: SR interrupt 61us after a
 * TIP edge, 71us after a byte in, 88us after a byte out; a response's TREQ
 * 13us after the packet. */
#include <cstdio>
#include <cstring>
#include <algorithm>
#include "mac_board.hh"

static const uint64_t NS_PER_SEC = 1000000000ull;
static const uint32_t VIA_CLOCK_HZ = 783360;
/* one VIA clock in ns, 37 fraction bits; the clock in GHz, 42 fraction bits */
static const uint64_t VIA_CLK_DUR = static_cast<uint64_t>(static_cast<long double>(NS_PER_SEC) *
							   (1ull << 37) / VIA_CLOCK_HZ);
static const uint32_t VIA_CLK_FREQ = static_cast<uint32_t>((static_cast<uint64_t>(VIA_CLOCK_HZ) << 42) / NS_PER_SEC);

/* port B */
#define CUDA_TIP     0x20u
#define CUDA_BYTEACK 0x10u
#define CUDA_TREQ    0x08u
/* IFR */
#define VIA_IF_SR 0x04u
#define VIA_IF_T2 0x20u
#define VIA_IF_T1 0x40u
/* packet types, errors, ADB status */
#define PKT_ADB    0
#define PKT_PSEUDO 1
#define PKT_ERROR  2
#define ERR_BAD_PKT  1
#define ERR_BAD_CMD  2
#define ERR_BAD_SIZE 3
#define ERR_BAD_PAR  4
#define ERR_I2C      5
#define ADB_STAT_TIMEOUT  0x02u
#define ADB_STAT_RESPONSE 0x80u
#define ADB_STAT_AUTOPOLL 0x40u
/* the deterministic real-time clock's start: 2001-03-24 12:00, seconds since
 * 1904 (DingusPPC's --deterministic default) */
static const uint32_t RTC_START = 3068280000u;

/* ---- the VIA ---- */
uint16_t mac_cuda_t::counter_val(uint16_t last, uint64_t start) {
  const uint64_t t = board->now();
  if(t <= start) {
    return last;
  }
  return static_cast<uint16_t>(last - (static_cast<uint64_t>((static_cast<unsigned __int128>(VIA_CLK_FREQ) * (t - start)) >> 32) >> 10));
}

/* T1 times out N + 3 clocks after the load (free running: reloads from the
 * latches and restarts at the time it is seen) */
void mac_cuda_t::activate_t1(uint64_t start) {
  t1_start = start;
  const uint64_t timeout = start + ((VIA_CLK_DUR * (t1_counter + 3u) + (1ull << 36)) >> 37);
  board->add_timer(t1_timer, timeout, 0, [this]() {
      t1_counter = static_cast<uint16_t>((t1lh << 8) | t1ll);
      set_ifr(VIA_IF_T1);
      if(acr & 0x40u) {
	activate_t1(board->now());
      }
    });
}

/* T2 counts from half a clock after the load and times out N + 1 clocks later */
void mac_cuda_t::activate_t2(uint64_t start) {
  start += (VIA_CLK_DUR + (1ull << 37)) >> 38;
  t2_start = start;
  const uint64_t timeout = start + ((VIA_CLK_DUR * (t2_counter + 1u) + (1ull << 36)) >> 37);
  board->add_timer(t2_timer, timeout, 0, [this]() {
      set_ifr(VIA_IF_T2);
    });
}

/* a T2 timeout due but not yet run shows in a register read now */
void mac_cuda_t::check_t2() {
  if(t2_timer.active and board->now() >= t2_timer.timeout) {
    board->cancel_timer(t2_timer);
    set_ifr(VIA_IF_T2);
  }
}

void mac_cuda_t::set_ifr(uint8_t bits) {
  ifr |= bits;
  update_irq();
}

/* IFR[7] = any enabled flag, Grand Central's VIA interrupt (18) */
void mac_cuda_t::update_irq() {
  const bool irq = (ifr & ier & 0x7fu) != 0;
  ifr = static_cast<uint8_t>((irq ? 0x80u : 0u) | (ifr & 0x7fu));
  board->gc_irq(1u << 0x12, irq);
}

void mac_cuda_t::schedule_sr_int(uint64_t delay_ns) {
  if(sr_timer.active) {
    board->cancel_timer(sr_timer);
  }
  board->add_oneshot(sr_timer, delay_ns, [this]() {
      set_ifr(VIA_IF_SR);
    });
}

uint8_t mac_cuda_t::read(int reg) {
  uint8_t v = 0;
  switch(reg & 0xf)
    {
    case 0x0: v = portb; break;
    case 0x1: case 0xf: v = porta; break;
    case 0x2: v = ddrb; break;
    case 0x3: v = ddra; break;
    case 0x4:
      ifr &= ~VIA_IF_T1;
      update_irq();
      v = static_cast<uint8_t>(counter_val(t1_counter, t1_start));
      break;
    case 0x5: v = static_cast<uint8_t>(counter_val(t1_counter, t1_start) >> 8); break;
    case 0x6: v = t1ll; break;
    case 0x7: v = t1lh; break;
    case 0x8:
      check_t2();
      ifr &= ~VIA_IF_T2;
      update_irq();
      v = static_cast<uint8_t>(counter_val(t2_counter, t2_start));
      break;
    case 0x9:
      check_t2();
      v = static_cast<uint8_t>(counter_val(t2_counter, t2_start) >> 8);
      break;
    case 0xa:
      v = sr;
      ifr &= ~VIA_IF_SR;
      update_irq();
      break;
    case 0xb: v = acr; break;
    case 0xc: v = pcr; break;
    case 0xd:
      check_t2();
      v = ifr;
      break;
    case 0xe: v = ier | 0x80u; break;
    default: break;
    }
  return v;
}

void mac_cuda_t::write(int reg, uint8_t v) {
  switch(reg & 0xf)
    {
    case 0x0:
      portb = static_cast<uint8_t>((portb & ~ddrb) | (v & ddrb));
      /* Cuda sees the handshake lines once they are outputs */
      if((ddrb & 0x38u) == 0x30u) {
	handshake(portb);
      }
      break;
    case 0x1: case 0xf: porta = v; break;
    case 0x2: ddrb = v; break;
    case 0x3: ddra = v; break;
    case 0x4: t1ll = v; break;
    case 0x5:
      if(t1_timer.active) {
	board->cancel_timer(t1_timer);
      }
      ifr &= ~VIA_IF_T1;
      update_irq();
      t1lh = v;
      t1_counter = static_cast<uint16_t>((t1lh << 8) | t1ll);
      activate_t1(board->now());
      break;
    case 0x6: t1ll = v; break;
    case 0x7:
      t1lh = v;
      ifr &= ~VIA_IF_T1;
      update_irq();
      break;
    case 0x8: t2ll = v; break;
    case 0x9:
      if(t2_timer.active) {
	board->cancel_timer(t2_timer);
      }
      ifr &= ~VIA_IF_T2;
      update_irq();
      t2_counter = static_cast<uint16_t>((v << 8) | t2ll);
      activate_t2(board->now());
      break;
    case 0xa:
      sr = v;
      ifr &= ~VIA_IF_SR;
      update_irq();
      break;
    case 0xb: acr = v & 0x5cu; break;
    case 0xc: pcr = v; break;
    case 0xd:
      ifr &= ~(v & 0x7fu);
      update_irq();
      break;
    case 0xe:
      if(v & 0x80u) {
	ier |= v & 0x7fu;
      }
      else {
	ier &= ~v;
      }
      update_irq();
      break;
    default:
      break;
    }
}

/* ---- Cuda ---- */
uint32_t mac_cuda_t::real_time() {
  return RTC_START + static_cast<uint32_t>(board->now() / NS_PER_SEC);
}

/* a TIP or BYTEACK edge */
void mac_cuda_t::handshake(uint8_t new_state) {
  const bool tip = (new_state & CUDA_TIP) != 0;
  const bool byteack = (new_state & CUDA_BYTEACK) != 0;
  if(tip == old_tip and byteack == old_byteack) {
    return;
  }
  old_tip = tip;
  old_byteack = byteack;
  if(tip) {
    if(byteack) {
      /* the end of a transaction: answer the packet received */
      portb |= CUDA_TREQ;
      treq = true;
      if(sync_state) {
	disable_async();
	sync_state = false;
      }
      if(in_count) {
	process_packet();
	board->add_oneshot(treq_timer, 13000, [this]() {
	    portb &= ~CUDA_TREQ;
	    treq = false;
	  });
      }
      in_count = 0;
    }
    else {
      /* sync */
      portb &= ~CUDA_TREQ;
      treq = false;
      in_count = 0;
      out_count = 0;
      sync_state = true;
    }
    schedule_sr_int(61000);
  }
  else if(acr & 0x10u) {
    /* a byte host -> Cuda */
    if(in_count < static_cast<int>(sizeof(in_buf))) {
      in_buf[in_count++] = sr;
      schedule_sr_int(71000);
    }
  }
  else {
    /* a byte Cuda -> host */
    out_byte();
    schedule_sr_int(88000);
  }
}

void mac_cuda_t::out_byte() {
  switch(out_handler)
    {
    case out_t::null:
      sr = 0;
      break;
    case out_t::pram:
      sr = pram[cur_pram_addr++ & 0xffu];
      break;
    case out_t::i2c:
      sr = i2c_receive(i2c_cur);
      break;
    case out_t::buf:
      if(out_pos < out_count) {
	sr = out_buf[out_pos++];
	if(not open_ended and out_pos >= out_count) {
	  portb |= CUDA_TREQ;   /* the last byte */
	  treq = true;
	}
      }
      else if(open_ended) {
	out_handler = next_out_handler;
	next_out_handler = out_t::null;
	out_byte();
      }
      else {
	out_count = 0;
	portb |= CUDA_TREQ;
	treq = true;
      }
      break;
    }
}

void mac_cuda_t::response_header(uint8_t type, uint8_t flag) {
  out_buf[0] = type;
  out_buf[1] = flag;
  out_buf[2] = in_buf[1];
  out_count = 3;
  out_pos = 0;
  out_handler = out_t::buf;
  next_out_handler = out_t::null;
  open_ended = false;
}

void mac_cuda_t::error_response(uint8_t err) {
  out_buf[0] = PKT_ERROR;
  out_buf[1] = err;
  out_buf[2] = in_buf[0];
  out_buf[3] = in_buf[1];
  out_count = 4;
  out_pos = 0;
  out_handler = out_t::buf;
  next_out_handler = out_t::null;
  open_ended = false;
}

void mac_cuda_t::disable_async() {
  autopoll_enabled = false;
  one_sec_mode = 0;
  one_sec_first_pkt = true;
  one_sec_missed = false;
}

void mac_cuda_t::process_packet() {
  if(in_count < 2) {
    error_response(ERR_BAD_SIZE);
    return;
  }
  switch(in_buf[0])
    {
    case PKT_ADB: {
      const uint8_t stat = adb_command(&in_buf[1], in_count - 1);
      response_header(PKT_ADB, stat | ADB_STAT_RESPONSE);
      for(int i = 0; i < adb_out_count; i++) {
	append(adb_out[i]);
      }
      break;
    }
    case PKT_PSEUDO:
      pseudo_command();
      break;
    default:
      error_response(ERR_BAD_PKT);
      break;
    }
}

static inline uint16_t be16(const uint8_t *p) {
  return static_cast<uint16_t>((p[0] << 8) | p[1]);
}

void mac_cuda_t::pseudo_command() {
  const uint8_t cmd = in_buf[1];
  switch(cmd)
    {
    case 0x00:   /* warm start */
      disable_async();
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x01:   /* start/stop autopoll */
      autopoll_enabled = in_buf[2] != 0;
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x02: {   /* read MCU memory: PRAM at 0x100, the ROM's version at 0xf00 */
      const uint16_t a = be16(&in_buf[2]);
      response_header(PKT_PSEUDO, 0);
      if(a >= 0x100 and a <= 0x1ff) {
	cur_pram_addr = a - 0x100u;
	next_out_handler = out_t::pram;
      }
      else if(a >= 0xf00) {
	append(0);
	append(0x00);
	append(0x19);
	append(0x00);
	append(0x02);
	append(0x00);
	append(0x29);
      }
      open_ended = true;
      break;
    }
    case 0x03: {   /* get real time */
      response_header(PKT_PSEUDO, 0);
      const uint32_t t = real_time() + time_offset;
      append(static_cast<uint8_t>(t >> 24));
      append(static_cast<uint8_t>(t >> 16));
      append(static_cast<uint8_t>(t >> 8));
      append(static_cast<uint8_t>(t));
      break;
    }
    case 0x07: {   /* read PRAM */
      const uint16_t a = be16(&in_buf[2]);
      if(a <= 0xff) {
	response_header(PKT_PSEUDO, 0);
	cur_pram_addr = a;
	next_out_handler = out_t::pram;
	open_ended = true;
      }
      else {
	error_response(ERR_BAD_PAR);
      }
      break;
    }
    case 0x08: {   /* write MCU memory: PRAM only */
      const uint16_t a = be16(&in_buf[2]);
      if(a >= 0x100 and a <= 0x1ff) {
	for(int i = 0; i < in_count - 4; i++) {
	  pram[(a - 0x100 + i) & 0xff] = in_buf[4 + i];
	}
      }
      response_header(PKT_PSEUDO, 0);
      break;
    }
    case 0x09: {   /* set real time */
      response_header(PKT_PSEUDO, 0);
      const uint32_t t = (static_cast<uint32_t>(in_buf[2]) << 24) | (in_buf[3] << 16) | (in_buf[4] << 8) | in_buf[5];
      time_offset = t - real_time();
      break;
    }
    case 0x0c: {   /* write PRAM */
      const uint16_t a = be16(&in_buf[2]);
      if(a <= 0xff) {
	for(int i = 0; i < in_count - 4; i++) {
	  pram[(a + i) & 0xff] = in_buf[4 + i];
	}
	response_header(PKT_PSEUDO, 0);
      }
      else {
	error_response(ERR_BAD_PAR);
      }
      break;
    }
    case 0x13:   /* file server flag */
      file_server = in_buf[2] != 0;
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x14:   /* set autopoll rate */
      poll_rate = in_buf[2];
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x16:   /* get autopoll rate */
      response_header(PKT_PSEUDO, 0);
      append(poll_rate);
      break;
    case 0x19:   /* set device bitmap */
      device_mask = be16(&in_buf[2]);
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x1a:   /* get device bitmap */
      response_header(PKT_PSEUDO, 0);
      append(static_cast<uint8_t>(device_mask >> 8));
      append(static_cast<uint8_t>(device_mask));
      break;
    case 0x1b:   /* one second interrupt mode */
      one_sec_mode = in_buf[2];
      one_sec_first_pkt = true;
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x21:   /* power messages */
      power_messages = in_buf[2] != 0;
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x24:   /* timer tickle */
      tickle = in_buf[2];
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x0a:   /* power down */
      response_header(PKT_PSEUDO, 0);
      board->power_off(false);
      break;
    case 0x11:   /* restart */
      response_header(PKT_PSEUDO, 0);
      board->power_off(true);
      break;
    case 0x0b:   /* set power-up time */
    case 0x23:   /* toggle wakeup */
    case 0x26:   /* output to PB0 */
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x0d:   /* monostable reset */
      mono_stable = in_buf[2] != 0;
      response_header(PKT_PSEUDO, 0);
      break;
    case 0x22:   /* I2C */
      response_header(PKT_PSEUDO, 0);
      i2c_simple(in_buf[2], &in_buf[3], in_count - 3);
      break;
    case 0x25:   /* combined format I2C */
      response_header(PKT_PSEUDO, 0);
      if(in_count >= 5) {
	i2c_comb(in_buf[2], in_buf[3], in_buf[4], &in_buf[5], in_count - 5);
      }
      break;
    default:
      fprintf(stderr, "MAC: Cuda pseudo command %02x not modeled\n", cmd);
      error_response(ERR_BAD_CMD);
      break;
    }
}

/* ---- the ADB bus (DingusPPC's AdbBus, AdbMouse, AdbKeyboard) ---- */
uint8_t mac_cuda_t::adb_command(const uint8_t *in, int n) {
  adb_out_count = 0;
  if(n == 0) {
    return 0;
  }
  const uint8_t c = in[0] & 0xfu;
  const uint8_t addr = in[0] >> 4;
  if(c == 0) {   /* SendReset */
    adb[0] = {false, 3, 1, 1, 1};
    adb[1] = {true, 2, 2, 1, 0};
    kbd_led = 7;
    kbd_events.clear();
    mouse_buttons = 0;
    mouse_changed = false;
  }
  else if((c & 0xcu) == 0x8u) {   /* Listen */
    for(adb_dev_t &d : adb) {
      if(d.addr == addr) {
	adb_listen(d, c & 3u, in + 1, n - 1);
      }
    }
  }
  else if((c & 0xcu) == 0xcu) {   /* Talk: the first to answer */
    for(adb_dev_t &d : adb) {
      if(d.addr == addr and adb_talk(d, c & 3u)) {
	return 0;
      }
    }
    return ADB_STAT_TIMEOUT;
  }
  else if(c != 1) {
    fprintf(stderr, "MAC: ADB command %02x not modeled\n", in[0]);
  }
  return 0;
}

bool mac_cuda_t::adb_talk(adb_dev_t &d, uint8_t reg) {
  switch(reg)
    {
    case 1:
      if(d.kbd) {
	return false;
      }
      adb_out[0] = 'a';
      adb_out[1] = 'p';
      adb_out[2] = 'p';
      adb_out[3] = 'l';
      adb_out[4] = 300 >> 8;
      adb_out[5] = 300 & 0xff;
      adb_out[6] = 1;   /* mouse */
      adb_out[7] = 3;   /* buttons */
      adb_out_count = 8;
      return true;
    case 2:
      if(not d.kbd) {
	return false;
      }
      adb_out[0] = 0xff;
      adb_out[1] = static_cast<uint8_t>(0xf8u | kbd_led);
      adb_out_count = 2;
      return true;
    case 3:
      /* the "random" address is the time's low nibble: always 0 here */
      adb_out[0] = static_cast<uint8_t>((board->now() & 0xfu) | (d.exc << 6) | (d.srq << 5));
      adb_out[1] = d.handler;
      adb_out_count = 2;
      return true;
    default:
      return d.kbd ? kbd_reg0(d) : mouse_reg0(d);
    }
}

/* ---- host input ---- */
void mac_cuda_t::mouse_pos(int &x, int &y) {
  const uint32_t a = 0x82c;   /* RawMouse */
  y = static_cast<int16_t>((board->peek8(a) << 8) | board->peek8(a + 1));
  x = static_cast<int16_t>((board->peek8(a + 2) << 8) | board->peek8(a + 3));
}

void mac_cuda_t::mouse_target(int x, int y) {
  if(mouse_rel) {
    if(mouse_hx >= 0) {
      mouse_dx += x - mouse_hx;
      mouse_dy += y - mouse_hy;
    }
    mouse_hx = x;
    mouse_hy = y;
    return;
  }
  mouse_tx = x;
  mouse_ty = y;
  mouse_steer = true;
}

bool mac_cuda_t::mouse_at_target() {
  int x, y;
  mouse_pos(x, y);
  return x == mouse_tx and y == mouse_ty;
}

void mac_cuda_t::mouse_button(bool down) {
  mouse_buttons = down ? 1 : 0;
  mouse_changed = true;
}

void mac_cuda_t::key_event(uint8_t code, bool up) {
  kbd_events.push_back(static_cast<uint8_t>((up ? 0x80u : 0u) | (code & 0x7fu)));
  if(kbd_events.size() == 1) {
    adb[1].srq = 1;
  }
}

/* AdbMouse::get_register_0.  The move is a third of the remaining distance
 * (at least one count, at most 6).  The guest's acceleration multiplies big
 * reports: half the distance, up to 16, overshot and made a live cursor
 * (kansas_arm --display) twitch around the pointer */
bool mac_cuda_t::mouse_reg0(const adb_dev_t &d) {
  int dx = 0, dy = 0;
  if(mouse_steer) {
    int x, y;
    mouse_pos(x, y);
    auto step = [](int dist) {
      if(dist == 0) {
	return 0;
      }
      int st = dist / 3;
      if(st == 0) {
	st = dist > 0 ? 1 : -1;
      }
      return std::max(-6, std::min(6, st));
    };
    dx = step(mouse_tx - x);
    dy = step(mouse_ty - y);
  }
  else if(mouse_rel) {
    /* at most 8 counts a report: small moves keep the guest's acceleration low */
    dx = std::max(-8, std::min(8, mouse_dx));
    dy = std::max(-8, std::min(8, mouse_dy));
    mouse_dx -= dx;
    mouse_dy -= dy;
  }
  if(not (dx or dy or mouse_changed)) {
    return false;
  }
  static const uint8_t buttons_to_bits[] = {0, 7, 7, 10, 10, 13, 13, 16, 16};
  static const uint8_t bits_to_bits[] = {0, 7, 7, 7, 7, 7, 7, 7, 10, 10, 10, 13, 13, 13, 16, 16, 16};
  int num_bits, total_bits;
  if(d.handler == 1) {
    num_bits = total_bits = 7;
  }
  else {
    num_bits = 10;
    total_bits = std::max(buttons_to_bits[3], bits_to_bits[num_bits]);
  }
  const uint8_t buttons = static_cast<uint8_t>(~mouse_buttons);
  memset(adb_out, 0, sizeof(adb_out));
  uint8_t *p = adb_out;
  for(int axis = 0; axis < 2; axis++) {
    int bits = num_bits;
    int32_t val = axis ? dx : dy;
    if(val < -(1 << (bits - 1))) {
      val = -(1 << (bits - 1));
    }
    else if(val >= (1 << (bits - 1))) {
      val = (1 << (bits - 1)) - 1;
    }
    int bits_remaining = total_bits;
    p = &adb_out[axis];
    int button = axis;
    bits = 7;
    while(bits_remaining > 0) {
      *p = static_cast<uint8_t>((val & ((1 << bits) - 1)) | (((buttons >> button) & 1) << bits) | (*p << (bits + 1)));
      val >>= bits;
      bits_remaining -= bits;
      p = (bits == 7) ? &adb_out[2] : p + 1;
      button += 2;
      bits = 3;
    }
  }
  mouse_changed = false;
  adb_out_count = static_cast<int>(p - adb_out);
  return true;
}

/* AdbKeyboard::get_register_0: two events, a missing one is 0xff */
bool mac_cuda_t::kbd_reg0(adb_dev_t &d) {
  if(kbd_events.empty()) {
    return false;
  }
  for(int i = 0; i < 2; i++) {
    if(kbd_events.empty()) {
      adb_out[i] = 0xff;
    }
    else {
      adb_out[i] = kbd_events.front();
      kbd_events.pop_front();
    }
  }
  adb_out_count = 2;
  if(kbd_events.empty()) {
    d.srq = 0;
  }
  return true;
}

void mac_cuda_t::adb_listen(adb_dev_t &d, uint8_t reg, const uint8_t *in, int n) {
  if(reg == 2 and d.kbd and n >= 2) {
    kbd_led = in[1] & 7u;
    return;
  }
  if(reg != 3 or n < 2) {
    return;
  }
  if((d.kbd and (in[1] == 1 or in[1] == 2)) or (not d.kbd and (in[1] == 1 or in[1] == 2 or in[1] == 4))) {
    d.handler = in[1];
    return;
  }
  if(d.kbd and in[1] == 3) {
    return;
  }
  if(in[1] == 0) {
    d.addr = in[0] & 0xfu;
    d.srq = (in[0] & 0x20u) ? 1 : 0;
  }
  else if(in[1] == 0xfe) {
    d.addr = in[0] & 0xfu;
  }
  else {
    fprintf(stderr, "MAC: ADB unknown handler id %02x\n", in[1]);
  }
}

/* ---- the I2C bus ---- */
bool mac_cuda_t::i2c_start(uint8_t dev) {
  if(dev == 0x28 or dev == 0x44) {
    i2c_pos = 0;
    return true;
  }
  fprintf(stderr, "MAC: Cuda I2C device %02x absent\n", dev);
  return false;
}

/* the first byte selects the register; Athens takes one data byte, the
 * SAA7187 a run */
bool mac_cuda_t::i2c_send(uint8_t dev, uint8_t v) {
  if(i2c_pos++ == 0) {
    i2c_reg = v;
    return true;
  }
  if(dev == 0x28) {
    if(i2c_pos == 2) {
      if(i2c_reg >= 8) {
	return false;
      }
      athens_regs[i2c_reg] = v;
    }
    return true;
  }
  if(i2c_reg < sizeof(saa_regs)) {
    saa_regs[i2c_reg] = v;
  }
  i2c_reg++;
  return true;
}

uint8_t mac_cuda_t::i2c_receive(uint8_t dev) {
  return (dev == 0x28) ? 0x41 : 0x00;
}

void mac_cuda_t::i2c_simple(uint8_t dev, const uint8_t *buf, int n) {
  const bool rd = dev & 1;
  dev >>= 1;
  if(not i2c_start(dev)) {
    error_response(ERR_I2C);
    return;
  }
  for(int i = 0; i < n; i++) {
    if(not i2c_send(dev, buf[i])) {
      error_response(ERR_I2C);
      return;
    }
  }
  if(rd) {
    i2c_cur = dev;
    out_handler = out_t::buf;
    next_out_handler = out_t::i2c;
    open_ended = true;
  }
}

void mac_cuda_t::i2c_comb(uint8_t dev, uint8_t sub, uint8_t dev1, const uint8_t *buf, int n) {
  (void)sub;   /* both devices ignore the subaddress */
  if((dev & 0xfe) != (dev1 & 0xfe)) {
    error_response(ERR_I2C);
    return;
  }
  dev >>= 1;
  if(not i2c_start(dev)) {
    error_response(ERR_I2C);
    return;
  }
  for(int i = 0; i < n; i++) {
    if(not i2c_send(dev, buf[i])) {
      error_response(ERR_I2C);
      return;
    }
  }
  if(dev1 & 1) {
    i2c_cur = dev;
    out_handler = out_t::buf;
    next_out_handler = out_t::i2c;
    open_ended = true;
  }
}

/* the 11ms host event poll: an autopoll packet (no ADB devices yet), else a
 * one second packet */
void mac_cuda_t::autopoll() {
  if(not old_tip) {
    return;
  }
  /* AdbBus::poll: the first device with a service request and data */
  uint8_t poll_command = 0;
  if(autopoll_enabled) {
    for(adb_dev_t &d : adb) {
      if(d.srq and (d.kbd ? kbd_reg0(d) : mouse_reg0(d))) {
	poll_command = static_cast<uint8_t>(0xcu | (d.addr << 4));
	break;
      }
    }
  }
  if(poll_command) {
    response_header(PKT_ADB, ADB_STAT_AUTOPOLL | ADB_STAT_RESPONSE);
    out_buf[2] = poll_command;
    for(int i = 0; i < adb_out_count; i++) {
      append(adb_out[i]);
    }
    portb &= ~CUDA_TREQ;
    treq = false;
    schedule_sr_int(30000);
    return;
  }
  if(one_sec_mode != 0) {
    const uint32_t t = real_time();
    if(not treq or treq_timer.active or sr_timer.active) {
      if(t != last_time) {
	one_sec_missed = true;
      }
      return;
    }
    if(t != last_time) {
      const bool full = one_sec_first_pkt or one_sec_missed or (last_time & 3) == 0 or one_sec_mode == 1;
      if(full) {
	response_header(PKT_PSEUDO, 0);
	out_buf[2] = 0x03;
	const uint32_t rt = t + time_offset;
	append(static_cast<uint8_t>(rt >> 24));
	append(static_cast<uint8_t>(rt >> 16));
	append(static_cast<uint8_t>(rt >> 8));
	append(static_cast<uint8_t>(rt));
      }
      else if(one_sec_mode == 2) {
	response_header(PKT_PSEUDO, 0);
	out_buf[2] = 0x03;
      }
      else {
	out_buf[0] = 3;   /* tick */
	out_count = 1;
	out_pos = 0;
	out_handler = out_t::buf;
	next_out_handler = out_t::null;
	open_ended = false;
      }
      one_sec_first_pkt = false;
      one_sec_missed = false;
      last_time = t;
      portb &= ~CUDA_TREQ;
      treq = false;
      schedule_sr_int(30000);
    }
  }
}
