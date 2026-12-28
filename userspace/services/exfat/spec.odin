package exfat

// The structures the exFAT specification lays out on the disk.

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#31-main-and-backup-boot-sector-sub-regions
Boot_Sector :: struct #packed {
	jump:             [3]u8,
	name:             [8]u8,
	must_be_zero:     [53]u8,
	partition_offset: u64,
	volume_length:    u64, // sectors
	fat_offset:       u32,
	fat_length:       u32,
	heap_offset:      u32,
	clusters:         u32,
	root_cluster:     u32,
	serial:           u32,
	revision:         u16,
	flags:            u16,
	sector_shift:     u8,
	cluster_shift:    u8, // sectors per cluster
	fats:             u8,
	drive:            u8,
	percent_in_use:   u8,
	unused:           [397]u8, // reserved bytes and the boot code
	signature:        u16,
}
#assert(offset_of(Boot_Sector, volume_length) == 72)
#assert(offset_of(Boot_Sector, root_cluster) == 96)
#assert(offset_of(Boot_Sector, flags) == 106)
#assert(offset_of(Boot_Sector, percent_in_use) == 112)
#assert(offset_of(Boot_Sector, signature) == 510)
#assert(size_of(Boot_Sector) == 512)

FILE_SYSTEM_NAME :: "EXFAT   "
BOOT_SIGNATURE :: 0xAA55
FLAGS_ACTIVE_FAT :: 1 // the second table is the one in use
FLAGS_DIRTY :: 2
CLUSTERS_MOST :: u32(0xFFFF_FFF5) // https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#319-clustercount-field

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#3-main-and-backup-boot-regions
BOOT_REGION_SECTORS :: 12 // the last one repeats the checksum of the others
BACKUP_REGION_AT :: 12 // sectors

ENTRY_END :: u32(0xFFFF_FFFF) // https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#413-fatentry2--fatentryclustercount1-fields

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#62-generic-directoryentry-template
ENTRY_BYTES :: 32
TYPE_IN_USE :: u8(0x80)
TYPE_SECONDARY :: u8(0x40)
TYPE_BENIGN :: u8(0x20)
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#7-directory-entry-definitions
TYPE_END :: u8(0x00)
TYPE_BITMAP :: u8(0x81)
TYPE_UPCASE :: u8(0x82)
TYPE_LABEL :: u8(0x83) // the last critical primary one of the root
TYPE_FILE :: u8(0x85)
TYPE_STREAM :: u8(0xC0)
TYPE_NAME :: u8(0xC1)
DIR_BYTES_MOST :: u64(256) << 20 // https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#95-directory-size-limits

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#74-file-directory-entry
File_Entry :: struct #packed {
	type:       u8,
	secondary:  u8, // entries that follow and belong to it
	checksum:   u16,
	attributes: u16,
	reserved1:  u16,
	created:    u32,
	modified:   u32,
	accessed:   u32,
	created_10ms, modified_10ms: u8,
	created_zone, modified_zone, accessed_zone: u8,
	reserved2:  [7]u8,
}
#assert(offset_of(File_Entry, attributes) == 4)
#assert(offset_of(File_Entry, accessed_zone) == 24)
#assert(size_of(File_Entry) == ENTRY_BYTES)
UTC :: u8(0x80) // a zone that is known and 0
ATTR_READ_ONLY :: u16(0x01)
ATTR_ARCHIVE :: u16(0x20)
ATTR_DIRECTORY :: u16(0x10)

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#76-stream-extension-directory-entry
Stream_Entry :: struct #packed {
	type:        u8,
	flags:       u8,
	reserved1:   u8,
	name_length: u8, // UTF-16 code units
	name_hash:   u16,
	reserved2:   u16,
	valid_bytes: u64, // ValidDataLength: what lies beyond reads as zeroes
	reserved3:   u32,
	first:       u32,
	bytes:       u64,
}
#assert(offset_of(Stream_Entry, valid_bytes) == 8)
#assert(offset_of(Stream_Entry, first) == 20)
#assert(size_of(Stream_Entry) == ENTRY_BYTES)
FLAG_ALLOCATION :: u8(0x01) // it can have clusters
FLAG_NO_FAT_CHAIN :: u8(0x02) // the clusters follow one another, and the table says nothing of them

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#77-file-name-directory-entry
Name_Entry :: struct #packed {
	type:  u8,
	flags: u8,
	units: [NAME_ENTRY_UNITS]u16,
}
NAME_ENTRY_UNITS :: 15
NAME_UNITS_MOST :: 255 // https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#763-namelength-field
#assert(size_of(Name_Entry) == ENTRY_BYTES)

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#72-up-case-table-directory-entry
Upcase_Entry :: struct #packed {
	type:      u8,
	reserved1: [3]u8,
	checksum:  u32,
	reserved2: [12]u8,
	first:     u32,
	bytes:     u64,
}
#assert(offset_of(Upcase_Entry, first) == 20)
#assert(size_of(Upcase_Entry) == ENTRY_BYTES)
UPCASE_RUN :: u16(0xFFFF) // followed by how many characters are their own upper case
UPCASE_BYTES_MOST :: u64(4 * 0x10000) // every character in a run of one

// The checksums of the boot region, the up-case table and, 16 bits wide, entry sets and names.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#34-main-and-backup-boot-checksum-sub-regions
sum_32 :: proc "contextless" (sum: u32, byte: u8) -> u32 {
	return (sum >> 1 | sum << 31) + u32(byte)
}

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#633-setchecksum-field
sum_16 :: proc "contextless" (sum: u16, byte: u8) -> u16 {
	return (sum >> 1 | sum << 15) + u16(byte)
}

// Of an entry set, or the first entry of one. The two bytes of the checksum itself do not count.
set_sum :: proc "contextless" (set: []u8) -> (sum: u16) {
	for byte, i in set {
		if i != 2 && i != 3 {
			sum = sum_16(sum, byte)
		}
	}
	return
}
