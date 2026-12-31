#+private
package pci

// Registers and structures of the AMD IOMMU specification, 48882, revision 3.11.

// [spec:amd-iommu-3.11#3.4.1]
DEVICE_TABLE   :: 0x0000
COMMAND_BASE   :: 0x0008
EVENT_BASE     :: 0x0010
CONTROL        :: 0x0018
FEATURES       :: 0x0030
COMMAND_TAIL   :: 0x2008
EVENT_HEAD     :: 0x2010
EVENT_TAIL     :: 0x2018
IOMMU_STATUS   :: 0x2020
IOMMU_BYTES    :: u64(0x4000)
LENGTH_256     :: u64(8) << 56 // for the command buffer and the event log: 256 entries in a page
CONTROL_ON     :: u64(1) << 12 | 1 << 3 | 1 << 2 | 1 << 0 // commands, event interrupt, event log, all
CONTROL_LOG    :: u64(1) << 2 // the event log alone
FEATURE_ALL    :: u64(1) << 6 // IASup: knows INVALIDATE_ALL
STATUS_FULL    :: u64(1) << 0 // EventOverflow
STATUS_EVENTS  :: u64(1) << 1 | STATUS_FULL // EventLogInt as well; both cleared by ones
STATUS_LOGGING :: u32(1) << 3 // EventLogRun

// [spec:amd-iommu-3.11#2.2.2.1]. Entries are indexed by bus, slot and function in 16 bits.
Device_Entry :: struct #align (32) {
	pages:  u64,
	domain: u64,
	rest:   [2]u64, // interrupt remapping, off while zero
}
#assert(size_of(Device_Entry) == 32)
DEVICE_ENTRIES :: 1 << 16
ENTRY_VALID    :: u64(1) << 1 | 1 << 0 // TV and V: translate, with the levels in bits 9 to 11

// [spec:amd-iommu-3.11#2.2.3], the bits that differ from the CPU's page tables
IO_PRESENT   :: u64(1) << 0
IO_ACCESS    :: u64(1) << 62 | 1 << 61 // write and read; also in a Device_Entry
IO_LEVELS    :: 4 // 48 bits of address
IO_ADDRESS   :: u64(0x000F_FFFF_FFFF_F000)

// 2.4. Codes are in bits 60 to 63 of the first word.
COMPLETION_WAIT  :: u64(1) << 60 | 1 // with a store. [spec:amd-iommu-3.11#2.4.1]
INVALIDATE_ENTRY :: u64(2) << 60 // [spec:amd-iommu-3.11#2.4.2]
INVALIDATE_PAGES :: u64(3) << 60 // [spec:amd-iommu-3.11#2.4.3]
INVALIDATE_ALL   :: u64(8) << 60 // [spec:amd-iommu-3.11#2.4.8]
EVERY_PAGE       :: u64(0x7FFF_FFFF_FFFF_F003) // the second word of INVALIDATE_PAGES

EVENT_PAGE_FAULT :: 2 // bits 60 to 63 of its first word. [spec:amd-iommu-3.11#2.5.3]

BLOCK_HARDWARE :: 0x10 // IVHD type 10h. The other types have the same layout up to the address. [spec:amd-iommu-3.11#5.2.2.1]
