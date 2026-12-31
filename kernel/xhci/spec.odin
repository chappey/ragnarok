#+private
package xhci

HALT_MS    :: u64(16) // [spec:xhci-1.2#5.4.1.1]
HANDOFF_MS :: u64(1_000) // [spec:xhci-1.2#4.22.1]
REPLY_MS   :: u64(5_000) // [spec:xhci-1.2#4.6.1] for commands; [spec:usb-2.0#9.2.6.1] for requests
ABORT_MS   :: u64(10) // our choice: for the completions that precede the stop
RESET_MS   :: u64(1_000) // our choice: the specification sets no limit

// [spec:xhci-1.2#6.4.6]
TRB_NORMAL         :: u32(1) << 10
TRB_SETUP          :: u32(2) << 10
TRB_DATA           :: u32(3) << 10
TRB_STATUS         :: u32(4) << 10
TRB_LINK           :: u32(6) << 10
TRB_ENABLE_SLOT    :: u32(9) << 10
TRB_DISABLE_SLOT   :: u32(10) << 10
TRB_ADDRESS_DEVICE :: u32(11) << 10
TRB_CONFIGURE      :: u32(12) << 10
TRB_EVALUATE       :: u32(13) << 10
TRB_RESET_ENDPOINT :: u32(14) << 10
TRB_STOP_ENDPOINT  :: u32(15) << 10
TRB_SET_DEQUEUE    :: u32(16) << 10
TRB_TRANSFER_EVENT :: u32(32) << 10
TRB_COMMAND_EVENT  :: u32(33) << 10
TRB_PORT_EVENT     :: u32(34) << 10
TRB_TYPE           :: u32(0x3F) << 10

// Bits of a TRB's control word. [spec:xhci-1.2#6.4.1] and [spec:xhci-1.2#6.4.4.1]
TRB_CYCLE     :: u32(1) << 0
TRB_TOGGLE    :: u32(1) << 1 // a link that flips the cycle bit
TRB_SHORT     :: u32(1) << 2 // interrupt on a short packet
TRB_INTERRUPT :: u32(1) << 5 // interrupt on completion
TRB_IMMEDIATE :: u32(1) << 6 // the data is in the TRB itself
TRB_IN        :: u32(1) << 16

ENDPOINT_HALTED :: u32(2) // the state in an endpoint context. [spec:xhci-1.2#6.2.3]

// [spec:xhci-1.2#6.4.5]
GONE       :: u8(0) // Invalid, which the controller never sends. We use it for a removed device
DONE       :: u8(1)
STALLED    :: u8(6)
DONE_SHORT :: u8(13)
NOT_ENABLED :: u8(11) // Slot Not Enabled Error
RING_STOPPED :: u8(24)

// [spec:xhci-1.2#4.11.1]
TRB :: struct #packed {
	param:   u64,
	status:  u32,
	control: u32,
}
#assert(size_of(TRB) == 16)

// [spec:xhci-1.2#6.5]
ERST_Entry :: struct #packed {
	ring_base: u64,
	ring_size: u32,
	reserved:  u32,
}
#assert(size_of(ERST_Entry) == 16)

// Capability registers. [spec:xhci-1.2#5.3]
HCSPARAMS1 :: u64(0x04)
HCSPARAMS2 :: u64(0x08)
HCCPARAMS  :: u64(0x10)
DBOFF      :: u64(0x14)
RTSOFF     :: u64(0x18)

// Operational registers. [spec:xhci-1.2#5.4]
USBCMD :: u64(0x00)
USBSTS :: u64(0x04)
PAGES  :: u64(0x08)
CRCR   :: u64(0x18)
DCBAAP :: u64(0x30)
CONFIG :: u64(0x38)
PORTSC :: u64(0x400) // 0x10 for each port, from port 1

// [spec:xhci-1.2#5.4.5]
COMMAND_ABORT   :: u32(1) << 2
COMMAND_RUNNING :: u32(1) << 3

// [spec:xhci-1.2#5.4.8]
PORT_CONNECTED :: u32(1) << 0
PORT_ENABLED   :: u32(1) << 1
PORT_RESET     :: u32(1) << 4
PORT_POWER     :: u32(1) << 9
PORT_COLD      :: u32(1) << 24 // Cold Attach Status: a device is there, but the link did not come up. [spec:xhci-1.2#4.19.8]
PORT_RESET_DONE :: u32(1) << 19 | u32(1) << 21 // warm reset, or any reset
PORT_WARM      :: u32(1) << 31 // a warm reset. [spec:xhci-1.2#4.19.5.1]
LINK_INACTIVE  :: u32(6) // the link states, bits 5 to 8, that only a warm reset ends
LINK_COMPLIANCE :: u32(10)
PORT_KEEP      :: u32(0x0E00_C3E0) // the bits that a write must preserve
PORT_NEW       :: u32(1) << 17 // the connection changed
PORT_CHANGES   :: u32(0x00FE_0000) // cleared by writing ones

// Registers of interrupter 0. [spec:xhci-1.2#5.5.2]
IMAN   :: u64(0x20)
IMOD   :: u64(0x24)
ERSTSZ :: u64(0x28)
ERSTBA :: u64(0x30)
ERDP   :: u64(0x38)
