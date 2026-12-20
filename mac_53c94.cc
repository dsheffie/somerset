/* Curio's 53C94 as a state machine: see mac_53c94.hh */
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include "mac_53c94.hh"

enum {
  CM_NOP = 0x00, CM_FLUSH_FIFO = 0x01, CM_RESET = 0x02, CM_RESET_BUS = 0x03,
  CI_XFER = 0x10, CI_COMPLETE = 0x11, CI_MSG_ACCEPT = 0x12, CI_PAD = 0x18,
  CI_SET_ATN = 0x1a, CI_RESET_ATN = 0x1b,
  CD_SELECT = 0x41, CD_SELECT_ATN = 0x42, CD_SELECT_ATN_STOP = 0x43,
  CD_ENABLE_SEL = 0x44, CD_DISABLE_SEL = 0x45, CD_SELECT_ATN3 = 0x46,
  CMD_DMA = 0x80,
  S_INT = 0x80, S_GROSS_ERROR = 0x40, S_PARITY = 0x20, S_TC0 = 0x10, S_TCC = 0x08,
  I_SCSI_RESET = 0x80, I_ILLEGAL = 0x40, I_DISCONNECT = 0x20, I_BUS = 0x10, I_FUNCTION = 0x08,
  C1_SRST_DIS = 0x40, C2_FE = 0x40,
  CHIP_ID = 12,
};

/* Curio clocks it at 25 MHz: NetBSD and AIX load select timeout 0x99 with
 * clock factor 5 for 250 ms (8192 x STO x CCF clocks) */
static const uint64_t CLK_NS = 40;
static const uint64_t BYTE_NS = 100;         /* Fast SCSI, 10 MB/s */
static const uint64_t BUS_RESET_NS = 25000;

/* ---- the target, as the chip sees it ---- */
void scsi_port_t::connected() {
  len = rd = 0;
  taken = ack_held = false;
  last_phase = PH_BUS_FREE;
}

/* the length of the message or CDB being sent (what is known of it so far) */
int scsi_port_t::need() const {
  static const int cdb_len[8] = {6, 10, 10, 6, 6, 12, 6, 6};
  if(len == 0) {
    return 1;
  }
  if(phase() == PH_COMMAND) {
    return cdb_len[buf[0] >> 5];
  }
  if(buf[0] == 1) {   /* extended */
    return (len < 2) ? 2 : std::min(2 + buf[1], static_cast<int>(sizeof(buf)));
  }
  return ((buf[0] >> 4) == 2) ? 2 : 1;
}

bool scsi_port_t::req() {
  for(;;) {
    const int p = phase();
    if(p != last_phase) {
      last_phase = p;
      len = rd = 0;
      taken = ack_held = false;
    }
    switch(p)
      {
      case PH_COMMAND:
	return not taken;
      case PH_MESSAGE_OUT:
	if(not taken) {
	  return true;
	}
	/* the target keeps asking for messages until ATN drops */
	if(bus->test_ctrl_lines(SCSI_CTRL_ATN)) {
	  len = rd = 0;
	  taken = false;
	  return true;
	}
	bus->target_next_step();
	break;
      case PH_DATA_IN:
	if(bus->target()->has_data()) {
	  return true;
	}
	bus->target_next_step();
	break;
      case PH_DATA_OUT:
	if(bus->target()->wants() > 0) {
	  return true;
	}
	bus->target_next_step();
	break;
      case PH_STATUS:
      case PH_MESSAGE_IN:
	return not ack_held;
      default:
	return false;
      }
    if(phase() == p) {
      return false;   /* the target is busy in this phase */
    }
  }
}

int scsi_port_t::avail() {
  if(not req()) {
    return 0;
  }
  switch(phase())
    {
    case PH_DATA_IN: return bus->target()->gives();
    case PH_DATA_OUT: return bus->target()->wants();
    case PH_COMMAND:
    case PH_MESSAGE_OUT: return need() - len;
    default: return 1;
    }
}

int scsi_port_t::take(uint8_t *dst, int n) {
  n = std::min(n, avail());
  if(n <= 0) {
    return 0;
  }
  const int p = phase();
  n = bus->target()->send_data(dst, n);
  if(p == PH_STATUS) {
    bus->target_next_step();
  }
  else if(p == PH_MESSAGE_IN) {
    ack_held = true;
  }
  return n;
}

int scsi_port_t::give(const uint8_t *src, int n) {
  n = std::min(n, avail());
  if(n <= 0) {
    return 0;
  }
  if(phase() == PH_DATA_OUT) {
    return bus->target()->rcv_data(src, n);
  }
  memcpy(buf + len, src, n);
  len += n;
  if(len == need()) {
    taken = true;
    rd = 0;
    bus->target_xfer_data();   /* (a CDB starts the command) */
  }
  return n;
}

int scsi_port_t::pull(uint8_t *dst, int n) {
  n = std::min(n, len - rd);
  memcpy(dst, buf + rd, n);
  rd += n;
  return n;
}

void scsi_port_t::atn(bool on) {
  if(on) {
    bus->assert_ctrl_line(my_id, SCSI_CTRL_ATN);
  }
  else {
    bus->release_ctrl_line(my_id, SCSI_CTRL_ATN);
  }
}

void scsi_port_t::ack() {
  if(ack_held) {
    ack_held = false;
    bus->target_next_step();   /* stays if the message has more bytes */
  }
}

/* ---- the chip ---- */
ncr53c94_t::ncr53c94_t(mac_board_t *b, scsi_bus_t *bus_obj, uint32_t irq_bit)
  : scsi_chip_t(b, 7), port(bus_obj, 7), irq_bit(irq_bit) {
  tcounter = static_cast<uint32_t>(CHIP_ID) << 16;
  bus_obj->register_device(7, this);
}

void ncr53c94_t::wait(uint64_t ns) {
  if(timer.active) {
    board->cancel_timer(timer);
  }
  board->add_oneshot(timer, ns, [this]() {
      step();
    });
}

/* something changed: look at it, unless a delay is already running */
void ncr53c94_t::kick() {
  if(not timer.active and state != IDLE) {
    wait(0);
  }
}

void ncr53c94_t::update_irq() {
  const bool n = istatus != 0;
  if(n != irq) {
    irq = n;
    bus->trace('I', scsi_id, n, istatus);
    bus->log_ev(board->now(), 'I', n, istatus);
    board->gc_irq(irq_bit, n);
  }
}

void ncr53c94_t::update_drq() {
  bool n = false;
  switch(dma_dir)
    {
    case DMA_NONE: break;
    case DMA_IN: n = n_fifo != 0; break;
    case DMA_OUT: n = not (status & S_TC0) and n_fifo < FIFO_SZ; break;
    }
  if(n != drq) {
    drq = n;
    if(drq_cb) {
      drq_cb(n);
    }
  }
}

uint8_t ncr53c94_t::live_phase() {
  return static_cast<uint8_t>(bus->test_ctrl_lines(SCSI_CTRL_MSG | SCSI_CTRL_CD | SCSI_CTRL_IO));
}

/* a command ends with an interrupt; it keeps the command register until the
 * host reads the interrupt status */
void ncr53c94_t::complete(uint8_t why) {
  state = IDLE;
  /* what the channel can still give or take goes first, so that what is left in
   * the FIFO does not depend on when the last byte moved (the RTL waits for it) */
  if(dma_dir == DMA_OUT) {
    fill_by_dma();
  }
  else if(dma_dir == DMA_IN) {
    drain_by_dma();
  }
  istatus |= why;
  dma_dir = DMA_NONE;
  if((config2 & C2_FE) and not latched) {
    phase_latch = live_phase();
    latched = true;
  }
  update_drq();
  update_irq();
}

void ncr53c94_t::disconnected() {
  if(timer.active) {
    board->cancel_timer(timer);
  }
  initiator = false;
  n_command = 0;
  bus->release_ctrl_lines(scsi_id);
  complete(I_DISCONNECT);
}

void ncr53c94_t::reset_chip() {
  if(timer.active) {
    board->cancel_timer(timer);
  }
  state = IDLE;
  initiator = false;
  n_command = 0;
  n_fifo = 0;
  fifo[0] = 0;
  tcounter = static_cast<uint32_t>(CHIP_ID) << 16;
  tcount = 0;
  clock_conv = 2;
  sel_timeout = 0;
  sync_period = 5;
  sync_offset = 0;
  set_seq(0);
  status = istatus = 0;
  config1 &= 7;
  config2 = config3 = config4 = 0;
  latched = false;
  dma_dir = DMA_NONE;
  bus->disconnect(scsi_id);
  update_drq();
  update_irq();
}

void ncr53c94_t::load_tcounter() {
  if(config2 & C2_FE) {
    tcounter = (tcount & 0xffffffu) ? (tcount & 0xffffffu) : (1u << 24);
  }
  else {
    tcounter = (tcount & 0xffffu) ? (tcount & 0xffffu) : (1u << 16);
  }
  status &= ~S_TC0;
}

void ncr53c94_t::count(int n) {
  if(dma_command) {
    tcounter -= n;
    if(tcounter == 0) {
      status |= S_TC0;
    }
  }
}

void ncr53c94_t::push(const uint8_t *src, int n) {
  memcpy(fifo + n_fifo, src, n);
  n_fifo += n;
}

void ncr53c94_t::pop(int n) {
  n_fifo -= n;
  memmove(fifo, fifo + n, n_fifo);
}

uint8_t ncr53c94_t::read(uint8_t reg) {
  uint8_t v = 0;
  switch(reg)
    {
    case 0: v = tcounter & 0xffu; break;
    case 1: v = (tcounter >> 8) & 0xffu; break;
    case 2:
      if(n_fifo) {
	v = fifo[0];
	pop(1);
	fill_by_dma();   /* (room again, in whatever state) */
	kick();
      }
      break;
    case 3: v = command[0]; break;
    case 4: v = (irq ? S_INT : 0) | status | (latched ? phase_latch : live_phase()); break;
    case 5:
      v = istatus;
      latched = false;
      if(irq) {
	status &= ~(S_GROSS_ERROR | S_PARITY | S_TCC);
	istatus = 0;
	seq = 0;
	update_irq();
	bus->log_ev(board->now(), 'R', reg, v);
	pop_command();
	return v;
      }
      break;
    case 6: v = seq; break;
    case 7: v = static_cast<uint8_t>((seq_held << 5) | n_fifo); break;
    case 8: v = config1; break;
    case 0xb: v = config2; break;
    case 0xc: v = config3; break;
    case 0xd: v = config4; break;
    case 0xe: v = (config2 & C2_FE) ? ((tcounter >> 16) & 0xffu) : 0; break;
    default:
      fprintf(stderr, "MAC: 53C94 read of register %d\n", reg);
      break;
    }
  bus->log_ev(board->now(), 'R', reg, v);
  return v;
}

void ncr53c94_t::write(uint8_t reg, uint8_t v) {
  bus->log_ev(board->now(), 'W', reg, v);
  switch(reg)
    {
    case 0: tcount = (tcount & ~0xffu) | v; break;
    case 1: tcount = (tcount & ~0xff00u) | (static_cast<uint32_t>(v) << 8); break;
    case 2:
      if(n_fifo == FIFO_SZ) {
	status |= S_GROSS_ERROR;
	break;
      }
      push(&v, 1);
      update_drq();
      kick();
      break;
    case 3: write_command(v); break;
    case 4: dest_id = v & 7; break;
    case 5: sel_timeout = v; break;
    case 6: sync_period = v & 0x1f; break;
    case 7: sync_offset = v & 0xf; break;
    case 8:
      if((v & 7) != scsi_id) {
	fprintf(stderr, "MAC: 53C94 bus ID %d is not modeled\n", v & 7);
      }
      config1 = v;
      break;
    case 9: clock_conv = v & 7; break;
    case 0xb: config2 = v; break;
    case 0xc: config3 = v; break;
    case 0xd: config4 = v; break;
    case 0xe: tcount = (tcount & 0xffffu) | (static_cast<uint32_t>(v) << 16); break;
    default:
      fprintf(stderr, "MAC: 53C94 write %02x to register %d\n", v, reg);
      break;
    }
}

bool ncr53c94_t::valid(uint8_t cmd) const {
  switch(cmd)
    {
    case CM_NOP: case CM_FLUSH_FIFO: case CM_RESET: case CM_RESET_BUS:
      return true;
    case CI_XFER: case CI_COMPLETE: case CI_MSG_ACCEPT: case CI_PAD:
    case CI_SET_ATN: case CI_RESET_ATN:
      return initiator;
    case CD_SELECT: case CD_SELECT_ATN: case CD_SELECT_ATN_STOP: case CD_SELECT_ATN3:
    case CD_ENABLE_SEL: case CD_DISABLE_SEL:
      return not initiator;
    default:
      return false;
    }
}

void ncr53c94_t::write_command(uint8_t cmd) {
  const uint8_t c = cmd & 0x7f;
  /* (the Network Server's Open Firmware sends a flush, never the NOP) */
  if(need_nop and c != CM_NOP and c != CM_FLUSH_FIFO and c != CM_RESET) {
    fprintf(stderr, "MAC: 53C94 command %02x ignored: no NOP since the chip reset\n", cmd);
    return;
  }
  if(c == CM_RESET or c == CM_RESET_BUS) {   /* at once */
    n_command = 0;
  }
  if(n_command == 2) {
    status |= S_GROSS_ERROR;
    return;
  }
  command[n_command++] = cmd;
  if(n_command == 1) {
    start_command();
  }
}

void ncr53c94_t::pop_command() {
  if(n_command) {
    n_command--;
    if(n_command) {
      command[0] = command[1];
      start_command();
    }
  }
}

void ncr53c94_t::start_command() {
  const uint8_t c = command[0] & 0x7f;
  bus->trace('K', scsi_id, command[0], 0);
  if(not valid(c)) {
    complete(I_ILLEGAL);
    return;
  }
  if(c == CM_NOP or c >= CI_XFER) {
    dma_command = (command[0] & CMD_DMA) != 0;
    if(dma_command) {
      load_tcounter();
    }
  }
  switch(c)
    {
    case CM_NOP:
      need_nop = false;
      fill_by_dma();   /* (a reloaded counter lets a running transfer take more) */
      kick();
      pop_command();
      break;
    case CM_FLUSH_FIFO:
      need_nop = false;
      n_fifo = 0;
      fifo[0] = 0;
      fill_by_dma();
      kick();   /* (a transfer that goes on takes more) */
      pop_command();
      break;
    case CM_RESET:
      reset_chip();
      need_nop = true;
      break;
    case CM_RESET_BUS:
      if(bus->test_ctrl_lines(SCSI_CTRL_BSY)) {
	bus->freeze_trace();
      }
      initiator = false;
      dma_dir = DMA_NONE;
      update_drq();
      state = BUS_RESET;
      bus->release_ctrl_lines(scsi_id);
      bus->assert_ctrl_line(scsi_id, SCSI_CTRL_RST);
      wait(BUS_RESET_NS);
      break;
    case CD_SELECT:
    case CD_SELECT_ATN:
    case CD_SELECT_ATN_STOP:
    case CD_SELECT_ATN3:
      set_seq(0);
      n_msg = (c == CD_SELECT) ? 0 : (c == CD_SELECT_ATN3) ? 3 : 1;
      dma_dir = dma_command ? DMA_OUT : DMA_NONE;
      /* the FIFO takes the message and CDB now: Drive Setup's SIM waits for
       * the channel to finish even when nothing answers the select */
      fill_by_dma();
      state = ARB_WAIT_FREE;
      wait(0);
      break;
    case CD_ENABLE_SEL:
      pop_command();
      break;
    case CD_DISABLE_SEL:
      complete(I_FUNCTION);
      break;
    case CI_XFER:
      (void)port.req();   /* (the target settles on a phase) */
      if(not initiator) {
	break;   /* ... or leaves: disconnected() has ended the command */
      }
      xfr_phase = port.phase();
      dma_dir = not dma_command ? DMA_NONE :
	(xfr_phase == PH_DATA_IN or xfr_phase == PH_STATUS or xfr_phase == PH_MESSAGE_IN) ? DMA_IN : DMA_OUT;
      xfer_moved = false;
      state = XFER;
      step();
      break;
    case CI_COMPLETE:
      dma_dir = dma_command ? DMA_IN : DMA_NONE;
      state = CPL_STATUS;
      step();
      break;
    case CI_MSG_ACCEPT:
      state = ACCEPT_WAIT;
      port.ack();
      /* (a bus free has ended the command in notify) */
      if(state == ACCEPT_WAIT) {
	step();
      }
      break;
    case CI_PAD:
      xfr_phase = port.phase();
      state = PAD;
      step();
      break;
    case CI_SET_ATN:
    case CI_RESET_ATN:
      port.atn(c == CI_SET_ATN);
      pop_command();
      break;
    }
}

/* ---- DMA ---- */
/* (DREQ rises before a byte moves: the channel's status shows it at command end) */
void ncr53c94_t::fill_by_dma() {
  update_drq();
  while(dma_dir == DMA_OUT and not (status & S_TC0) and n_fifo < FIFO_SZ and channel->dma_is_ready()) {
    const int before = n_fifo;
    channel->xfer_retry();
    if(n_fifo == before) {
      break;
    }
  }
  update_drq();
}

void ncr53c94_t::drain_by_dma() {
  update_drq();
  while(dma_dir == DMA_IN and n_fifo and channel->dma_is_ready()) {
    const int before = n_fifo;
    channel->xfer_retry();
    if(n_fifo == before) {
      break;
    }
  }
  update_drq();
}

int ncr53c94_t::xfer_to(uint8_t *buf, int len) {
  if(dma_dir != DMA_OUT or (status & S_TC0)) {
    return 0;
  }
  const int n = std::min({len, FIFO_SZ - n_fifo, static_cast<int>(tcounter)});
  if(n <= 0) {
    return 0;
  }
  push(buf, n);
  count(n);
  bus->log_ev(board->now(), 'U', n, tcounter);
  update_drq();
  kick();
  return n;
}

int ncr53c94_t::xfer_from(uint8_t *buf, int len) {
  if(dma_dir != DMA_IN) {
    return 0;
  }
  const int n = std::min(len, n_fifo);
  if(n <= 0) {
    return 0;
  }
  memcpy(buf, fifo, n);
  pop(n);
  bus->log_ev(board->now(), 'D', n, tcounter);
  update_drq();
  kick();
  return n;
}

/* ---- the bus ---- */
void ncr53c94_t::notify(int notif, int param) {
  if(notif == CONFIRM_SEL) {
    if(state == SEL_WAIT and param == dest_id) {
      initiator = true;
      port.connected();
      bus->release_ctrl_line(scsi_id, SCSI_CTRL_SEL);
      state = n_msg ? SEL_MSG : SEL_CDB;
      wait(0);
    }
    return;
  }
  if(param == PH_BUS_FREE and initiator) {
    disconnected();
  }
  else {
    if(state != SEL_WAIT and state != BUS_RESET and state != ARB and state != ARB_WON) {
      kick();
    }
  }
}

void ncr53c94_t::step() {
  switch(state)
    {
    case IDLE:
      break;
    case BUS_RESET:
      bus->release_ctrl_line(scsi_id, SCSI_CTRL_RST);
      if(config1 & C1_SRST_DIS) {
	state = IDLE;
	pop_command();
      }
      else {
	complete(I_SCSI_RESET);
      }
      break;
    case ARB_WAIT_FREE:
      if(bus->current_phase() == PH_BUS_FREE) {
	state = ARB;
	wait(BUS_FREE_DELAY + BUS_SETTLE_DELAY);
      }
      else {
	wait(BUS_FREE_DELAY);
      }
      break;
    case ARB:
      if(bus->begin_arbitration(scsi_id)) {
	state = ARB_WON;
	wait(ARB_DELAY + BUS_CLEAR_DELAY + BUS_SETTLE_DELAY);
      }
      else {
	state = ARB_WAIT_FREE;
	wait(BUS_FREE_DELAY);
      }
      break;
    case ARB_WON:   /* (there is no other initiator) */
      bus->end_arbitration(scsi_id);
      state = SEL_WAIT;
      wait(sel_timeout ? 8192ull * sel_timeout * (clock_conv ? clock_conv : 8) * CLK_NS : SEL_TIME_OUT);
      bus->begin_selection(scsi_id, dest_id, n_msg != 0);
      break;
    case SEL_WAIT:   /* nobody answered */
      bus->disconnect(scsi_id);
      n_command = 0;
      complete(I_DISCONNECT);
      break;
    case SEL_MSG:
      fill_by_dma();
      if(not port.req()) {
	break;
      }
      if(port.phase() != PH_MESSAGE_OUT) {
	complete(I_FUNCTION | I_BUS);
	break;
      }
      if(n_fifo == 0) {
	break;
      }
      if(n_msg == 1 and (command[0] & 0x7f) != CD_SELECT_ATN_STOP) {
	port.atn(false);
      }
      port.give(fifo, 1);
      pop(1);
      n_msg--;
      if(n_msg == 0) {
	if((command[0] & 0x7f) == CD_SELECT_ATN_STOP) {
	  set_seq(1);
	  complete(I_FUNCTION | I_BUS);
	  break;
	}
	set_seq(2);
	state = SEL_CDB;
      }
      wait(BYTE_NS);
      break;
    case SEL_CDB: {
      fill_by_dma();
      if(not port.req()) {
	break;
      }
      if(port.phase() != PH_COMMAND) {
	set_seq((n_fifo == 0 and (not dma_command or (status & S_TC0))) ? 4 : seq_held);
	complete(I_FUNCTION | I_BUS);
	break;
      }
      const int n = port.give(fifo, n_fifo);
      if(n) {
	set_seq(3);
	pop(n);
	wait(n * BYTE_NS);
      }
      break;
    }
    case XFER:
      step_xfer();
      break;
    case XFER_DRAIN:
      drain_by_dma();
      if(n_fifo == 0) {
	complete(I_BUS);
      }
      break;
    case PAD: {
      if(not port.req()) {
	break;
      }
      if(port.phase() != xfr_phase) {
	n_command = 0;
	complete(I_BUS);
	break;
      }
      uint8_t z[FIFO_SZ] = {0};
      const int lim = dma_command ? static_cast<int>(std::min(tcounter, static_cast<uint32_t>(FIFO_SZ))) : 1;
      const bool in = xfr_phase == PH_DATA_IN or xfr_phase == PH_STATUS or xfr_phase == PH_MESSAGE_IN;
      const int n = in ? port.take(z, lim) : port.give(z, lim);
      count(n);
      if(not dma_command or (status & S_TC0)) {
	state = PAD_END;
	step();
      }
      else {
	wait(n * BYTE_NS);
      }
      break;
    }
    case PAD_END:   /* (the target may have a whole CDB now) */
      if(not port.deciding()) {
	complete(I_FUNCTION);
      }
      break;
    case CPL_STATUS:
    case CPL_MSG: {
      drain_by_dma();   /* (it may have started with the FIFO full) */
      if(not port.req() or n_fifo == FIFO_SZ) {
	break;
      }
      if(port.phase() != ((state == CPL_STATUS) ? PH_STATUS : PH_MESSAGE_IN)) {
	n_command = 0;
	complete(I_BUS);
	break;
      }
      uint8_t b = 0;
      port.take(&b, 1);
      push(&b, 1);
      count(1);
      if(state == CPL_STATUS) {
	state = CPL_MSG;
	drain_by_dma();
	wait(BYTE_NS);
      }
      else {
	drain_by_dma();
	complete(I_FUNCTION);   /* ACK stays up until Message Accepted */
      }
      break;
    }
    case ACCEPT_WAIT:
      if(port.req()) {
	complete(I_BUS);
      }
      break;
    }
}

/* Transfer Information, a beat at a time */
void ncr53c94_t::step_xfer() {
  const bool in = xfr_phase == PH_DATA_IN or xfr_phase == PH_STATUS or xfr_phase == PH_MESSAGE_IN;
  if(dma_dir == DMA_OUT) {
    fill_by_dma();
  }
  else if(dma_dir == DMA_IN) {
    drain_by_dma();
  }
  if(not port.req()) {
    return;
  }
  if(port.phase() != xfr_phase) {
    /* what the FIFO still holds of an INPUT goes to memory first */
    state = XFER_DRAIN;
    if(dma_dir != DMA_IN or n_fifo == 0) {
      complete(I_BUS);
    }
    return;
  }
  const bool tc = (status & S_TC0) != 0;
  if(in) {
    if(dma_command ? tc : (n_fifo != 0 and xfer_moved)) {
      state = XFER_DRAIN;
      if(dma_dir != DMA_IN or n_fifo == 0) {
	complete(I_BUS);
      }
      return;
    }
    const int lim = dma_command ? static_cast<int>(std::min(tcounter, static_cast<uint32_t>(FIFO_SZ - n_fifo))) :
      std::min(1, FIFO_SZ - n_fifo);
    if(lim == 0) {
      return;
    }
    const bool msg = xfr_phase == PH_MESSAGE_IN;
    const int n = port.take(fifo + n_fifo, msg ? 1 : lim);
    n_fifo += n;
    count(n);
    xfer_moved = true;
    if(msg) {
      if(not dma_command or (status & S_TC0)) {
	drain_by_dma();
	complete(I_FUNCTION);   /* the last byte's ACK stays up */
	return;
      }
      port.ack();
    }
    wait(n * BYTE_NS);
    return;
  }
  if(n_fifo == 0) {
    if(dma_command ? tc : xfer_moved) {
      complete(I_BUS);
    }
    return;
  }
  int n = n_fifo;
  if(xfr_phase == PH_MESSAGE_OUT) {
    n = 1;
    if(n_fifo + (dma_command ? tcounter : 0) == 1) {
      port.atn(false);
    }
  }
  n = port.give(fifo, n);
  pop(n);
  xfer_moved = true;
  update_drq();
  wait(n * BYTE_NS);
}
