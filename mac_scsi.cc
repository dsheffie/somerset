/* mac_scsi.cc: DingusPPC's SCSI stack for ppc_iss --mac (see mac_scsi.hh).
 * Line for line a port of scsibus.cpp, scsiphysdevice.cpp, scsibusctrl.cpp,
 * mesh.cpp, sc53c94.cpp, scsicdrom*.cpp, scsiblockcmds.cpp,
 * scsicommoncmds.cpp, cdromdrive.cpp and blockstoragedevice.cpp: keep it that
 * way, the trace diff depends on the order of every timer and line change. */
#include <cstdlib>
#include <algorithm>
#include <chrono>
#include <cstring>
#include "mac_scsi.hh"

/* ---- ScsiBus ---- */
void scsi_bus_t::register_device(int id, scsi_phys_dev_t *d) {
  devices[id] = d;
  d->set_bus(this);
}

void scsi_bus_t::change_bus_phase(int init_id) {
  for(int i = 0; i < SCSI_MAX_DEVS; i++) {
    if(i == init_id) {
      continue;
    }
    if(devices[i] != nullptr) {
      devices[i]->notify(BUS_PHASE_CHANGE, cur_phase);
    }
  }
}

void scsi_bus_t::assert_ctrl_line(int id, uint16_t mask) {
  const uint16_t new_state = mask;
  dev_ctrl_lines[id] |= new_state;
  if(new_state == ctrl_lines) {
    return;
  }
  if(new_state & SCSI_CTRL_RST) {
    ctrl_lines |= SCSI_CTRL_RST;
    cur_phase = PH_RESET;
    change_bus_phase(id);
  }
}

void scsi_bus_t::release_ctrl_line(int id, uint16_t mask) {
  uint16_t new_state = 0;
  dev_ctrl_lines[id] &= ~mask;
  for(int i = 0; i < SCSI_MAX_DEVS; i++) {
    new_state |= dev_ctrl_lines[i];
  }
  if(ctrl_lines & SCSI_CTRL_RST) {
    if(not (new_state & SCSI_CTRL_RST)) {
      ctrl_lines = new_state;
      cur_phase = PH_BUS_FREE;
      change_bus_phase(id);
    }
  }
  else {
    ctrl_lines = new_state;
  }
}

uint16_t scsi_bus_t::test_ctrl_lines(uint16_t mask) {
  uint16_t new_state = 0;
  for(int i = 0; i < SCSI_MAX_DEVS; i++) {
    new_state |= dev_ctrl_lines[i];
  }
  return new_state & mask;
}

int scsi_bus_t::switch_phase(int id, int new_phase) {
  const int old_phase = cur_phase;
  switch(old_phase)
    {
    case PH_COMMAND: release_ctrl_line(id, SCSI_CTRL_CD); break;
    case PH_DATA_IN: release_ctrl_line(id, SCSI_CTRL_IO); break;
    case PH_STATUS: release_ctrl_line(id, SCSI_CTRL_CD | SCSI_CTRL_IO); break;
    case PH_MESSAGE_OUT: release_ctrl_line(id, SCSI_CTRL_CD | SCSI_CTRL_MSG); break;
    case PH_MESSAGE_IN: release_ctrl_line(id, SCSI_CTRL_CD | SCSI_CTRL_MSG | SCSI_CTRL_IO); break;
    default: break;
    }
  switch(new_phase)
    {
    case PH_COMMAND: assert_ctrl_line(id, SCSI_CTRL_CD); break;
    case PH_DATA_IN: assert_ctrl_line(id, SCSI_CTRL_IO); break;
    case PH_STATUS: assert_ctrl_line(id, SCSI_CTRL_CD | SCSI_CTRL_IO); break;
    case PH_MESSAGE_OUT: assert_ctrl_line(id, SCSI_CTRL_CD | SCSI_CTRL_MSG); break;
    case PH_MESSAGE_IN: assert_ctrl_line(id, SCSI_CTRL_CD | SCSI_CTRL_MSG | SCSI_CTRL_IO); break;
    default: break;
    }
  cur_phase = new_phase;
  trace('P', id, static_cast<uint8_t>(new_phase), static_cast<uint8_t>(old_phase));
  change_bus_phase(id);
  return old_phase;
}

bool scsi_bus_t::begin_arbitration(int id) {
  trace('A', id, static_cast<uint8_t>(cur_phase), 0);
  if(cur_phase == PH_BUS_FREE) {
    data_lines |= 1 << id;
    cur_phase = PH_ARBITRATION;
    change_bus_phase(id);
    return true;
  }
  return false;
}

bool scsi_bus_t::end_arbitration(int id) {
  int highest_id = -1;
  for(int i = 7; i >= 0; i--) {
    if(data_lines & (1 << i)) {
      highest_id = i;
      break;
    }
  }
  if(highest_id >= 0) {
    arb_winner_id = highest_id;
  }
  return highest_id == id;
}

/* SCSI_DBG: log each selection and each command a target takes */
static const bool g_scsi_dbg = getenv("SCSI_DBG") != nullptr;

bool scsi_bus_t::begin_selection(int init_id, int targ_id, bool atn) {
  if(cur_phase != PH_ARBITRATION or arb_winner_id != init_id) {
    return false;
  }
  if(g_scsi_dbg) {
    fprintf(stderr, "SCSI: bus %p select %d (%s)\n", static_cast<void *>(this), targ_id,
	    devices[targ_id] ? "present" : "absent");
  }
  assert_ctrl_line(init_id, SCSI_CTRL_SEL);
  data_lines = static_cast<uint8_t>((1 << init_id) | (1 << targ_id));
  if(atn) {
    assert_ctrl_line(init_id, SCSI_CTRL_ATN);
  }
  initiator_id = init_id;
  /* a select is answered only by confirm_selection: a target left over
   * from the last connection must not make end_selection succeed (a
   * Rhapsody disk wedged in STATUS took a new select that never timed out) */
  target_id = -1;
  trace('S', init_id, static_cast<uint8_t>(targ_id), 0);
  cur_phase = PH_SELECTION;
  change_bus_phase(init_id);
  return true;
}

void scsi_bus_t::confirm_selection(int targ_id) {
  target_id = targ_id;
  trace('C', targ_id, 0, 0);
  if(initiator_id >= 0) {
    devices[initiator_id]->notify(CONFIRM_SEL, targ_id);
  }
}

bool scsi_bus_t::pull_data(int id, uint8_t *dst, int size) {
  if(dst == nullptr or size == 0) {
    return false;
  }
  if(not devices[id]->send_data(dst, size)) {
    fprintf(stderr, "MAC: SCSI error while transferring T->I data\n");
    return false;
  }
  return true;
}

bool scsi_bus_t::push_data(int id, const uint8_t *src, int size) {
  if(devices[id] == nullptr) {
    return false;
  }
  if(not devices[id]->rcv_data(src, size)) {
    if(size) {
      fprintf(stderr, "MAC: SCSI error while transferring I->T data\n");
      return false;
    }
  }
  return true;
}

int scsi_bus_t::target_xfer_data() {
  return devices[target_id]->xfer_data();
}

void scsi_bus_t::target_next_step() {
  if(target_id < 0) {
    fprintf(stderr, "MAC: SCSI target_id is not set yet\n");
  }
  else {
    devices[target_id]->next_step();
  }
}

void scsi_bus_t::disconnect(int dev_id) {
  release_ctrl_lines(dev_id);
  if(not (ctrl_lines & SCSI_CTRL_BSY) and not (ctrl_lines & SCSI_CTRL_SEL)) {
    cur_phase = PH_BUS_FREE;
    trace('D', dev_id, PH_BUS_FREE, 0);
    change_bus_phase(dev_id);
  }
  else {
    trace('D', dev_id, static_cast<uint8_t>(cur_phase), 1);
  }
}

/* ---- ScsiPhysDevice ---- */
void scsi_phys_dev_t::notify(int notif, int param) {
  /* Not in DingusPPC: a SCSI bus reset takes every target off the bus and
   * ends its command (SCSI-2 6.2.2; MAME's nscsi_full_device resets to IDLE).
   * Without it a disk wedged in a data phase holds BSY forever and the
   * driver's bus-reset recovery cannot free it (Rhapsody DR2, Kansas FPGA) */
  if(notif == BUS_PHASE_CHANGE and param == PH_RESET) {
    if(bus_settle_timer.active) {
      board->cancel_timer(bus_settle_timer);
    }
    cur_phase = PH_BUS_FREE;
    bus->release_ctrl_lines(scsi_id);
    return;
  }
  if(notif != BUS_PHASE_CHANGE or param != PH_SELECTION) {
    return;
  }
  if(not (bus->get_data_lines() & (1 << scsi_id))) {
    return;
  }
  if(bus_settle_timer.active) {
    fprintf(stderr, "MAC: SCSI bus_settle_timer already active\n");
  }
  board->add_oneshot(bus_settle_timer, BUS_SETTLE_DELAY, [this]() {
      if(bus->test_ctrl_lines(SCSI_CTRL_BSY | SCSI_CTRL_IO)) {
	return;
      }
      bus->assert_ctrl_line(scsi_id, SCSI_CTRL_BSY);
      bus->confirm_selection(scsi_id);
      seq_steps = nullptr;
      initiator_id = bus->get_initiator_id();
      if(bus->test_ctrl_lines(SCSI_CTRL_ATN)) {
	last_selection_has_attention = true;
	switch_phase(PH_MESSAGE_OUT);
      }
      else {
	last_selection_has_attention = false;
	switch_phase(PH_COMMAND);
      }
    });
}

void scsi_phys_dev_t::switch_phase(int new_phase) {
  if(g_scsi_dbg) {
    fprintf(stderr, "SCSI: id %d phase %d -> %d\n", scsi_id, cur_phase, new_phase);
  }
  cur_phase = new_phase;
  bus->switch_phase(scsi_id, cur_phase);
  prepare_xfer();
}

bool scsi_phys_dev_t::allow_phase_change() {
  if(bus->test_ctrl_lines(SCSI_CTRL_ATN | SCSI_CTRL_ACK) == (SCSI_CTRL_ATN | SCSI_CTRL_ACK)) {
    fprintf(stderr, "MAC: SCSI reject message requested\n");
    abort();
  }
  if(data_size or bus->test_ctrl_lines(SCSI_CTRL_ACK)) {
    return false;
  }
  return true;
}

void scsi_phys_dev_t::next_step() {
  if(bus->current_phase() == PH_MESSAGE_IN and not allow_phase_change()) {
    return;
  }
  if(seq_steps and *seq_steps >= 0) {
    if(cur_phase == *seq_steps) {
      seq_steps++;
      if(*seq_steps >= 0) {
	switch_phase(*seq_steps);
	return;
      }
    }
  }
  switch(cur_phase)
    {
    case PH_DATA_OUT:
      if(data_size >= incoming_size) {
	if(post_xfer_action) {
	  post_xfer_action();
	}
	switch_phase(PH_STATUS);
      }
      break;
    case PH_DATA_IN:
      if(not has_data()) {
	switch_phase(PH_STATUS);
      }
      break;
    case PH_COMMAND:
      process_command();
      if(cur_phase != PH_COMMAND) {
	bus->assert_ctrl_line(scsi_id, SCSI_CTRL_REQ);
      }
      break;
    case PH_STATUS:
      bus->release_ctrl_line(scsi_id, SCSI_CTRL_REQ);
      data_size = 1;
      switch_phase(PH_MESSAGE_IN);
      break;
    case PH_MESSAGE_OUT:
      switch_phase(PH_COMMAND);
      break;
    case PH_MESSAGE_IN:
    case PH_BUS_FREE:
      bus->release_ctrl_lines(scsi_id);
      seq_steps = nullptr;
      switch_phase(PH_BUS_FREE);
      break;
    default:
      fprintf(stderr, "MAC: SCSI nothing to do for phase %d\n", cur_phase);
      break;
    }
}

void scsi_phys_dev_t::prepare_xfer() {
  cur_phase = bus->current_phase();
  switch(cur_phase)
    {
    case PH_COMMAND:
      data_ptr = cmd_buf;
      data_size = 0;
      break;
    case PH_STATUS:
      data_ptr = &status;
      data_size = 1;
      break;
    case PH_DATA_IN:
      data_ptr = buf_ptr;
      data_size = xfer_len;
      break;
    case PH_DATA_OUT:
      data_ptr = buf_ptr;
      incoming_size = xfer_len;
      data_size = 0;
      break;
    case PH_MESSAGE_OUT:
    case PH_MESSAGE_IN:
      data_ptr = msg_buf;
      break;
    default:
      break;
    }
}

static const int CMD_GROUP_LEN[8] = {6, 10, 10, -1, -1, 12, -2, -2};

int scsi_phys_dev_t::xfer_data() {
  cur_phase = bus->current_phase();
  switch(cur_phase)
    {
    case PH_MESSAGE_OUT:
      if(bus->pull_data(initiator_id, msg_buf, 1)) {
	if(not (msg_buf[0] & 0x80)) {   /* not IDENTIFY */
	  process_message();
	}
	if(g_scsi_dbg) {
	  fprintf(stderr, "SCSI: id %d msg out %02x %02x %02x %02x %02x\n", scsi_id,
		  msg_buf[0], msg_buf[1], msg_buf[2], msg_buf[3], msg_buf[4]);
	}
	if(last_selection_has_attention) {
	  last_selection_message = msg_buf[0];
	}
      }
      break;
    case PH_COMMAND:
      if(bus->pull_data(initiator_id, cmd_buf, 1)) {
	const int cmd_len = CMD_GROUP_LEN[cmd_buf[0] >> 5];
	if(cmd_len < 0) {
	  fprintf(stderr, "MAC: SCSI unsupported command %02x\n", cmd_buf[0]);
	  abort();
	}
	if(bus->pull_data(initiator_id, &cmd_buf[1], cmd_len - 1)) {
	  next_step();
	}
      }
      break;
    default:
      fprintf(stderr, "MAC: SCSI unhandled phase %d in xfer_data\n", cur_phase);
      abort();
    }
  return 0;
}

int scsi_phys_dev_t::send_data(uint8_t *dst, int count) {
  if(dst == nullptr or count == 0) {
    return 0;
  }
  int remainder = count;
  while(remainder) {
    if(data_size) {
      const int chunk = std::min(data_size, remainder);
      if(chunk) {
	memcpy(dst, data_ptr, chunk);
	dst += chunk;
	data_ptr += chunk;
	data_size -= chunk;
	remainder -= chunk;
      }
    }
    if(not data_size) {
      if(not read_more_data(&data_size, &data_ptr)) {
	break;
      }
    }
  }
  return count - remainder;
}

int scsi_phys_dev_t::rcv_data(const uint8_t *src, int count) {
  if(src == nullptr or count == 0) {
    return 0;
  }
  if(cur_phase == PH_DATA_OUT) {
    int remainder = count;
    while(remainder) {
      if(data_size < incoming_size) {
	const int chunk = std::min(incoming_size - data_size, remainder);
	if(chunk) {
	  memcpy(data_ptr, src, chunk);
	  src += chunk;
	  data_ptr += chunk;
	  data_size += chunk;
	  remainder -= chunk;
	}
      }
      if(data_size >= incoming_size) {
	if(not write_more_data(&incoming_size, &data_ptr)) {
	  break;
	}
	data_size = 0;
      }
    }
    return count - remainder;
  }
  memcpy(data_ptr, src, count);
  data_ptr += count;
  data_size += count;
  if(cur_phase == PH_COMMAND) {
    next_step();
  }
  return count;
}

void scsi_phys_dev_t::process_message() {
  static int sdtr_response_seq[4] = {PH_MESSAGE_OUT, PH_MESSAGE_IN, PH_COMMAND, -1};
  if(msg_buf[0] == 1) {   /* extended */
    if(not bus->pull_data(initiator_id, &msg_buf[1], 1) or
       not bus->pull_data(initiator_id, &msg_buf[2], msg_buf[1])) {
      fprintf(stderr, "MAC: SCSI incomplete message\n");
      abort();
    }
    if(msg_buf[2] == 1) {   /* SDTR */
      seq_steps = sdtr_response_seq;
      data_ptr = msg_buf;
      data_size = 5;
    }
    else {
      fprintf(stderr, "MAC: SCSI unsupported message %d\n", msg_buf[2]);
    }
  }
  else if((msg_buf[0] >> 4) == 2) {   /* two bytes */
    if(not bus->pull_data(initiator_id, &msg_buf[1], 1)) {
      fprintf(stderr, "MAC: SCSI incomplete message\n");
      abort();
    }
  }
}

/* ---- the CD-ROM ---- */
enum {
  ST_GOOD = 0, ST_CHECK_CONDITION = 2,
  SK_NO_SENSE = 0, SK_NOT_READY = 2, SK_ILLEGAL_REQ = 5, SK_UNIT_ATTENTION = 6,
  ERR_INVALID_CMD = 0x20, ERR_INVALID_CDB = 0x24, ERR_INVALID_LUN = 0x25,
  ERR_MEDIUM_CHANGED = 0x28, ERR_SAVING_NOT_SUPPORTED = 0x39, ERR_MEDIUM_NOT_PRESENT = 0x3a,
  ERR_REMOVAL_PREVENTED = 0x53,
  FMT_BAD_SUBPAGE = -1, FMT_BAD_CONTROL = -2, FMT_TOO_BIG = -3,
};

static void wr16be(uint8_t *p, uint32_t v) {
  p[0] = static_cast<uint8_t>(v >> 8);
  p[1] = static_cast<uint8_t>(v);
}
static void wr32be(uint8_t *p, uint32_t v) {
  wr16be(p, v >> 16);
  wr16be(p + 2, v);
}
static uint32_t rd16be(const uint8_t *p) {
  return (static_cast<uint32_t>(p[0]) << 8) | p[1];
}
static uint32_t rd32be(const uint8_t *p) {
  return (rd16be(p) << 16) | rd16be(p + 2);
}
static uint8_t hex_to_bcd(int v) {
  return static_cast<uint8_t>(((v / 10) << 4) | (v % 10));
}

scsi_disk_t::scsi_disk_t(mac_board_t *b, int id, bool hd)
  : scsi_phys_dev_t(b, id), hd(hd), BLOCK_SIZE(hd ? 512 : 2048), CACHE_BLOCKS(hd ? 256 : 31) {
  cache = new uint8_t[CACHE_BLOCKS * BLOCK_SIZE]();
}

scsi_disk_t::~scsi_disk_t() {
  if(img) {
    fclose(img);
  }
  delete [] cache;
}

bool scsi_disk_t::insert_image(const std::string &path) {
  img = fopen(path.c_str(), hd ? "r+b" : "rb");
  if(img == nullptr) {
    return false;
  }
  fseek(img, 0, SEEK_END);
  size_bytes = static_cast<uint64_t>(ftell(img));
  size_blocks = size_bytes / BLOCK_SIZE;
  cur_fpos = 0;
  remain_size = 0;
  if(hd) {
    return true;
  }
  /* raw (2352 byte) images are not modeled: DingusPPC detects them */
  tracks[0] = {1, 0x14, 0};
  num_tracks = 1;
  tracks[1] = {0xaa, 0x14, static_cast<uint32_t>(size_blocks + 1)};
  return true;
}

/* The image is read and written in the emulator's main loop, so host storage
 * that blocks stops every device while the guest's clock runs on (on the FPGA),
 * and the guest blames the SCSI bus: a full SD card cost days as a "SCSI
 * timeout".  Say so loudly, and never drop a failed transfer silently. */
static void check_image_io(const char *op, int id, uint64_t fpos, size_t want, size_t got,
			   std::chrono::steady_clock::time_point start) {
  static const int64_t SLOW_IO_MS = 250;
  static uint64_t n_slow = 0;
  static int64_t worst_ms = 0;
  const int64_t ms = std::chrono::duration_cast<std::chrono::milliseconds>(
    std::chrono::steady_clock::now() - start).count();
  if(ms >= SLOW_IO_MS) {
    n_slow++;
    worst_ms = std::max(worst_ms, ms);
    fprintf(stderr, "\n*** SLOW HOST I/O: SCSI id %d %s of %zu bytes at 0x%llx took %lld ms;"
	    " all devices were stopped (%llu so far, worst %lld ms) ***\n",
	    id, op, want, static_cast<unsigned long long>(fpos), static_cast<long long>(ms),
	    static_cast<unsigned long long>(n_slow), static_cast<long long>(worst_ms));
  }
  if(got != want) {
    fprintf(stderr, "\n*** HOST I/O FAILED: SCSI id %d %s at 0x%llx moved %zu of %zu bytes ***\n",
	    id, op, static_cast<unsigned long long>(fpos), got, want);
  }
}

void scsi_disk_t::fill_cache(int nblocks) {
  const uint32_t read_size = nblocks * BLOCK_SIZE;
  const auto start = std::chrono::steady_clock::now();
  const bool ok = fseek(img, static_cast<long>(cur_fpos), SEEK_SET) == 0;
  const size_t n = ok ? fread(cache, 1, read_size, img) : 0;
  check_image_io("read", scsi_id, cur_fpos, read_size, n, start);
  cur_fpos += read_size;
}

int scsi_disk_t::read_begin(int nblocks) {
  const uint32_t xfer = CACHE_BLOCKS * BLOCK_SIZE;
  uint32_t read_size = nblocks * BLOCK_SIZE;
  if(read_size > xfer) {
    remain_size = read_size - xfer;
    read_size = xfer;
  }
  else {
    remain_size = 0;
  }
  fill_cache(read_size / BLOCK_SIZE);
  return read_size;
}

int scsi_disk_t::read_more() {
  if(not remain_size) {
    return 0;
  }
  uint32_t read_size = CACHE_BLOCKS * BLOCK_SIZE;
  if(remain_size > read_size) {
    remain_size -= read_size;
  }
  else {
    read_size = remain_size;
    remain_size = 0;
  }
  fill_cache(read_size / BLOCK_SIZE);
  return read_size;
}

bool scsi_disk_t::read_more_data(int *dsize, uint8_t **dptr) {
  if(remain_size) {
    *dsize = read_more();
    *dptr = cache;
    return true;
  }
  return false;
}

/* BlockStorageDevice::write_begin / write_more / write_cache: the data-out
 * phase fills the cache, which goes to the image a cache load at a time */
int scsi_disk_t::write_begin(int nblocks) {
  const uint32_t xfer = CACHE_BLOCKS * BLOCK_SIZE;
  write_size = nblocks * BLOCK_SIZE;
  if(write_size > xfer) {
    remain_size = write_size - xfer;
    write_size = xfer;
  }
  else {
    remain_size = 0;
  }
  return write_size;
}

int scsi_disk_t::write_more() {
  write_cache();
  write_size = CACHE_BLOCKS * BLOCK_SIZE;
  if(remain_size > write_size) {
    remain_size -= write_size;
  }
  else {
    write_size = remain_size;
    remain_size = 0;
  }
  return write_size;
}

void scsi_disk_t::write_cache() {
  if(write_size) {
    const auto start = std::chrono::steady_clock::now();
    const bool ok = fseek(img, static_cast<long>(cur_fpos), SEEK_SET) == 0;
    const size_t n = ok ? fwrite(cache, 1, write_size, img) : 0;
    check_image_io("write", scsi_id, cur_fpos, write_size, n, start);
    cur_fpos += write_size;
    write_size = 0;
  }
}

bool scsi_disk_t::write_more_data(int *dsize, uint8_t **dptr) {
  if(hd and remain_size) {
    *dsize = write_more();
    *dptr = cache;
    return true;
  }
  return false;
}

/* ScsiCdrom::process_command */
void scsi_disk_t::process_command() {
  if(bus->log) {
    fprintf(bus->log, "%llu X %d", static_cast<unsigned long long>(board->now()), scsi_id);
    for(int i = 0; i < 10; i++) {
      fprintf(bus->log, " %02x", cmd_buf[i]);
    }
    fprintf(bus->log, "\n");
  }
  if(g_scsi_dbg) {
    fprintf(stderr, "SCSI: id %d cmd", scsi_id);
    for(int i = 0; i < 10; i++) {
      fprintf(stderr, " %02x", cmd_buf[i]);
    }
    fprintf(stderr, "\n");
  }
  if(verify_cdb() < 0) {
    switch_phase(PH_STATUS);
    return;
  }
  set_status(ST_GOOD);
  msg_buf[0] = 0;   /* COMMAND_COMPLETE */
  buf_ptr = data_buf;
  if(hd) {   /* ScsiHardDisk::process_command */
    switch(cmd_buf[0])
      {
      case 0x04:   /* FORMAT_UNIT */
	format_unit();
	return;
      case 0x15: {   /* MODE_SELECT_6 */
	const uint8_t param_len = cmd_buf[4];
	if(not param_len) {
	  switch_phase(PH_STATUS);
	  return;
	}
	xfer_len = param_len;
	memset(data_buf, 0xdd, BLOCK_SIZE);
	post_xfer_action = []() {};
	switch_phase(PH_DATA_OUT);
	return;
      }
      case 0x3c:   /* READ_BUFFER */
	switch_phase(read_buffer());
	return;
      default:
	block_cmds();
	return;
      }
  }
  if(cmd_buf[0] == 0x15) {   /* MODE_SELECT_6 */
    const uint8_t param_len = cmd_buf[4];
    if(not param_len) {
      return;
    }
    xfer_len = param_len;
    memset(data_buf, 0, 512);
    post_xfer_action = [this]() {
      fprintf(stderr, "MAC: CD-ROM mode select: received mode parameter list\n");
      /* a block descriptor (AIX sets 512-byte blocks): its block length; the
       * cache keeps its byte size */
      if(not hd and data_buf[3] >= 8) {
	const uint32_t len = (static_cast<uint32_t>(data_buf[9]) << 16) | (data_buf[10] << 8) | data_buf[11];
	if(len == 512 or len == 2048) {
	  CACHE_BLOCKS = CACHE_BLOCKS * BLOCK_SIZE / len;
	  BLOCK_SIZE = len;
	  size_blocks = size_bytes / BLOCK_SIZE;
	}
      }
    };
    switch_phase(PH_DATA_OUT);
    return;
  }
  cdrom_cmds();
}

/* ScsiCdromCmds::process_command */
void scsi_disk_t::cdrom_cmds() {
  if(not ready_for_command()) {
    switch_phase(PH_STATUS);
    return;
  }
  buf_ptr = data_buf;
  int next_phase;
  switch(cmd_buf[0])
    {
    case 0x43:   /* READ_TOC */
      next_phase = read_toc();
      break;
    case 0xbb: {   /* SET_CD_SPEED */
      set_status(ST_GOOD);
      const uint16_t new_rd = static_cast<uint16_t>(rd16be(&cmd_buf[2]));
      cur_rd_speed = (new_rd == 0xffffu or new_rd > 706) ? 706 : new_rd;
      next_phase = PH_STATUS;
      break;
    }
    default:
      block_cmds();
      return;
    }
  switch_phase(next_phase);
}

/* ScsiBlockCmds::process_command */
void scsi_disk_t::block_cmds() {
  if(not ready_for_command()) {
    switch_phase(PH_STATUS);
    return;
  }
  buf_ptr = data_buf;
  int next_phase;
  switch(cmd_buf[0])
    {
    case 0x08: case 0x28: case 0xa8:
      next_phase = read();
      break;
    case 0x0a: case 0x2a: case 0xaa:
      if(not hd) {
	fprintf(stderr, "MAC: CD-ROM write\n");
	abort();
      }
      next_phase = write();
      break;
    case 0x1b:
      next_phase = hd ? PH_STATUS : start_stop_unit();   /* a disk ignores eject */
      break;
    case 0x1e:
      drive_locked = (cmd_buf[4] & 1) ? 1 : 0;
      eject_allowed = not (cmd_buf[4] & 1);
      next_phase = PH_STATUS;
      break;
    case 0x25:
      next_phase = read_capacity();
      break;
    default:
      common_cmds();
      return;
    }
  switch_phase(next_phase);
}

/* ScsiCommonCmds::process_command */
void scsi_disk_t::common_cmds() {
  int next_phase;
  switch(cmd_buf[0])
    {
    case 0x00: next_phase = test_unit_ready(); break;
    case 0x03: next_phase = request_sense(); break;
    case 0x12: next_phase = inquiry(); break;
    case 0x1a: case 0x5a: next_phase = mode_sense(); break;
    default:
      invalid_command();
      next_phase = PH_STATUS;
      break;
    }
  switch_phase(next_phase);
}

int scsi_disk_t::verify_cdb() {
  const int cdb_len = CMD_GROUP_LEN[cmd_buf[0] >> 5];
  if(cdb_len < 0) {
    return 0;
  }
  if(cmd_buf[0] != 0x12 and cmd_buf[0] != 0x03) {
    if(last_selection_has_attention and (last_selection_message & 0x80)) {
      const uint8_t lun = last_selection_message & 7;
      if(lun != 0) {
	invalid_lun();
	set_status(ST_CHECK_CONDITION);
	return -1;
      }
    }
    else if(cmd_buf[1] >> 5) {
      fprintf(stderr, "MAC: CD-ROM non-zero LUN in CDB\n");
    }
  }
  if(cmd_buf[cdb_len - 1] & 3) {
    invalid_cdb();
    return -1;
  }
  return 0;
}

bool scsi_disk_t::ready_for_command(bool force_check) {
  if(not force_check) {
    switch(cmd_buf[0])
      {
      case 0x12: case 0x03: case 0x00: case 0x1a: case 0x5a:
	return true;
      default:
	break;
      }
  }
  if(not medium_present()) {
    sense_key = SK_NOT_READY;
    asc = ERR_MEDIUM_NOT_PRESENT;
    ascq = 0;
    set_status(ST_CHECK_CONDITION);
    return false;
  }
  return true;
}

/* ScsiCdromCmds::test_unit_ready */
int scsi_disk_t::test_unit_ready() {
  if(media_change_pending) {
    media_change_pending = false;
    sense_key = SK_UNIT_ATTENTION;
    asc = ERR_MEDIUM_CHANGED;
    ascq = 0;
    set_status(ST_CHECK_CONDITION);
    return PH_STATUS;
  }
  ready_for_command(true);
  return PH_STATUS;
}

int scsi_disk_t::inquiry() {
  const int alloc_len = get_xfer_len();
  const int resp_len = 36;
  if(not alloc_len) {
    return PH_STATUS;
  }
  bool is_invalid = false;
  if(cmd_buf[1] & 1) {
    set_field_pointer(1);
    set_bit_pointer(0);
    is_invalid = true;
  }
  if(cmd_buf[2]) {
    set_field_pointer(2);
    is_invalid = true;
  }
  if(is_invalid) {
    invalid_cdb();
    return PH_STATUS;
  }
  memset(data_buf, 0, resp_len);
  if(get_lun()) {
    data_buf[0] = (3 << 5) | 0x1f;
  }
  else {
    data_buf[0] = hd ? 0 : 5;   /* direct access or CD-ROM */
    data_buf[1] = hd ? 0 : 0x80;   /* removable */
    data_buf[2] = 2;
    data_buf[3] = 2;
    data_buf[4] = 31;
    data_buf[7] = 1 << 4;   /* synchronous transfers */
    memcpy(&data_buf[8], hd ? "QUANTUM " : "SONY    ", 8);
    memcpy(&data_buf[16], hd ? "Emulated Disk   " : "CD-ROM CDU-8003A", 16);
    memcpy(&data_buf[32], hd ? "di01" : "1.9a", 4);
  }
  xfer_len = std::min(alloc_len, resp_len);
  return PH_DATA_IN;
}

int scsi_disk_t::request_sense() {
  const int alloc_len = get_xfer_len();
  const int resp_len = 18;
  if(not alloc_len) {
    return PH_STATUS;
  }
  memset(data_buf, 0, resp_len);
  data_buf[0] = 0x80 | 0x70;
  data_buf[7] = 10;
  if(get_lun()) {
    invalid_lun();
  }
  data_buf[2] = sense_key;
  data_buf[12] = asc;
  data_buf[13] = ascq;
  if(sense_key == SK_ILLEGAL_REQ and field_ptr_valid) {
    data_buf[15] = is_cdb_err ? 0xc0 : 0x80;
    wr16be(&data_buf[16], field_ptr);
    if(bit_ptr_valid) {
      data_buf[15] |= (bit_ptr & 7) | 8;
    }
  }
  reset_sense();
  xfer_len = std::min(alloc_len, resp_len);
  return PH_DATA_IN;
}

/* the mode page getters, in DingusPPC's (std::map) page order */
static const uint8_t MODE_PAGES[] = {0x01, 0x0e, 0x2a, 0x30, 0x31};
static const uint8_t HD_MODE_PAGES[] = {0x01, 0x03, 0x04, 0x30};

int scsi_disk_t::get_page(uint8_t page, uint8_t ctrl, uint8_t subpage, uint8_t *out, int avail) {
  if(subpage and subpage != 0xffu) {
    return FMT_BAD_SUBPAGE;
  }
  if(ctrl == 3) {
    return FMT_BAD_CONTROL;
  }
  int sz;
  switch(page)
    {
    case 0x01: sz = 6; break;
    case 0x03: case 0x04: sz = 22; break;
    case 0x0e: sz = 14; break;
    case 0x2a: sz = 28; break;
    case 0x30: sz = 22; break;
    default: sz = 6; break;
    }
  if(sz > avail) {
    return FMT_TOO_BIG;
  }
  memset(out, 0, sz);
  switch(page)
    {
    case 0x0e:
      out[0] = 1 << 2;
      wr16be(&out[4], 75);
      out[6] = 0x01;
      out[7] = 0xff;
      out[8] = 0x02;
      out[9] = 0xff;
      out[10] = 0x04;
      out[12] = 0x08;
      break;
    case 0x2a:
      out[0] = 0x03;   /* CD-R/CD-E read */
      out[4] = static_cast<uint8_t>((1 << 5) | 1 | (drive_locked << 1) | (1 << 3));
      wr16be(&out[6], 706);
      wr16be(&out[8], 2);
      wr16be(&out[10], (CACHE_BLOCKS * BLOCK_SIZE) / 1024);
      wr16be(&out[12], cur_rd_speed);
      break;
    case 0x03:   /* format parameters: Empire 540/1080S defaults */
      wr16be(&out[0], 6);
      wr16be(&out[2], 1);
      wr16be(&out[8], 64);
      wr16be(&out[10], BLOCK_SIZE);
      wr16be(&out[12], 1);
      wr16be(&out[14], 19);
      wr16be(&out[16], 25);
      out[18] = 0x80;
      break;
    case 0x04: {   /* rigid disk geometry: 64 sectors, 4 heads */
      const uint64_t ncyl = size_blocks / 64 / 4;
      out[0] = static_cast<uint8_t>(ncyl >> 16);
      wr16be(&out[1], static_cast<uint32_t>(ncyl));
      out[3] = 4;
      break;
    }
    case 0x30:
      memcpy(out, "APPLE COMPUTER, INC   ", 22);
      break;
    case 0x31:
      fprintf(stderr, "MAC: CD-ROM mode page 0x31 requested\n");
      out[0] = '.';
      out[1] = 'A';
      out[2] = 'p';
      out[3] = 'p';
      break;
    default:
      break;
    }
  return sz;
}

int scsi_disk_t::get_one_page(uint8_t ctrl, uint8_t page, uint8_t subpage, uint8_t *out, int avail) {
  const int len = get_page(page, ctrl, subpage, &out[2], avail - 2);
  if(len < 0) {
    if(len == FMT_TOO_BIG) {
      fprintf(stderr, "MAC: CD-ROM mode page buffer too small\n");
      abort();
    }
    if(len == FMT_BAD_CONTROL) {
      set_field_pointer(2);
      set_bit_pointer(7);
    }
    else {
      set_field_pointer(3);
    }
    invalid_cdb();
    return len;
  }
  out[0] = page;
  out[1] = static_cast<uint8_t>(len);
  return len + 2;
}

int scsi_disk_t::mode_sense() {
  const uint8_t page_ctrl = cmd_buf[2] >> 6;
  if(page_ctrl == 3) {
    set_field_pointer(2);
    set_bit_pointer(7);
    illegal_request(ERR_SAVING_NOT_SUPPORTED, 0);
    return PH_STATUS;
  }
  uint8_t page_code = cmd_buf[2] & 0x3f;
  const uint8_t subpage_code = cmd_buf[3];
  const bool is_long = cmd_buf[0] == 0x5a;
  const int alloc_len = get_xfer_len();
  int resp_len = 0;
  const int resp_max_len = is_long ? 65536 : 256;
  uint8_t *out = data_buf;
  if(is_long) {
    wr16be(out, 0);
    out[2] = hd ? 0 : 1;   /* medium type */
    out[3] = 0;
    resp_len = 8;
    out += 8;
    wr16be(&out[-2], 0);
  }
  else {
    out[0] = 0;
    out[1] = hd ? 0 : 1;
    out[2] = 0;
    resp_len = 4;
    out += 4;
    out[-1] = 0;
  }
  if(not (cmd_buf[1] & 8)) {
    const uint32_t nblocks = static_cast<uint32_t>(std::min(size_blocks, static_cast<uint64_t>(0xffffffffu)));
    wr32be(&out[0], nblocks);
    wr32be(&out[4], BLOCK_SIZE & 0xffffffu);   /* density code 0 */
    if(is_long) {
      wr16be(&out[-2], 8);
    }
    else {
      out[-1] = 8;
    }
    out += 8;
    resp_len += 8;
  }
  const uint8_t *pages_b = hd ? std::begin(HD_MODE_PAGES) : std::begin(MODE_PAGES);
  const uint8_t *pages_e = hd ? std::end(HD_MODE_PAGES) : std::end(MODE_PAGES);
  if(page_code == 0x3f) {
    for(const uint8_t *pp = pages_b; pp != pages_e; pp++) {
      const uint8_t p = *pp;
      const int page_len = get_one_page(page_ctrl, p, 0, out, resp_max_len - resp_len);
      if(page_len < 0) {
	return PH_STATUS;
      }
      out += page_len;
      resp_len += page_len;
    }
  }
  if(page_code != 0x3f) {
    if(std::find(pages_b, pages_e, page_code) != pages_e) {
      const int page_len = get_one_page(page_ctrl, page_code, subpage_code, out, resp_max_len - resp_len);
      if(page_len < 0) {
	return PH_STATUS;
      }
      resp_len += page_len;
    }
    else {
      fprintf(stderr, "MAC: CD-ROM MODE_SENSE page %02x not supported\n", page_code);
      set_field_pointer(2);
      set_bit_pointer(5);
      invalid_cdb();
      return PH_STATUS;
    }
  }
  if(is_long) {
    wr16be(&data_buf[0], resp_len - 2);
  }
  else {
    data_buf[0] = static_cast<uint8_t>(resp_len - 1);
  }
  xfer_len = std::min(alloc_len, resp_len);
  return PH_DATA_IN;
}

int scsi_disk_t::read_toc() {
  const int alloc_len = get_xfer_len();
  const bool is_msf = (cmd_buf[1] & 2) != 0;
  bool is_alt_fmt = false;
  int resp_len = 0;
  if(not alloc_len) {
    return PH_STATUS;
  }
  uint8_t format = cmd_buf[2] & 7;
  if(not format) {
    format = cmd_buf[9] >> 6;
    is_alt_fmt = true;
  }
  uint8_t *out = data_buf;
  switch(format)
    {
    case 0: {
      int start_track = cmd_buf[6];
      int tot_tracks;
      if(not start_track) {
	start_track = 1;
	tot_tracks = num_tracks + 1;
      }
      else if(start_track == 0xaa) {
	start_track = num_tracks + 1;
	tot_tracks = 1;
      }
      else if(start_track <= num_tracks) {
	tot_tracks = (num_tracks - start_track) + 2;
      }
      else {
	set_field_pointer(6);
	invalid_cdb();
	return PH_STATUS;
      }
      wr16be(out, tot_tracks * 8 + 2);
      out[2] = 1;
      out[3] = static_cast<uint8_t>(num_tracks);
      out += 4;
      resp_len = 4;
      for(int tx = 0; tx < tot_tracks; tx++, out += 8, resp_len += 8) {
	if(resp_len >= alloc_len) {
	  break;
	}
	const track_t &td = tracks[start_track + tx - 1];
	out[0] = 0;
	out[1] = td.adr_ctrl;
	out[2] = td.trk_num;
	out[3] = 0;
	if(is_msf) {
	  const int lba = td.start_lba + 150;
	  out[4] = 0;
	  out[5] = hex_to_bcd(lba / 4500);
	  out[6] = hex_to_bcd((lba / 75) % 60);
	  out[7] = hex_to_bcd(lba % 75);
	}
	else {
	  wr32be(&out[4], td.start_lba);
	}
      }
      break;
    }
    case 1:
      resp_len = 12;
      memset(out, 0, resp_len);
      out[1] = 10;
      out[2] = 1;
      out[3] = 1;
      out[5] = tracks[0].adr_ctrl;
      out[6] = 1;
      if(is_msf) {
	const int lba = tracks[0].start_lba + 150;
	out[9] = hex_to_bcd(lba / 4500);
	out[10] = hex_to_bcd((lba / 75) % 60);
	out[11] = hex_to_bcd(lba % 75);
      }
      break;
    case 2: {   /* raw TOC: one session, four 11-byte descriptors */
      uint8_t session_num = cmd_buf[6];
      if(not session_num) {
	session_num = 1;
      }
      if(session_num > 1) {
	set_field_pointer(6);
	invalid_cdb();
	return PH_STATUS;
      }
      auto put_msf = [](uint8_t *p, int lba) {
	p[0] = hex_to_bcd(lba / 4500);
	p[1] = hex_to_bcd((lba / 75) % 60);
	p[2] = hex_to_bcd(lba % 75);
      };
      resp_len = 48;
      memset(out, 0, resp_len);
      out[1] = static_cast<uint8_t>(resp_len - 2);
      out[2] = 1;
      out[3] = 1;
      out += 4;
      out[0] = session_num;   /* A0: the first track */
      out[1] = tracks[0].adr_ctrl;
      out[3] = 0xa0;
      out[8] = 1;
      out += 11;
      out[0] = session_num;   /* A1: the last track */
      out[1] = tracks[0].adr_ctrl;
      out[3] = 0xa1;
      out[8] = 1;
      out += 11;
      out[0] = session_num;   /* A2: the lead-out */
      out[1] = tracks[0].adr_ctrl;
      out[3] = 0xa2;
      if(is_msf) {
	out[7] = 0;
	put_msf(&out[8], tracks[1].start_lba + 150);
      }
      else {
	wr32be(&out[7], tracks[1].start_lba);
      }
      out += 11;
      out[0] = session_num;   /* the data track */
      out[1] = tracks[0].adr_ctrl;
      out[3] = 1;
      if(is_msf) {
	out[7] = 0;
	put_msf(&out[8], tracks[0].start_lba + 150);
      }
      break;
    }
    default:
      fprintf(stderr, "MAC: CD-ROM READ_TOC format %d not modeled\n", format);
      set_field_pointer(is_alt_fmt ? 9 : 2);
      set_bit_pointer(is_alt_fmt ? 7 : 3);
      invalid_cdb();
      return PH_STATUS;
    }
  xfer_len = std::min(alloc_len, resp_len);
  return PH_DATA_IN;
}

int scsi_disk_t::read() {
  int nblocks = get_xfer_len();
  if(cmd_buf[0] == 0x08) {
    if(not nblocks) {
      nblocks = 256;
    }
  }
  else if(cmd_buf[1] & 1) {
    set_field_pointer(1);
    set_bit_pointer(0);
    invalid_cdb();
    return PH_STATUS;
  }
  if(not nblocks) {
    return PH_STATUS;
  }
  cur_fpos = static_cast<uint64_t>(get_lba()) * BLOCK_SIZE;
  xfer_len = read_begin(nblocks);
  buf_ptr = cache;
  return PH_DATA_IN;
}

/* ScsiBlockCmds::write */
int scsi_disk_t::write() {
  int nblocks = get_xfer_len();
  if(cmd_buf[0] == 0x0a) {
    if(not nblocks) {
      nblocks = 256;
    }
  }
  else if(cmd_buf[1] & 1) {
    set_field_pointer(1);
    set_bit_pointer(0);
    invalid_cdb();
    return PH_STATUS;
  }
  if(not nblocks) {
    return PH_STATUS;
  }
  cur_fpos = static_cast<uint64_t>(get_lba()) * BLOCK_SIZE;
  xfer_len = write_begin(nblocks);
  buf_ptr = cache;
  post_xfer_action = [this]() {
    write_cache();
  };
  return PH_DATA_OUT;
}

/* ScsiHardDisk::format: nothing to do, the status comes a second later */
int scsi_disk_t::format_unit() {
  fprintf(stderr, "MAC: SCSI disk format\n");
  if(cmd_buf[1] & 0x10) {
    fprintf(stderr, "MAC: SCSI disk format with a defect list\n");
    abort();
  }
  board->add_oneshot(phase_switch_timer, 1000000000ull, [this]() {
      switch_phase(PH_STATUS);
    });
  return PH_COMMAND;
}

/* ScsiHardDisk::read_buffer: mode 0 reports a 64K buffer */
int scsi_disk_t::read_buffer() {
  const uint32_t alloc_len = (cmd_buf[6] << 16) | (cmd_buf[7] << 8) | cmd_buf[8];
  if(cmd_buf[1] != 0) {
    fprintf(stderr, "MAC: SCSI disk READ_BUFFER mode %d\n", cmd_buf[1]);
    abort();
  }
  wr32be(&data_buf[0], 0x10000);
  xfer_len = std::min(alloc_len, static_cast<uint32_t>(sizeof(data_buf)));
  return PH_DATA_IN;
}

int scsi_disk_t::start_stop_unit() {
  if(not (cmd_buf[4] & 1) and (cmd_buf[4] & 2)) {
    if(drive_locked) {
      field_ptr_valid = false;
      bit_ptr_valid = false;
      illegal_request(ERR_REMOVAL_PREVENTED, 2, false);
    }
    else {
      fprintf(stderr, "MAC: CD-ROM eject\n");
      if(img) {
	fclose(img);
	img = nullptr;
      }
      size_bytes = size_blocks = cur_fpos = 0;
      remain_size = 0;
      num_tracks = 0;
      media_change_pending = false;
      memset(tracks, 0, sizeof(tracks));
    }
  }
  return PH_STATUS;
}

int scsi_disk_t::read_capacity() {
  const uint32_t lba = get_lba();
  if(cmd_buf[1] & 1) {
    set_field_pointer(1);
    set_bit_pointer(0);
    invalid_cdb();
    return PH_STATUS;
  }
  if(not (cmd_buf[8] & 1) and lba) {
    set_field_pointer(2);
    invalid_cdb();
    return PH_STATUS;
  }
  const uint32_t last_lba = static_cast<uint32_t>(std::min(size_blocks - 1, static_cast<uint64_t>(0xffffffffu)));
  wr32be(&data_buf[0], last_lba);
  wr32be(&data_buf[4], BLOCK_SIZE);
  xfer_len = 8;
  return PH_DATA_IN;
}

uint8_t scsi_disk_t::get_lun() {
  if(last_selection_has_attention and (last_selection_message & 0x80)) {
    return last_selection_message & 7;
  }
  return cmd_buf[1] >> 5;
}

uint32_t scsi_disk_t::get_xfer_len() {
  switch(CMD_GROUP_LEN[cmd_buf[0] >> 5])
    {
    case 6: return cmd_buf[4];
    case 10: return rd16be(&cmd_buf[7]);
    case 12: return rd32be(&cmd_buf[6]);
    default:
      fprintf(stderr, "MAC: CD-ROM get_xfer_len of command %02x\n", cmd_buf[0]);
      abort();
    }
}

uint32_t scsi_disk_t::get_lba() {
  switch(CMD_GROUP_LEN[cmd_buf[0] >> 5])
    {
    case 6: return ((cmd_buf[1] & 0x1fu) << 16) | rd16be(&cmd_buf[2]);
    case 10: case 12: return rd32be(&cmd_buf[2]);
    default:
      fprintf(stderr, "MAC: CD-ROM get_lba of command %02x\n", cmd_buf[0]);
      abort();
    }
}

void scsi_disk_t::reset_sense() {
  sense_key = SK_NO_SENSE;
  asc = 0;
  ascq = 0;
  field_ptr_valid = false;
  bit_ptr_valid = false;
}

void scsi_disk_t::invalid_lun() {
  sense_key = SK_ILLEGAL_REQ;
  asc = ERR_INVALID_LUN;
  ascq = 0;
  is_cdb_err = true;
  field_ptr_valid = true;
  field_ptr = 1;
  bit_ptr_valid = true;
  bit_ptr = 7;
}

void scsi_disk_t::invalid_cdb() {
  sense_key = SK_ILLEGAL_REQ;
  asc = ERR_INVALID_CDB;
  ascq = 0;
  is_cdb_err = true;
  set_status(ST_CHECK_CONDITION);
}

void scsi_disk_t::invalid_command() {
  fprintf(stderr, "MAC: CD-ROM unsupported command %02x\n", cmd_buf[0]);
  sense_key = SK_ILLEGAL_REQ;
  asc = ERR_INVALID_CMD;
  ascq = 0;
  is_cdb_err = true;
  field_ptr_valid = true;
  field_ptr = 0;
  set_status(ST_CHECK_CONDITION);
}

void scsi_disk_t::illegal_request(uint8_t a, uint8_t aq, bool is_cdb) {
  sense_key = SK_ILLEGAL_REQ;
  asc = a;
  ascq = aq;
  is_cdb_err = is_cdb;
  set_status(ST_CHECK_CONDITION);
}

/* ---- Sc53C94 ---- */
enum {
  CMD_NOP = 0x00, CMD_CLEAR_FIFO = 0x01, CMD_RESET_DEVICE = 0x02, CMD_RESET_BUS = 0x03,
  CMD_DMA_STOP = 0x04, CMD_XFER = 0x10, CMD_COMPLETE_STEPS = 0x11, CMD_MSG_ACCEPTED = 0x12,
  CMD_XFER_PAD_BYTES = 0x18, CMD_SET_ATN = 0x1a, CMD_RESET_ATN = 0x1b, CMD_SELECT_NO_ATN = 0x41,
  CMD_SELECT_WITH_ATN = 0x42, CMD_SELECT_WITH_ATN_AND_STOP = 0x43, CMD_ENA_SEL_RESEL = 0x44,
  CMD_OPCODE = 0x7f, CMD_ISDMA = 0x80,
  STAT_PHASE_MASK = 0x07, STAT_GCV = 0x08, STAT_TC = 0x10, STAT_PE = 0x20, STAT_GE = 0x40,
  STAT_INT = 0x80,
  INTSTAT_SRST = 0x80, INTSTAT_ICMD = 0x40, INTSTAT_DIS = 0x20, INTSTAT_SR = 0x10,
  INTSTAT_SO = 0x08,
  CFG1_DISR = 0x40, CFG2_ENF = 0x40,
};

/* both controllers' sequencer states (Sc53C94's numbering; MESH's lacks
 * SEND_MSG_EX, which does not matter as each only uses its own) */
enum {
  SQ_IDLE = 0, SQ_BUS_FREE, SQ_ARB_BEGIN, SQ_ARB_END, SQ_SEL_BEGIN, SQ_SEL_END,
  SQ_SEND_MSG, SQ_SEND_MSG_EX, SQ_SEND_CMD, SQ_CMD_COMPLETE, SQ_XFER_BEGIN, SQ_XFER_END,
  SQ_SEND_DATA, SQ_RCV_DATA, SQ_RCV_STATUS, SQ_RCV_MESSAGE,
};

sc53c94_t::sc53c94_t(mac_board_t *b, scsi_bus_t *bus_obj, uint32_t irq_bit)
  : scsi_chip_t(b, 7), irq_bit(irq_bit) {
  reset_device();
  bus_obj->register_device(7, this);
}

void sc53c94_t::reset_device() {
  xfer_count = static_cast<uint32_t>(chip_id) << 16;
  clk_factor = 2;
  sel_timeout = 0;
  is_initiator = true;
  cmd_fifo_pos = 0;
  data_fifo_pos = 0;
  data_fifo[0] = 0;
  sync_period = 5;
  sync_offset = 0;
  cur_step = 0;
  seq_step = 0;
  status53 &= STAT_PHASE_MASK;
  int_status = 0;
}

uint8_t sc53c94_t::read(uint8_t reg) {
  uint8_t value = 0;
  /* SCSI_DBG: how the host found a pending interrupt (status polls, other
   * chip reads, Grand Central reads) and how long it took */
  if(g_scsi_dbg and irq) {
    if(reg == 4) {
      if(dbg_polls++ == 0) {
	dbg_first_poll = board->now();
      }
    }
    else if(reg == 5) {
      fprintf(stderr, "SCSI: %llu 53C94 ack %llu ns after the irq: %llu status polls (first at +%llu), %llu other reads, %llu GC reads\n",
	      static_cast<unsigned long long>(board->now()), static_cast<unsigned long long>(board->now() - dbg_irq_at),
	      static_cast<unsigned long long>(dbg_polls),
	      static_cast<unsigned long long>(dbg_polls ? dbg_first_poll - dbg_irq_at : 0),
	      static_cast<unsigned long long>(dbg_other), static_cast<unsigned long long>(board->dbg_gc_reads));
      fprintf(stderr, "SCSI:   %llu device loads meanwhile, last %08x %08x %08x %08x\n",
	      static_cast<unsigned long long>(board->dbg_ld_n), board->dbg_ld_pa[(board->dbg_ld_n - 4) & 3],
	      board->dbg_ld_pa[(board->dbg_ld_n - 3) & 3], board->dbg_ld_pa[(board->dbg_ld_n - 2) & 3],
	      board->dbg_ld_pa[(board->dbg_ld_n - 1) & 3]);
      board->dbg_post_ack = 6;
      board->dbg_since_ack = true;
      board->dbg_ld_n = 0;
    }
    else {
      dbg_other++;
    }
  }
  switch(reg)
    {
    case 0: value = xfer_count & 0xffu; break;
    case 1: value = (xfer_count >> 8) & 0xffu; break;
    case 2: value = fifo_pop(); break;
    case 3: value = cmd_fifo[0]; break;
    case 4: {
      uint8_t bus_phase;
      if(config2 & CFG2_ENF) {
	bus_phase = phase_latch;
      }
      else {
	bus_phase = static_cast<uint8_t>(bus->test_ctrl_lines(SCSI_CTRL_MSG | SCSI_CTRL_CD | SCSI_CTRL_IO));
      }
      value = (status53 & 0xf8) | bus_phase;
      break;
    }
    case 5:
      value = int_status;
      if(irq) {
	status53 &= ~(STAT_GE | STAT_PE | STAT_GCV);
	int_status = 0;
	seq_step = 0;
      }
      if(phase_latch_closed) {
	phase_latch_closed = false;
      }
      update_irq();
      break;
    case 6: value = seq_step; break;
    case 7: value = static_cast<uint8_t>((cur_step << 5) | (data_fifo_pos & 0x1f)); break;
    case 8: value = config1; break;
    case 0xc: value = config3; break;
    case 0xd: value = config4; break;
    case 0xe: value = (config2 & CFG2_ENF) ? ((xfer_count >> 16) & 0xffu) : 0; break;
    default:
      fprintf(stderr, "MAC: 53C94 read of register %d\n", reg);
      break;
    }
  bus->log_ev(board->now(), 'R', reg, value);
  return value;
}

void sc53c94_t::write(uint8_t reg, uint8_t v) {
  bus->log_ev(board->now(), 'W', reg, v);
  switch(reg)
    {
    case 0: set_xfer_count = (set_xfer_count & ~0xffu) | v; break;
    case 1: set_xfer_count = (set_xfer_count & ~0xff00u) | (static_cast<uint32_t>(v) << 8); break;
    case 3: update_command_reg(v); break;
    case 2: fifo_push(v); break;
    case 4: target_id = v & 7; break;
    case 5: sel_timeout = v; break;
    case 6: sync_period = v; break;
    case 7: sync_offset = v; break;
    case 8:
      if((v & 7) != my_bus_id) {
	fprintf(stderr, "MAC: 53C94 HBA bus ID mismatch\n");
	abort();
      }
      config1 = v;
      break;
    case 9: clk_factor = v; break;
    case 0xb: config2 = v; break;
    case 0xc: config3 = v; break;
    case 0xd: config4 = v; break;
    default:
      fprintf(stderr, "MAC: 53C94 write %02x to register %d\n", v, reg);
      break;
    }
}

void sc53c94_t::update_command_reg(uint8_t cmd) {
  if(g_scsi_dbg) {
    fprintf(stderr, "SCSI: %llu 53C94 cmd %02x\n", static_cast<unsigned long long>(board->now()), cmd);
    if(board->dbg_since_ack) {
      fprintf(stderr, "SCSI:   %llu device loads since the ack, last %08x %08x %08x %08x\n",
	      static_cast<unsigned long long>(board->dbg_ld_n), board->dbg_ld_pa[(board->dbg_ld_n - 4) & 3],
	      board->dbg_ld_pa[(board->dbg_ld_n - 3) & 3], board->dbg_ld_pa[(board->dbg_ld_n - 2) & 3],
	      board->dbg_ld_pa[(board->dbg_ld_n - 1) & 3]);
      board->dbg_since_ack = false;
    }
  }
  if(on_reset and (cmd & CMD_OPCODE) != CMD_NOP and (cmd & CMD_OPCODE) != CMD_CLEAR_FIFO) {
    fprintf(stderr, "MAC: 53C94 command register blocked after RESET\n");
    return;
  }
  switch(cmd & CMD_OPCODE)
    {
    case CMD_RESET_DEVICE: case CMD_RESET_BUS: case CMD_DMA_STOP:
      cmd_fifo_pos = 0;
      break;
    default:
      break;
    }
  if(cmd_fifo_pos < 2) {
    cmd_fifo[cmd_fifo_pos++] = cmd;
    if(cmd_fifo_pos == 1) {
      exec_command();
    }
  }
  else {
    fprintf(stderr, "MAC: 53C94 command FIFO overwritten\n");
    status53 |= STAT_GE;
  }
}

void sc53c94_t::exec_command() {
  static const seq_desc_t sel_no_atn_desc[2] = {
    {2, PH_COMMAND, SQ_SEND_CMD, INTSTAT_SR | INTSTAT_SO},
    {4, -1, SQ_CMD_COMPLETE, INTSTAT_SR | INTSTAT_SO},
  };
  static const seq_desc_t sel_with_atn_desc[3] = {
    {0, PH_MESSAGE_OUT, SQ_SEND_MSG, INTSTAT_SR | INTSTAT_SO},
    {2, PH_COMMAND, SQ_SEND_CMD, INTSTAT_SR | INTSTAT_SO},
    {4, -1, SQ_CMD_COMPLETE, INTSTAT_SR | INTSTAT_SO},
  };
  static const seq_desc_t sel_with_atn_stop_desc[3] = {
    {0, PH_MESSAGE_OUT, SQ_SEND_MSG_EX, INTSTAT_SR | INTSTAT_SO},
    {1, -1, SQ_CMD_COMPLETE, INTSTAT_SR | INTSTAT_SO},
    {0, 0, 0, 0},
  };
  const uint8_t cmd = cur_cmd = cmd_fifo[0] & CMD_OPCODE;
  bus->trace('K', my_bus_id, cmd_fifo[0], 0);
  is_dma_cmd = (cmd_fifo[0] & CMD_ISDMA) != 0;
  if(is_dma_cmd) {
    if(config2 & CFG2_ENF) {
      xfer_count = set_xfer_count & 0xffffffu;
    }
    else {
      xfer_count = set_xfer_count & 0xffffu;
      if(not xfer_count) {
	xfer_count = 65536;
      }
    }
  }
  cmd_steps = nullptr;
  switch(cmd)
    {
    case CMD_NOP:
      on_reset = false;
      exec_next_command();
      break;
    case CMD_CLEAR_FIFO:
      on_reset = false;
      data_fifo_pos = 0;
      data_fifo[0] = 0;
      exec_next_command();
      break;
    case CMD_RESET_DEVICE:
      /* Not in DingusPPC: the reset also stops a sequence in progress (a
       * select still waiting for bus free went on to arbitrate after it) */
      if(seq_timer.active) {
	board->cancel_timer(seq_timer);
      }
      cur_state = SQ_IDLE;
      reset_device();
      on_reset = true;
      update_irq();
      return;
    case CMD_RESET_BUS:
      if(bus->test_ctrl_lines(SCSI_CTRL_BSY)) {
	bus->freeze_trace();
      }
      bus->assert_ctrl_line(my_bus_id, SCSI_CTRL_RST);
      if(my_timer.active) {
	board->cancel_timer(my_timer);
      }
      board->add_oneshot(my_timer, 25000, [this]() {
	  bus->release_ctrl_line(my_bus_id, SCSI_CTRL_RST);
	});
      if(not (config1 & CFG1_DISR)) {
	int_status = INTSTAT_SRST;
	update_irq();
      }
      exec_next_command();
      break;
    case CMD_XFER:
      if(not is_initiator) {
	cmd_fifo_pos = 0;
	int_status = INTSTAT_ICMD;
	update_irq();
      }
      else {
	cur_state = SQ_XFER_BEGIN;
	sequencer();
      }
      break;
    case CMD_COMPLETE_STEPS:
      if(bus->current_phase() != PH_STATUS) {
	fprintf(stderr, "MAC: 53C94 complete steps outside the STATUS phase\n");
	abort();
      }
      cur_state = SQ_RCV_STATUS;
      sequencer();
      break;
    case CMD_MSG_ACCEPTED:
      /* an initiator command with no target connected: illegal command (53C94
       * data manual; AIX's driver checks for it in its chip self-test) */
      if(bus->current_phase() == PH_BUS_FREE) {
	cmd_fifo_pos = 0;
	int_status = INTSTAT_ICMD;
	update_irq();
	return;
      }
      if(not bus->test_ctrl_lines(SCSI_CTRL_ATN)) {
	bus->release_ctrl_line(my_bus_id, SCSI_CTRL_ACK);
      }
      if(is_initiator) {
	bus->target_next_step();
	/* 53C94: bus service once the target asks for the next byte or phase
	 * (a bus free has already raised disconnect) */
	if(bus->current_phase() != PH_BUS_FREE) {
	  update_phase_latch();
	  int_status = INTSTAT_SR;
	  update_irq();
	}
      }
      exec_next_command();
      break;
    case CMD_XFER_PAD_BYTES:
      if(bus->current_phase() != PH_COMMAND) {
	fprintf(stderr, "MAC: 53C94 pad bytes in phase %d\n", bus->current_phase());
	abort();
      }
      memset(data_fifo, 0, DATA_FIFO_MAX);
      data_fifo_pos = std::min(static_cast<int>(set_xfer_count), DATA_FIFO_MAX);
      cur_state = SQ_SEND_CMD;
      sequencer();
      if(bus->current_phase() != PH_COMMAND) {
	int_status |= INTSTAT_SR;
	update_irq();
	exec_next_command();
      }
      break;
    case CMD_SET_ATN:
      /* 53C94: assert ATN, no interrupt.  NetBSD's ncr53c9x sets it after a
       * select-with-ATN-and-stop to send its SDTR extended message */
      bus->assert_ctrl_line(my_bus_id, SCSI_CTRL_ATN);
      exec_next_command();
      break;
    case CMD_RESET_ATN:
      bus->release_ctrl_line(my_bus_id, SCSI_CTRL_ATN);
      exec_next_command();
      break;
    case CMD_SELECT_NO_ATN:
      seq_step = cur_step = 0;
      cmd_steps = sel_no_atn_desc;
      cur_state = SQ_BUS_FREE;
      sequencer();
      break;
    case CMD_SELECT_WITH_ATN:
      seq_step = cur_step = 0;
      bytes_out = 1;
      cmd_steps = sel_with_atn_desc;
      cur_state = SQ_BUS_FREE;
      sequencer();
      break;
    case CMD_SELECT_WITH_ATN_AND_STOP:
      seq_step = cur_step = 0;
      bytes_out = 1;
      cmd_steps = sel_with_atn_stop_desc;
      cur_state = SQ_BUS_FREE;
      sequencer();
      break;
    case CMD_ENA_SEL_RESEL:
      exec_next_command();
      break;
    default:
      fprintf(stderr, "MAC: 53C94 invalid/unimplemented command %02x\n", cmd);
      cmd_fifo_pos--;
      int_status = INTSTAT_ICMD;
      update_irq();
      break;
    }
}

void sc53c94_t::exec_next_command() {
  if(cmd_fifo_pos) {
    cmd_fifo_pos--;
    if(cmd_fifo_pos) {
      cmd_fifo[0] = cmd_fifo[1];
      exec_command();
    }
  }
}

void sc53c94_t::fifo_push(uint8_t d) {
  if(data_fifo_pos < DATA_FIFO_MAX) {
    data_fifo[data_fifo_pos++] = d;
  }
  else {
    fprintf(stderr, "MAC: 53C94 data FIFO overflow\n");
    status53 |= STAT_GE;
  }
}

uint8_t sc53c94_t::fifo_pop() {
  uint8_t d = 0;
  if(data_fifo_pos < 1) {
    fprintf(stderr, "MAC: 53C94 data FIFO underflow\n");
    status53 |= STAT_GE;
  }
  else {
    d = data_fifo[0];
    data_fifo_pos--;
    memmove(data_fifo, &data_fifo[1], data_fifo_pos);
  }
  return d;
}

void sc53c94_t::seq_defer_state(uint64_t delay_ns) {
  if(seq_timer.active) {
    board->cancel_timer(seq_timer);
  }
  auto cb = [this]() {
    cur_state = next_state;
    sequencer();
  };
  if(delay_ns) {
    board->add_oneshot(seq_timer, delay_ns, cb);
  }
  else {
    board->add_timer(seq_timer, 0, 0, cb);
  }
}

void sc53c94_t::sequencer() {
  switch(cur_state)
    {
    case SQ_IDLE:
      break;
    case SQ_BUS_FREE:
      if(bus->current_phase() == PH_BUS_FREE) {
	next_state = SQ_ARB_BEGIN;
	seq_defer_state(BUS_FREE_DELAY + BUS_SETTLE_DELAY);
      }
      else {
	next_state = SQ_BUS_FREE;
	seq_defer_state(BUS_FREE_DELAY);
      }
      break;
    case SQ_ARB_BEGIN:
      if(not bus->begin_arbitration(my_bus_id)) {
	fprintf(stderr, "MAC: 53C94 arbitration error, bus not free\n");
	bus->release_ctrl_lines(my_bus_id);
	next_state = SQ_BUS_FREE;
	seq_defer_state(BUS_CLEAR_DELAY);
	break;
      }
      next_state = SQ_ARB_END;
      seq_defer_state(ARB_DELAY);
      break;
    case SQ_ARB_END:
      if(bus->end_arbitration(my_bus_id)) {
	next_state = SQ_SEL_BEGIN;
	seq_defer_state(BUS_CLEAR_DELAY + BUS_SETTLE_DELAY);
      }
      else {
	bus->release_ctrl_lines(my_bus_id);
	next_state = SQ_BUS_FREE;
	seq_defer_state(BUS_CLEAR_DELAY);
      }
      break;
    case SQ_SEL_BEGIN:
      is_initiator = true;
      bus->begin_selection(my_bus_id, target_id, cur_cmd != CMD_SELECT_NO_ATN);
      next_state = SQ_SEL_END;
      seq_defer_state(SEL_TIME_OUT);
      break;
    case SQ_SEL_END:
      if(bus->end_selection(my_bus_id, target_id)) {
	bus->release_ctrl_line(my_bus_id, SCSI_CTRL_SEL);
      }
      else {
	seq_step = 0;
	int_status = INTSTAT_DIS;
	bus->disconnect(my_bus_id);
	cur_state = SQ_IDLE;
	/* Not in DingusPPC, whose DMA select asks for the command bytes only
	 * once the target answers: a real 53C94 has them in its FIFO already,
	 * so the channel's OUTPUT finishes even on a timeout.  Drive Setup's
	 * SIM waits (interrupts masked) for that channel to go idle after a
	 * DMA select of an empty ID */
	if(is_dma_cmd and channel and channel->dma_is_ready()) {
	  is_dma_xfer = true;
	  channel->xfer_retry();
	  is_dma_xfer = false;
	}
	update_irq();
	exec_next_command();
      }
      break;
    case SQ_SEND_MSG:
    case SQ_SEND_MSG_EX:
      is_dma_xfer = is_dma_cmd;
      if(data_fifo_pos < 1 and is_dma_cmd) {
	if(drq_cb) {
	  drq_cb(1);
	}
	/* Not in DingusPPC: DREQ restarts a channel already parked on this
	 * select's OUTPUT.  NetBSD's ncr53c9x writes the DMA select before
	 * dbdma_start, so the channel offered the identify + CDB bytes while
	 * the chip was still arbitrating, was refused, and waited; without
	 * this the select never finishes (esp0 timeouts, no cd0) */
	if(channel and channel->dma_is_ready()) {
	  channel->xfer_retry();
	}
      }
      else {
	bus->target_xfer_data();
	if(cur_state == SQ_SEND_MSG_EX) {
	  notify(BUS_PHASE_CHANGE, PH_MESSAGE_OUT);
	}
	else {
	  bus->release_ctrl_line(my_bus_id, SCSI_CTRL_ATN);
	  if(cmd_steps) {
	    bus->target_next_step();
	  }
	  /* a Transfer Information in MESSAGE OUT ends only once the target has
	   * the bytes: with DMA they can come later, when the channel starts
	   * (NetBSD's ncr53c9x issues the command before dbdma_start) */
	  if(cur_cmd == CMD_XFER) {
	    cur_state = SQ_XFER_END;
	    sequencer();
	  }
	}
      }
      break;
    case SQ_SEND_CMD:
      is_dma_xfer = is_dma_cmd;
      if(data_fifo_pos < 1 and is_dma_cmd) {
	if(drq_cb) {
	  drq_cb(1);
	}
	/* as SQ_SEND_MSG: restart a parked OUTPUT */
	if(channel and channel->dma_is_ready()) {
	  channel->xfer_retry();
	}
      }
      else {
	bus->target_xfer_data();
	/* a Transfer Information in the COMMAND phase (NetBSD's ncr53c9x sends
	 * the CDB this way after an SDTR): the target took the CDB and has
	 * moved on itself, so no target_next_step as in SQ_XFER_END */
	if(cur_cmd == CMD_XFER) {
	  is_dma_xfer = false;
	  cur_state = SQ_IDLE;
	  update_phase_latch();
	  int_status = INTSTAT_SR;
	  update_irq();
	  exec_next_command();
	}
      }
      break;
    case SQ_CMD_COMPLETE:
      is_dma_xfer = false;
      cur_state = SQ_IDLE;
      update_phase_latch();
      update_irq();
      exec_next_command();
      break;
    case SQ_XFER_BEGIN:
      is_dma_xfer = is_dma_cmd;
      cur_bus_phase = bus->current_phase();
      switch(cur_bus_phase)
	{
	case PH_DATA_OUT:
	  if(is_dma_cmd) {
	    if(channel->dma_is_ready()) {
	      channel->xfer_retry();
	    }
	  }
	  else {
	    bus->push_data(target_id, data_fifo, data_fifo_pos);
	    data_fifo_pos = 0;
	    cur_state = SQ_XFER_END;
	    sequencer();
	  }
	  break;
	case PH_DATA_IN:
	  if(is_dma_cmd and channel->dma_is_ready()) {
	    channel->xfer_retry();
	    break;
	  }
	  cur_state = SQ_RCV_DATA;
	  rcv_data53();
	  if(not is_dma_cmd) {
	    cur_state = SQ_XFER_END;
	    sequencer();
	  }
	  break;
	case PH_COMMAND:
	  cur_state = SQ_SEND_CMD;
	  sequencer();
	  break;
	case PH_MESSAGE_OUT:
	  /* SQ_SEND_MSG goes on to SQ_XFER_END once the bytes are sent */
	  cur_state = SQ_SEND_MSG;
	  sequencer();
	  break;
	case PH_MESSAGE_IN:
	  /* 53C94: Transfer Information in MESSAGE IN takes one byte and ends
	   * with function complete, ACK still asserted until Message Accepted
	   * (NetBSD's ncr53c9x reads an SDTR reply byte by byte this way) */
	  cur_state = SQ_RCV_MESSAGE;
	  sequencer();
	  is_dma_xfer = false;
	  cur_state = SQ_IDLE;
	  update_phase_latch();
	  int_status = INTSTAT_SO;
	  update_irq();
	  exec_next_command();
	  break;
	default:
	  fprintf(stderr, "MAC: 53C94 unsupported phase %d in XFER_BEGIN\n", cur_bus_phase);
	  abort();
	}
      break;
    case SQ_XFER_END:
      is_dma_xfer = false;
      if(is_initiator) {
	bus->target_next_step();
      }
      cur_state = SQ_IDLE;
      update_phase_latch();
      int_status = INTSTAT_SR;
      update_irq();
      exec_next_command();
      break;
    case SQ_SEND_DATA:
      break;
    case SQ_RCV_DATA:
      if(bus->current_phase() != cur_bus_phase) {
	cmd_fifo_pos = 0;
	int_status = INTSTAT_SR;
	update_irq();
      }
      else {
	is_dma_xfer = is_dma_cmd;
	rcv_data53();
      }
      break;
    case SQ_RCV_STATUS:
    case SQ_RCV_MESSAGE:
      is_dma_xfer = is_dma_cmd;
      rcv_data53();
      if(is_initiator) {
	if(cur_state == SQ_RCV_STATUS) {
	  bus->target_next_step();
	  if(cur_bus_phase == PH_MESSAGE_IN) {
	    bus->assert_ctrl_line(my_bus_id, SCSI_CTRL_REQ);
	    cur_state = SQ_RCV_MESSAGE;
	    sequencer();
	  }
	}
	else if(cur_state == SQ_RCV_MESSAGE) {
	  bus->assert_ctrl_line(my_bus_id, SCSI_CTRL_ACK);
	  if(cur_cmd == CMD_COMPLETE_STEPS) {
	    int_status = INTSTAT_SO;
	    cur_state = SQ_CMD_COMPLETE;
	    sequencer();
	  }
	}
      }
      break;
    default:
      fprintf(stderr, "MAC: 53C94 unimplemented sequencer state %u\n", cur_state);
      abort();
    }
}

void sc53c94_t::update_irq() {
  const uint8_t new_irq = int_status != 0;
  if(irq_delay_ns) {
    if(new_irq and not irq) {
      if(not irq_hold_timer.active) {
	board->add_oneshot(irq_hold_timer, irq_delay_ns, [this]() {
	    set_irq_line(int_status != 0);
	  });
      }
      return;
    }
    if(not new_irq and irq_hold_timer.active) {
      board->cancel_timer(irq_hold_timer);
    }
  }
  set_irq_line(new_irq);
}

void sc53c94_t::set_irq_line(uint8_t new_irq) {
  if(new_irq and not irq) {
    dbg_irq_at = board->now();
    dbg_polls = dbg_other = 0;
    board->dbg_gc_reads = 0;
    board->dbg_ld_n = 0;
    if(g_scsi_dbg) {
      fprintf(stderr, "SCSI: %llu 53C94 irq rises: GC mask %08x events %08x\n",
	      static_cast<unsigned long long>(board->now()), board->gc_mask_dbg(), board->gc_events_dbg());
    }
  }
  if(new_irq != irq) {
    irq = new_irq;
    bus->trace('I', my_bus_id, new_irq, int_status);
    bus->log_ev(board->now(), 'I', new_irq, int_status);
    status53 = static_cast<uint8_t>((status53 & ~STAT_INT) | (new_irq << 7));
    if(g_scsi_dbg) {
      fprintf(stderr, "SCSI: %llu 53C94 irq %d\n", static_cast<unsigned long long>(board->now()), new_irq);
    }
    board->gc_irq(irq_bit, new_irq);
  }
}

void sc53c94_t::update_phase_latch() {
  if(config2 & CFG2_ENF) {
    if(phase_latch_closed) {
      fprintf(stderr, "MAC: 53C94 ignored update of the closed bus phase latch\n");
    }
    else {
      phase_latch = static_cast<uint8_t>(bus->test_ctrl_lines(SCSI_CTRL_MSG | SCSI_CTRL_CD | SCSI_CTRL_IO));
      phase_latch_closed = true;
    }
  }
}

void sc53c94_t::notify(int notif, int param) {
  switch(notif)
    {
    case CONFIRM_SEL:
      if(target_id == param) {
	board->cancel_timer(seq_timer);
	cur_state = SQ_SEL_END;
	sequencer();
      }
      break;
    case BUS_PHASE_CHANGE:
      /* the target left a DMA data phase with bytes still to move: nothing
       * here raises bus service (MAME's INIT_XFR_WAIT_REQ does), so the
       * channel and the driver wait (the Rhapsody FPGA hang?) */
      if(cur_cmd == CMD_XFER and is_dma_cmd and cur_state != SQ_IDLE and xfer_count != 0
	 and (cur_bus_phase == PH_DATA_IN or cur_bus_phase == PH_DATA_OUT) and param != cur_bus_phase) {
	fprintf(stderr, "MAC: 53C94 phase %d -> %d in a DMA transfer, %u bytes left, state %u at %llu\n",
		cur_bus_phase, param, xfer_count, cur_state, static_cast<unsigned long long>(board->now()));
      }
      cur_bus_phase = param;
      if(param == PH_BUS_FREE) {
	int_status = INTSTAT_DIS;
	update_irq();
	cur_state = SQ_IDLE;
      }
      if(cmd_steps != nullptr) {
	if(cur_bus_phase == cmd_steps->expected_phase) {
	  next_state = cmd_steps->next_state;
	  cmd_steps++;
	  seq_defer_state(0);
	}
	else {
	  cur_step = static_cast<uint8_t>(cmd_steps->step_num);
	  seq_step = cur_step;
	  int_status = static_cast<uint8_t>(cmd_steps->status);
	  update_irq();
	  if(cmd_steps->next_state == SQ_CMD_COMPLETE) {
	    update_phase_latch();
	    exec_next_command();
	  }
	}
      }
      break;
    default:
      break;
    }
}

int sc53c94_t::send_data(uint8_t *dst, int count) {
  if(dst == nullptr or count == 0) {
    return 0;
  }
  const int actual = std::min(data_fifo_pos, count);
  memcpy(dst, data_fifo, actual);
  data_fifo_pos -= actual;
  if(data_fifo_pos > 0) {
    memmove(data_fifo, &data_fifo[actual], data_fifo_pos);
  }
  else if(cur_bus_phase == PH_DATA_OUT) {
    fprintf(stderr, "MAC: 53C94 don't know what to do next\n");
    abort();
  }
  return actual;
}

bool sc53c94_t::rcv_data53() {
  if(not bus->test_ctrl_lines(SCSI_CTRL_REQ)) {
    return false;
  }
  int req_count;
  if(is_dma_cmd and cur_bus_phase == PH_DATA_IN) {
    req_count = std::min(static_cast<int>(xfer_count), DATA_FIFO_MAX - data_fifo_pos);
  }
  else {
    req_count = 1;
  }
  bus->pull_data(target_id, &data_fifo[data_fifo_pos], req_count);
  data_fifo_pos += req_count;
  return true;
}

int sc53c94_t::xfer_from(uint8_t *buf, int len) {
  int bytes_moved = 0;
  if(cur_cmd != CMD_XFER or not is_dma_cmd or cur_bus_phase != PH_DATA_IN) {
    return 0;
  }
  len = std::min(len, static_cast<int>(xfer_count));
  if(data_fifo_pos) {
    /* sic, DingusPPC: the FIFO is not shifted */
    const int fifo_bytes = std::min(data_fifo_pos, len);
    memcpy(buf, data_fifo, fifo_bytes);
    data_fifo_pos -= fifo_bytes;
    xfer_count -= fifo_bytes;
    len -= fifo_bytes;
    bytes_moved += fifo_bytes;
    buf += fifo_bytes;
    if(not xfer_count) {
      status53 |= STAT_TC;
      cur_state = SQ_XFER_END;
      bus->log_ev(board->now(), 'D', bytes_moved, 0);
      sequencer();
      return bytes_moved;
    }
  }
  if(bus->pull_data(target_id, buf, len)) {
    bytes_moved += len;
    xfer_count -= len;
    if(not xfer_count) {
      status53 |= STAT_TC;
      cur_state = SQ_XFER_END;
      sequencer();
    }
  }
  bus->log_ev(board->now(), 'D', bytes_moved, xfer_count);
  return bytes_moved;
}

int sc53c94_t::xfer_to(uint8_t *buf, int len) {
  int bytes_moved = 0;
  if(not xfer_count or not is_dma_xfer) {
    return 0;
  }
  len = std::min(len, static_cast<int>(xfer_count));
  if(cur_bus_phase == PH_DATA_OUT) {
    if(bus->push_data(target_id, buf, len)) {
      xfer_count -= len;
      bytes_moved += len;
      if(not xfer_count) {
	status53 |= STAT_TC;
	cur_state = SQ_XFER_END;
	sequencer();
      }
      len = 0;
    }
    else {
      fprintf(stderr, "MAC: 53C94 xfer_to failed to transfer data\n");
    }
  }
  if(xfer_count) {
    const int fifo_bytes = std::min(len, DATA_FIFO_MAX - data_fifo_pos);
    memcpy(&data_fifo[data_fifo_pos], buf, fifo_bytes);
    data_fifo_pos += fifo_bytes;
    xfer_count -= fifo_bytes;
    bytes_moved += fifo_bytes;
    if(not xfer_count) {
      status53 |= STAT_TC;
      sequencer();
    }
  }
  bus->log_ev(board->now(), 'U', bytes_moved, xfer_count);
  return bytes_moved;
}

/* ---- MESH (ScsiBusController + MeshController) ---- */
enum {
  EXC_SEL_TIMEOUT = 1 << 0, EXC_PHASE_MM = 1 << 1, EXC_ARB_LOST = 1 << 2,
  INT_CMD_DONE = 1 << 0, INT_EXCEPTION = 1 << 1, INT_ERROR = 1 << 2,
  INT_MASK = INT_CMD_DONE | INT_EXCEPTION | INT_ERROR,
  ERR_ARB_LOST = 1, ERR_SEL_TIMEOUT,
};

mesh_t::mesh_t(mac_board_t *b, scsi_bus_t *bus_obj, uint32_t irq_bit)
  : scsi_phys_dev_t(b, 7), irq_bit(irq_bit) {
  reset(true);
  bus_obj->register_device(7, this);
}

void mesh_t::reset(bool hard) {
  cur_cmd = 0;
  fifo_pos = 0;
  to_xfer = 0;
  int_stat = 0;
  int_mask = 0;
  exception = 0;
  xfer_count = 0;
  src_id = 7;
  check_parity = true;
  cur_state = SQ_BUS_FREE;
  update_irq();
  if(hard) {
    bus_stat = 0;
    sync_params = 2;
  }
}

uint8_t mesh_t::read(uint8_t reg) {
  if(g_scsi_dbg) {
    fprintf(stderr, "SCSI: %llu MESH rd r%x (int_stat %02x exc %02x)\n", static_cast<unsigned long long>(board->now()), reg, int_stat, exception);
  }
  switch(reg)
    {
    case 0: return xfer_count & 0xffu;
    case 1: return (xfer_count >> 8) & 0xffu;
    case 2: return fifo_pop();
    case 3: return cur_cmd;
    case 4: return static_cast<uint8_t>(bus->test_ctrl_lines(0xff));
    case 5: return static_cast<uint8_t>(bus->test_ctrl_lines(0xe000) >> 8);
    case 6: return static_cast<uint8_t>(fifo_pos);
    case 7: return exception;
    case 8: return 0;
    case 9: return int_mask;
    case 0xa: return int_stat;
    case 0xc: return dst_id;
    case 0xd: return sync_params;
    case 0xe: return chip_id;
    default:
      fprintf(stderr, "MAC: MESH read of register %d\n", reg);
      return 0;
    }
}

void mesh_t::write(uint8_t reg, uint8_t v) {
  if(g_scsi_dbg) {
    fprintf(stderr, "SCSI: %llu MESH wr r%x = %02x\n", static_cast<unsigned long long>(board->now()), reg, v);
  }
  switch(reg)
    {
    case 0: xfer_count = (xfer_count & ~0xffu) | v; break;
    case 1: xfer_count = (xfer_count & ~0xff00u) | (static_cast<uint32_t>(v) << 8); break;
    case 2: fifo_push(v); break;
    case 3: perform_command(v); break;
    case 4: update_bus_status((bus_stat & 0xff00u) | v); break;
    case 5: update_bus_status((bus_stat & 0xffu) | (v << 8)); break;
    case 9:
      int_mask = v;
      update_irq();
      break;
    case 0xa:
      int_stat &= ~(v & INT_MASK);
      update_irq();
      break;
    case 0xb: src_id = v; break;
    case 0xc: dst_id = v; break;
    case 0xd: sync_params = v; break;
    case 0xf: break;
    default:
      fprintf(stderr, "MAC: MESH write of register %d\n", reg);
      break;
    }
}

void mesh_t::perform_command(uint8_t cmd) {
  if(g_scsi_dbg) {
    fprintf(stderr, "SCSI: %llu MESH cmd %02x\n", static_cast<unsigned long long>(board->now()), cmd);
  }
  cur_cmd = cmd;
  int_stat &= ~INT_CMD_DONE;
  is_dma_cmd = (cur_cmd & 0x80) != 0;
  switch(cur_cmd & 0xf)
    {
    case 0x1:   /* Arbitrate */
      exception &= EXC_ARB_LOST;
      bus->release_ctrl_lines(src_id);
      cur_state = SQ_BUS_FREE;
      sequencer();
      break;
    case 0x2:   /* Select */
      assert_atn = (cur_cmd & 0x20) != 0;
      exception &= EXC_SEL_TIMEOUT;
      cur_state = SQ_SEL_BEGIN;
      sequencer();
      break;
    case 0x3:   /* Command */
      cur_state = SQ_SEND_CMD;
      if(fifo_pos) {
	sequencer();
      }
      break;
    case 0x4:   /* Status */
      to_xfer = xfer_count;
      cur_state = SQ_RCV_STATUS;
      sequencer();
      break;
    case 0x5:   /* DataOut */
    case 0x6:   /* DataIn */
      to_xfer = xfer_count ? xfer_count : 65536;
      cur_state = SQ_XFER_BEGIN;
      sequencer();
      break;
    case 0x7:   /* MessageOut */
      to_xfer = xfer_count;
      cur_state = SQ_SEND_MSG;
      sequencer();
      break;
    case 0x8:   /* MessageIn */
      to_xfer = xfer_count;
      cur_state = SQ_RCV_MESSAGE;
      sequencer();
      break;
    case 0x9:   /* BusFree */
      if(not bus->test_ctrl_lines(SCSI_CTRL_ATN)) {
	bus->release_ctrl_line(src_id, SCSI_CTRL_ACK);
      }
      if(is_initiator and (bus->test_ctrl_lines(SCSI_CTRL_ATN) or bus->current_phase() == PH_MESSAGE_IN)) {
	bus->target_next_step();
      }
      if(bus->test_ctrl_lines(SCSI_CTRL_BSY)) {
	exception |= EXC_PHASE_MM;
	int_stat |= INT_EXCEPTION;
      }
      else {
	int_stat |= INT_CMD_DONE;
      }
      update_irq();
      break;
    case 0xa:
      check_parity = true;
      break;
    case 0xb:
      check_parity = false;
      break;
    case 0xc:
    case 0xd:
      int_stat |= INT_CMD_DONE;
      break;
    case 0xe:
      reset(false);
      int_stat |= INT_CMD_DONE;
      update_irq();
      break;
    case 0xf:
      fifo_pos = 0;
      break;
    default:
      fprintf(stderr, "MAC: MESH unsupported sequencer command %02x\n", cur_cmd);
      break;
    }
}

void mesh_t::update_bus_status(uint16_t new_stat) {
  if((new_stat ^ bus_stat) & 0xff) {
    for(uint16_t mask = SCSI_CTRL_REQ; mask >= SCSI_CTRL_IO; mask >>= 1) {
      if((new_stat ^ bus_stat) & mask) {
	if(new_stat & mask) {
	  bus->assert_ctrl_line(src_id, mask);
	}
	else {
	  bus->release_ctrl_line(src_id, mask);
	}
      }
    }
  }
  if((new_stat ^ bus_stat) & 0xff00u) {
    for(uint16_t mask = SCSI_CTRL_RST; mask >= SCSI_CTRL_SEL; mask >>= 1) {
      if((new_stat ^ bus_stat) & mask) {
	if(new_stat & mask) {
	  bus->assert_ctrl_line(src_id, mask);
	}
	else {
	  bus->release_ctrl_line(src_id, mask);
	}
      }
    }
  }
  bus_stat = new_stat;
}

void mesh_t::step_completed() {
  int_stat |= INT_CMD_DONE;
  update_irq();
}

void mesh_t::report_error(int error) {
  if(error == ERR_ARB_LOST) {
    exception |= EXC_ARB_LOST;
    int_stat |= INT_EXCEPTION;
  }
  else {
    exception |= EXC_SEL_TIMEOUT;
    int_stat |= INT_EXCEPTION;
  }
  int_stat |= INT_CMD_DONE;
  update_irq();
}

void mesh_t::seq_defer_state(uint64_t delay_ns) {
  if(seq_timer.active) {
    board->cancel_timer(seq_timer);
  }
  board->add_oneshot(seq_timer, delay_ns, [this]() {
      cur_state = next_state;
      sequencer();
    });
}

/* ScsiBusController::sequencer */
void mesh_t::sequencer() {
  switch(cur_state)
    {
    case SQ_IDLE:
      break;
    case SQ_BUS_FREE:
      if(bus->current_phase() == PH_BUS_FREE) {
	next_state = SQ_ARB_BEGIN;
	seq_defer_state(BUS_FREE_DELAY + BUS_SETTLE_DELAY);
      }
      else {
	next_state = SQ_BUS_FREE;
	seq_defer_state(BUS_FREE_DELAY);
      }
      break;
    case SQ_ARB_BEGIN:
      if(not bus->begin_arbitration(src_id)) {
	fprintf(stderr, "MAC: MESH arbitration error, bus not free\n");
	bus->release_ctrl_lines(src_id);
	next_state = SQ_BUS_FREE;
	seq_defer_state(BUS_CLEAR_DELAY);
	break;
      }
      next_state = SQ_ARB_END;
      seq_defer_state(ARB_DELAY);
      break;
    case SQ_ARB_END:
      if(bus->end_arbitration(src_id) and not bus->test_ctrl_lines(SCSI_CTRL_SEL)) {
	bus->assert_ctrl_line(src_id, SCSI_CTRL_SEL);
	step_completed();
      }
      else {
	fprintf(stderr, "MAC: MESH arbitration lost\n");
	bus->release_ctrl_lines(src_id);
	report_error(ERR_ARB_LOST);
      }
      break;
    case SQ_SEL_BEGIN:
      bus->begin_selection(src_id, dst_id, assert_atn);
      next_state = SQ_SEL_END;
      seq_defer_state(SEL_TIME_OUT);
      break;
    case SQ_SEL_END:
      if(bus->end_selection(src_id, dst_id)) {
	bus->release_ctrl_line(src_id, SCSI_CTRL_SEL);
	step_completed();
      }
      else {
	bus->disconnect(src_id);
	cur_state = SQ_IDLE;
	report_error(ERR_SEL_TIMEOUT);
      }
      break;
    case SQ_SEND_MSG:
      if(fifo_pos) {
	bus->target_xfer_data();
	bus->release_ctrl_line(src_id, SCSI_CTRL_ATN);
	if(to_xfer <= 0) {
	  bus->target_next_step();
	  step_completed();
	}
      }
      break;
    case SQ_SEND_CMD:
      bus->target_xfer_data();
      if(not fifo_pos) {
	step_completed();
      }
      break;
    case SQ_XFER_BEGIN:
      cur_bus_phase = bus->current_phase();
      if(cur_bus_phase == PH_DATA_OUT) {
	cur_state = SQ_SEND_DATA;
      }
      else if(cur_bus_phase == PH_DATA_IN) {
	cur_state = SQ_RCV_DATA;
	rcv_data_ctl();
      }
      break;
    case SQ_XFER_END:
      if(is_initiator) {
	bus->target_next_step();
      }
      step_completed();
      break;
    case SQ_SEND_DATA:
      if(bus->push_data(dst_id, data_fifo, fifo_pos)) {
	to_xfer -= fifo_pos;
	fifo_pos = 0;
	if(to_xfer <= 0) {
	  cur_state = SQ_XFER_END;
	  sequencer();
	}
      }
      break;
    case SQ_RCV_DATA:
      if(bus->current_phase() != cur_bus_phase) {
	fprintf(stderr, "MAC: MESH phase mismatch\n");
      }
      else if(not rcv_data_ctl()) {
	cur_state = SQ_XFER_END;
	sequencer();
      }
      break;
    case SQ_RCV_STATUS:
    case SQ_RCV_MESSAGE:
      if(cur_bus_phase == PH_MESSAGE_IN) {
	bus->assert_ctrl_line(src_id, SCSI_CTRL_REQ);
      }
      rcv_data_ctl();
      if(is_initiator) {
	if(cur_state == SQ_RCV_STATUS) {
	  bus->target_next_step();
	}
	else if(cur_state == SQ_RCV_MESSAGE) {
	  bus->release_ctrl_line(src_id, SCSI_CTRL_REQ);
	  bus->assert_ctrl_line(src_id, SCSI_CTRL_ACK);
	}
	step_completed();
	cur_state = SQ_IDLE;
      }
      break;
    default:
      fprintf(stderr, "MAC: MESH unimplemented sequencer state %u\n", cur_state);
      abort();
    }
}

void mesh_t::notify(int notif, int param) {
  if(notif == CONFIRM_SEL) {
    if(dst_id == param) {
      board->cancel_timer(seq_timer);
      cur_state = SQ_SEL_END;
      sequencer();
    }
  }
  else if(notif == BUS_PHASE_CHANGE) {
    cur_bus_phase = param;
  }
}

bool mesh_t::rcv_data_ctl() {
  if(not bus->test_ctrl_lines(SCSI_CTRL_REQ)) {
    return false;
  }
  if(not to_xfer) {
    return false;
  }
  const int req_count = std::min(to_xfer, DATA_FIFO_DEPTH - fifo_pos);
  bus->pull_data(dst_id, &data_fifo[fifo_pos], req_count);
  fifo_pos += req_count;
  to_xfer -= req_count;
  return true;
}

int mesh_t::send_data(uint8_t *dst, int count) {
  if(dst == nullptr or count == 0) {
    return 0;
  }
  const int actual = std::min(fifo_pos, count);
  memcpy(dst, data_fifo, actual);
  fifo_pos -= actual;
  to_xfer -= actual;
  if(fifo_pos > 0) {
    memmove(data_fifo, &data_fifo[actual], fifo_pos);
  }
  return actual;
}

int mesh_t::xfer_from(uint8_t *buf, int len) {
  if(fifo_pos) {
    const int fifo_bytes = std::min(fifo_pos, len);
    memcpy(buf, data_fifo, fifo_bytes);
    fifo_pos -= fifo_bytes;
    len -= fifo_bytes;
    buf += fifo_bytes;
  }
  const int dma_bytes = std::min(to_xfer, len);
  if(bus->pull_data(dst_id, buf, dma_bytes)) {
    to_xfer -= dma_bytes;
    if(to_xfer <= 0) {
      xfer_count = to_xfer;
      cur_state = SQ_XFER_END;
      sequencer();
    }
    return 0;
  }
  return len;
}

void mesh_t::update_irq() {
  const uint8_t new_irq = (int_stat & int_mask) != 0;
  if(new_irq != irq) {
    irq = new_irq;
    if(g_scsi_dbg) {
      fprintf(stderr, "SCSI: %llu MESH irq %d\n", static_cast<unsigned long long>(board->now()), new_irq);
    }
    board->gc_irq(irq_bit, new_irq);
  }
}

void mesh_t::fifo_push(uint8_t d) {
  if(fifo_pos < DATA_FIFO_DEPTH) {
    data_fifo[fifo_pos++] = d;
    if(not xfer_count) {
      fprintf(stderr, "MAC: MESH zero xfer_count\n");
    }
    if(--xfer_count == 0) {
      sequencer();
    }
  }
  else {
    sequencer();
  }
}

uint8_t mesh_t::fifo_pop() {
  uint8_t d = 0;
  if(fifo_pos) {
    d = data_fifo[0];
    if(--fifo_pos) {
      memmove(data_fifo, &data_fifo[1], fifo_pos);
    }
  }
  if(not fifo_pos) {
    sequencer();
  }
  return d;
}
