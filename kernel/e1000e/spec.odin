#+private
// Registers and descriptors of Intel's gigabit cards. No logic. 82574 GbE Controller Family Datasheet 2.7, and for
// the part inside the chipset, Intel Ethernet Controller I217 Datasheet ("I217"), whose registers later ones keep.
package e1000e

// 82574, 10.2.1, and I217, 11.1.2
CTRL :: 0x00000
STATUS :: 0x00008
CTRL_EXT :: 0x00018
MDIC :: 0x00020
ICR :: 0x000C0
ITR :: 0x000C4
IMS :: 0x000D0
IMC :: 0x000D8
RCTL :: 0x00100
TCTL :: 0x00400
TIPG :: 0x00410
EXTCNF_CTRL :: 0x00F00
RDBAL :: 0x02800
RDBAH :: 0x02804
RDLEN :: 0x02808
RDH :: 0x02810
RDT :: 0x02818
TDBAL :: 0x03800
TDBAH :: 0x03804
TDLEN :: 0x03808
TDH :: 0x03810
TDT :: 0x03818
MTA :: 0x05200 // 128 of them
RAL0 :: 0x05400
RAH0 :: 0x05404
GCR :: 0x05B00
REGISTERS_BYTES :: 0x20000 // 82574, 9.1.1

// 82574, 10.2.2.1, and I217, 11.1.2.2.1
CTRL_MASTER_DISABLE :: u32(1) << 2
CTRL_LINK_UP :: u32(1) << 6 // SLU
CTRL_FORCE :: u32(3) << 11 // the speed and the duplex, by software
CTRL_RESET :: u32(1) << 26

// 82574, 10.2.2.2, and I217, 11.1.2.2.2
STATUS_LINK :: u32(1) << 1
STATUS_MASTER :: u32(1) << 19

// 82574, 10.2.2.7, and I217, 11.1.2.2.5
MDIC_PHY :: u32(1) << 21 // where the registers of IEEE 802.3 are, in each of the cards
MDIC_WRITE :: u32(1) << 26
MDIC_READ :: u32(2) << 26
MDIC_READY :: u32(1) << 28
MDIC_ERROR :: u32(1) << 30

SOFTWARE_FLAG :: u32(1) << 5 // of EXTCNF_CTRL. I217, 11.1.2.2.17
GCR_BIT_22 :: u32(1) << 22 // the datasheet only says to set it. 82574, 4.6.2

// Interrupt causes. 82574, 10.2.4.1, and I217, 11.1.2.2.22
CAUSE_SENT :: u32(1) << 0 // TXDW
CAUSE_LINK :: u32(1) << 2 // LSC
CAUSE_FEW :: u32(1) << 4 // RXDMT0
CAUSE_OVERRUN :: u32(1) << 6 // RXO
CAUSE_RECEIVED :: u32(1) << 7 // RXT0

// 82574, 10.2.5.1, and I217, 11.1.2.3.1. The buffers have 2048 bytes and frames above 1522 are dropped, both by
// leaving their bits 0.
RCTL_ON :: u32(1) << 1
RCTL_MULTICAST :: u32(1) << 4
RCTL_BROADCAST :: u32(1) << 15
RCTL_STRIP_CRC :: u32(1) << 26

// 82574, 10.2.6.1, and I217, 11.1.2.4.1
TCTL_ON :: u32(1) << 1
TCTL_PAD :: u32(1) << 3
TCTL_COLLISIONS :: u32(15) << 4 | u32(0x3F) << 12 // the tries that IEEE 802.3 wants, and the distance

RAH_VALID :: u32(1) << 31 // I217, 11.1.2.3.22

// The control register of the PHY. IEEE 802.3, 22.2.4.1
PHY_CONTROL :: 0
PHY_RENEGOTIATE :: u32(1) << 9
PHY_ISOLATED :: u32(1) << 10
PHY_OFF :: u32(1) << 11
PHY_NEGOTIATE :: u32(1) << 12

// The simplest form of both. 82574, 7.1.3 and 7.2.10.1
Descriptor :: struct {
	address: u64,
	length:  u16,
	more:    u16, // to receive a checksum; to send, the command in the upper half
	status:  u8,
	errors:  u8,
	special: u16,
}
#assert(size_of(Descriptor) == 16)

STATUS_DONE :: 1 << 0
STATUS_LAST :: 1 << 1 // the frame ends in this one
COMMAND :: u16(1 << 0 | 1 << 1 | 1 << 3) << 8 // the whole frame, append the CRC, and report