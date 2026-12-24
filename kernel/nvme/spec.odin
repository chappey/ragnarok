#+private
package nvme

// NVMe Base 2.4, 5 (Figure 143, the opcodes of admin commands)
ADMIN_CREATE_SQ    :: u8(0x01)
ADMIN_CREATE_CQ    :: u8(0x05)
ADMIN_IDENTIFY     :: u8(0x06)
ADMIN_SET_FEATURES :: u8(0x09)

// NVMe NVM Command Set 1.3, 3.3; Flush is in NVMe Base 2.4
IO_READ :: u8(0x02)
IO_WRITE :: u8(0x01)
IO_FLUSH :: u8(0x00)

IDENTIFY_NAMESPACE  :: u32(0x00) // CNS. NVMe Base 2.4, 5.2.14
IDENTIFY_CONTROLLER :: u32(0x01)
FEATURE_QUEUES      :: u32(0x07) // NVMe Base 2.4, 5.2.30.1.5

// NVMe Base 2.4, 3.1.4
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

DOORBELLS :: u64(0x1000) // NVMe PCIe Transport 1.4, 3.1.2

PAGE :: u64(4096) // the memory page size we set in CC.MPS

// NVMe Base 2.4, 4.1.1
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

// NVMe Base 2.4, 4.2.1
CQE :: struct #packed {
	dw0:    u32,
	dw1:    u32,
	sq_hd:  u16,
	sq_id:  u16,
	cid:    u16,
	status: u16, // bit 0 = Phase Tag (P), bits 1..15 = Status Code
}
#assert(size_of(CQE) == 16)
#assert(offset_of(CQE, status) == 14)
