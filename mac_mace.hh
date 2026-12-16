#ifndef __MAC_MACE_HH__
#define __MAC_MACE_HH__

#include <cstdint>
#include <functional>
#include "mac_scsi.hh"   /* mac_dma_dev_t */

/* ppc_iss --mac: the MACE Ethernet controller (Grand Central subdevice 1),
 * DingusPPC's MaceController: registers only, no wire.  It is the device on
 * both Ethernet DMA channels: a transmit completes at once (the frame is
 * dropped), and a receive never does -- an idle network.  DEVIATION from
 * DingusPPC, whose DmaDevice default completes every receive at once with an
 * unchanged buffer: Rhapsody's MaceEnet driver then cycles an endless ring
 * of empty frames, flooding its console with receive-timeout messages.
 *
 * A transmit also completes the frame the way the chip reports it (beyond
 * DingusPPC's stub): XMTFS valid (XMTSV), IR XMTINT (cleared by reading IR),
 * and the transmit channel's DMA request (DBDMA status bit 5, the channel's
 * wait condition: Rhapsody's transmit OUTPUT waits on it, then LOAD_QUADs
 * XMTFS and IR and reports "Tx DMA Error" unless XMTSV is set). */
class mac_mace_t : public mac_dma_dev_t {
public:
  std::function<void()> tx_drq;   /* raise the transmit channel's status bit 5 */
  int xfer_from(uint8_t *buf, int len) override {
    (void)buf;
    (void)len;
    return 0;
  }
  int xfer_to(uint8_t *buf, int len) override {
    (void)buf;
    xmt_fs = XMTSV;
    int_stat |= IR_XMTINT;
    if(tx_drq) {
      tx_drq();
    }
    return len;
  }
  uint8_t read(uint8_t reg);
  void write(uint8_t reg, uint8_t v);
private:
  static const uint16_t CHIP_ID = 0x0941;   /* MACE_ID_REV_A2 */
  static const uint8_t XMTSV = 0x80;       /* XMTFS: transmit status valid */
  static const uint8_t IR_XMTINT = 0x01;   /* IR: transmit done */
  uint8_t addr_cfg = 0, addr_ptr = 0;
  uint8_t xmt_fs = 0, xmt_retry = 0, rcv_fc = 1, rcv_fs = 0;
  uint8_t biu_ctrl = 0, fifo_ctrl = 0, poll_reg = 0;
  uint8_t mac_cfg = 0, pls_cc = 0, phy_cc = 0, fifo_fc = 0, missed_pkts = 0;
  uint64_t phys_addr = 0, log_addr = 0;
  uint8_t int_stat = 0, int_mask = 0;
};

#endif
