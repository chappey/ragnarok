#+private
package usb

// USB Mass Storage Class Specification Overview 1.4, 2 (subclass) and 3 (protocol)
CLASS_MASS_STORAGE :: u8(8)
SUBCLASS_SCSI      :: u8(6)
PROTOCOL_BULK_ONLY :: u8(0x50)

// USB Mass Storage Class Bulk-Only Transport 1.0, 3.1 and 3.2
BULK_ONLY_RESET :: u8(0xFF)
GET_MAX_LUN     :: u8(0xFE)
LUNS_MOST       :: 16 // the number has 4 bits

// USB Mass Storage Class Bulk-Only Transport 1.0, 5.1
Command_Wrapper :: struct #packed {
	signature:     u32,
	tag:           u32,
	length:        u32, // of the data stage
	flags:         u8, // bit 7: the data goes to the host
	lun:           u8,
	command_bytes: u8,
	command:       [16]u8,
}
#assert(size_of(Command_Wrapper) == 31)
COMMAND_SIGNATURE :: u32(0x43425355)
DATA_IN           :: u8(0x80)

// USB Mass Storage Class Bulk-Only Transport 1.0, 5.2. A status of 0 passed, 1 failed.
Status_Wrapper :: struct #packed {
	signature: u32,
	tag:       u32,
	residue:   u32, // requested bytes that were not transferred
	status:    u8,
}
#assert(size_of(Status_Wrapper) == 13)
STATUS_SIGNATURE :: u32(0x53425355)
STATUS_PASSED    :: u8(0)
STATUS_FAILED    :: u8(1)

// Operation codes. SCSI Commands Reference Manual (Seagate 100293068) J, 3.53, 3.37, 3.6, 3.22,
// 3.16, 3.18, 3.23, 3.60, 3.62 and 3.51. The last three change a disk, and only block.write uses
// them. Drivers 6.2
TEST_UNIT_READY  :: u8(0x00)
REQUEST_SENSE    :: u8(0x03)
INQUIRY          :: u8(0x12)
READ_CAPACITY_10 :: u8(0x25)
READ_10          :: u8(0x28)
READ_16          :: u8(0x88)
SERVICE_ACTION   :: u8(0x9E) // with the next, READ CAPACITY (16)
READ_CAPACITY_16 :: u8(0x10)
WRITE_10         :: u8(0x2A)
WRITE_16         :: u8(0x8A)
SYNCHRONIZE_CACHE_10 :: u8(0x35)

SENSE_BYTES :: 18 // fixed format. SCSI Commands Reference Manual J, 2.4.1.2: the key is in the low half of byte 2
SENSE_FIXED :: u8(0x70) // byte 0 of a current error

// Sense keys. SCSI Commands Reference Manual J, 2.4.1.5
SENSE_NOT_READY :: u8(2) // for example, no medium
SENSE_ILLEGAL   :: u8(5) // also for an unsupported command, 2.1.1
SENSE_ATTENTION :: u8(6) // the medium may have changed, or the unit was reset
SENSE_UNKNOWN   :: u8(0xFF) // our own value: no sense data, or in an unsupported format

INQUIRY_BYTES :: 36 // SCSI Commands Reference Manual J, 3.6.2; the first byte is 0 for a disk

// SCSI Commands Reference Manual J, 3.16, 3.60 and 3.51
Block_Command_10 :: struct #packed {
	code:    u8,
	flags:   u8,
	lba:     u32be,
	group:   u8,
	blocks:  u16be,
	control: u8,
}
#assert(size_of(Block_Command_10) == 10)

// SCSI Commands Reference Manual J, 3.18 and 3.62
Block_Command_16 :: struct #packed {
	code:    u8,
	flags:   u8,
	lba:     u64be,
	blocks:  u32be,
	group:   u8,
	control: u8,
}
#assert(size_of(Block_Command_16) == 16)

// SCSI Commands Reference Manual J, 3.23.1
Capacity_Command_16 :: struct #packed {
	code:     u8,
	action:   u8,
	lba:      u64be,
	bytes:    u32be, // of the response
	reserved: u8,
	control:  u8,
}
#assert(size_of(Capacity_Command_16) == 16)

// SCSI Commands Reference Manual J, 3.22.2
Capacity_10 :: struct #packed {
	last_block: u32be, // all ones: use READ CAPACITY (16)
	block_size: u32be,
}
#assert(size_of(Capacity_10) == 8)

// SCSI Commands Reference Manual J, 3.23.2
Capacity_16 :: struct #packed {
	last_block: u64be,
	block_size: u32be,
	rest:       [20]u8,
}
#assert(size_of(Capacity_16) == 32)
