#+private
package nvme

// [spec:nvme-base-2.4#5] (Figure 143, the opcodes of admin commands)
ADMIN_CREATE_SQ    :: u8(0x01)
ADMIN_GET_LOG_PAGE :: u8(0x02)
ADMIN_CREATE_CQ    :: u8(0x05)
ADMIN_IDENTIFY     :: u8(0x06)
ADMIN_SET_FEATURES :: u8(0x09)

// [spec:nvme-cmd-1.3#3.3]; Flush is in [spec:nvme-base-2.4]
IO_READ :: u8(0x02)
IO_WRITE :: u8(0x01)
IO_FLUSH :: u8(0x00)

IDENTIFY_NAMESPACE  :: u32(0x00) // CNS. [spec:nvme-base-2.4#5.2.14]
IDENTIFY_CONTROLLER :: u32(0x01)
FEATURE_QUEUES      :: u32(0x07) // [spec:nvme-base-2.4#5.2.30.1.5]

LOG_HEALTH :: u32(0x02) // LID. [spec:nvme-base-2.4#5.2.13.1.3]

// [spec:nvme-base-2.4#3.1.4]
CAP  :: u64(0x00)
CC   :: u64(0x14)
CSTS :: u64(0x1C)
AQA  :: u64(0x24)
ASQ  :: u64(0x28)
ACQ  :: u64(0x30)

CSTS_FATAL :: u32(1 << 1) // CFS

CC_SHUTDOWN        :: u32(3 << 14) // SHN
CC_SHUTDOWN_NORMAL :: u32(1 << 14)
CSTS_SHUTDOWN      :: u32(3 << 2) // SHST
CSTS_SHUTDOWN_DONE :: u32(2 << 2)

DOORBELLS :: u64(0x1000) // [spec:nvme-pcie-1.4#3.1.2]

// SMART / Health Information, over the lifetime of the controller. [spec:nvme-base-2.4#5.2.13.1.3] (Figure 213)
Health_Log :: struct #packed {
	warnings:    u8, // Critical Warning
	kelvins:     u16, // Composite Temperature
	spare:       u8, // Available Spare in percent, and its threshold
	spare_least: u8,
	used:        u8, // Percentage Used of the rated endurance; may exceed 100
	_:           [26]u8,
	read:        u128, // in units of 1000 * 512 bytes
	written:     u128,
	_:           [3]u128, // read commands, write commands, busy time
	starts:      u128,
	hours:       u128,
	power_cuts:  u128, // Unexpected Power Losses
	errors:      u128, // Media and Data Integrity Errors
	_:           [336]u8,
}
#assert(size_of(Health_Log) == 512)
#assert(offset_of(Health_Log, written) == 48 && offset_of(Health_Log, starts) == 112 && offset_of(Health_Log, errors) == 160)

PAGE :: u64(4096) // the memory page size we set in CC.MPS

// [spec:nvme-base-2.4#4.1.1]
SQE :: struct #packed {
	opcode: u8,
	flags:  u8,
	cid:    u16,
	nsid:   u32,
	rsvd:   u64,
	mptr:   u64,
	prp1:   u64,
	prp2:   u64,
	cdw10:  u32,
	cdw11:  u32,
	cdw12:  u32,
	cdw13:  u32,
	cdw14:  u32,
	cdw15:  u32,
}
#assert(size_of(SQE) == 64)

// [spec:nvme-base-2.4#4.2.1]
CQE :: struct #packed {
	dw0:    u32,
	dw1:    u32,
	sq_hd:  u16,
	sq_id:  u16,
	cid:    u16,
	status: u16, // bit 0 = Phase Tag (P), bits 1..15 = Status
}

STATUS_NO_RETRY :: u16(1 << 14) // DNR, in the Status without the tag. [spec:nvme-base-2.4#4.2.3]
#assert(size_of(CQE) == 16)
#assert(offset_of(CQE, status) == 14)
