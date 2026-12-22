package fat

// The structures the FAT specification lays out on the disk.

// Microsoft FAT 1.02, "Boot Sector and BPB Structure"; from offset 36 on the FAT32 one.
@(private)
Boot_Sector :: struct #packed {
	jump:                [3]u8,
	oem_name:            [8]u8,
	bytes_per_sector:    u16,
	sectors_per_cluster: u8,
	reserved_sectors:    u16,
	fats:                u8,
	root_entries:        u16,
	total_sectors_16:    u16,
	media:               u8,
	fat_sectors_16:      u16,
	sectors_per_track:   u16,
	heads:               u16,
	hidden_sectors:      u32,
	total_sectors_32:    u32,
	fat_sectors_32:      u32,
	flags:               u16,
	version:             u16,
	root_cluster:        u32,
	info_sector:         u16,
	backup_sector:       u16,
	unused:              [458]u8, // the boot code and what only it reads
	signature:           u16,
}
#assert(offset_of(Boot_Sector, total_sectors_32) == 32)
#assert(offset_of(Boot_Sector, root_cluster) == 44)
#assert(offset_of(Boot_Sector, signature) == 510)
#assert(size_of(Boot_Sector) == 512)

@(private)
BOOT_SIGNATURE :: 0xAA55
@(private)
FLAGS_ONE_FAT :: 0x80 // only the table that the low 4 bits number is kept up to date
@(private)
CLUSTERS_LEAST :: 65525 // Microsoft FAT 1.02, "FAT Type Determination": fewer is FAT12 or FAT16

// Microsoft FAT 1.02, "FAT Data Structure"
@(private)
ENTRY_MASK :: u32(0x0FFF_FFFF) // the top 4 bits are reserved
@(private)
ENTRY_BAD :: u32(0x0FFF_FFF7)
@(private)
ENTRY_END :: u32(0x0FFF_FFF8) // this and above end a chain

// Microsoft FAT 1.02, "FAT 32 Byte Directory Entry Structure"
@(private)
Dir_Entry :: struct #packed {
	name:          [11]u8,
	attributes:    u8,
	unused:        [8]u8,
	cluster_high:  u16,
	written:       [2]u16,
	cluster_low:   u16,
	size:          u32,
}
#assert(offset_of(Dir_Entry, cluster_high) == 20)
#assert(offset_of(Dir_Entry, cluster_low) == 26)
#assert(size_of(Dir_Entry) == 32)

@(private)
NAME_END :: 0x00 // this entry and all after it are free
@(private)
NAME_DELETED :: 0xE5
@(private)
ATTR_VOLUME_ID :: u8(0x08)
@(private)
ATTR_DIRECTORY :: u8(0x10)
@(private)
DIR_ENTRIES_MOST :: 65536 // Microsoft FAT 1.02, "Other Notes Relating to FAT Directories"

// Microsoft FAT 1.03 (1.02 leaves long names out), "FAT Long Directory Entries"
@(private)
Long_Entry :: struct #packed {
	order:      u8,
	name1:      [5]u16,
	attributes: u8,
	type:       u8,
	checksum:   u8,
	name2:      [6]u16,
	cluster:    u16,
	name3:      [2]u16,
}
#assert(offset_of(Long_Entry, name2) == 14)
#assert(offset_of(Long_Entry, name3) == 28)
#assert(size_of(Long_Entry) == 32)

@(private)
ATTR_LONG_NAME :: u8(0x0F)
@(private)
ATTR_LONG_NAME_MASK :: u8(0x3F)
@(private)
ORDER_LAST :: u8(0x40) // on the entry of a set that comes first on the disk
@(private)
LONG_UNITS :: 13 // characters in one entry
NAME_BYTES_MOST :: 255 // Microsoft FAT 1.03, "Name Limits and Character Sets"
