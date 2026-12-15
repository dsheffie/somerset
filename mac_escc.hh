#ifndef __MAC_ESCC_HH__
#define __MAC_ESCC_HH__

#include <cstdint>
#include <deque>
#include <functional>

/* DingusPPC's EsccController + EsccChannel (devices/serial/escc.cpp): the
 * Z85C30 behind Grand Central.  Transmitted bytes go to tx (channel 0 = A,
 * the modem port, Open Firmware's ttya; 1 = B), if set, else vanish (the
 * reference's null back end); received bytes are whatever rx_push queued.
 * No DMA.  Interrupts (the reference has none; Open Firmware and Mac OS poll,
 * AIX's console does not): receive and transmit-empty only, no external/status
 * ones, no IUS daisy chain; irq(ch, level) is the channel's line into Grand
 * Central, MIE (WR9) and the channel's WR1 enables gating its pending bits.
 * Registers are in MacRISC order (escc_read and escc_write's reg); mac_board.cc
 * maps the compatible addressing onto it. */
class mac_escc_t {
public:
  mac_escc_t();
  uint8_t read(uint8_t reg);
  void write(uint8_t reg, uint8_t v);
  static const uint8_t COMPAT_TO_MACRISC[6];
  std::function<void(int, uint8_t)> tx;
  std::function<void(int, bool)> irq;
  void rx_push(int ch, uint8_t v) {
    (ch == 0 ? ch_a : ch_b).rx.push_back(v);
    update_irq();
  }

private:
  struct channel_t {
    uint8_t read_regs[16] = {0};
    uint8_t write_regs[17] = {0};   /* WR0..WR15, then WR7' */
    uint8_t enh_reg = 0;
    std::deque<uint8_t> rx;
    /* RR0 polls since the last byte was taken: the next one shows only after
     * RX_GAP of them, a line's pacing (Open Firmware drops typed-ahead input) */
    uint32_t rx_polls = 0;
    /* transmit-empty pending: set when a byte is written (the transmitter
     * takes it at once), cleared by the next byte or WR0's Reset Tx Int Pending */
    bool tx_ip = false;
    /* RR3's bits for this channel (Ext 0, Tx 1, Rx 2) */
    uint8_t pending() const;
    /* the next byte shows: after RX_GAP polls, or at once if receive
     * interrupts are on (an interrupt-driven driver does not poll) */
    bool rx_ready() const;
    void reset(bool hw);
    uint8_t read_reg(int r);
    void write_reg(int r, uint8_t v);
    uint8_t receive_byte();
  };
  channel_t ch_a, ch_b;
  bool line_a = false, line_b = false;
  int reg_ptr = 0;
  uint8_t master_int_cntrl = 0, int_vec = 0, recovery_counter = 8;
  uint8_t start_a = 0, start_b = 0, detect_ab = 0;
  void reset();
  uint8_t read_internal(channel_t &ch);
  void write_internal(channel_t &ch, uint8_t v);
  void send(channel_t &ch, uint8_t v);
  void update_irq();
};

#endif
