#+vet !unused-procedures
// What FAT is like on a disk, after Microsoft FAT 1.03, for whoever reads a volume, or writes one with FAT32. Services 73
package lib_fat

// Microsoft FAT 1.03, "Boot Sector and BPB Structure"; from offset 36 on the FAT32 one, as FAT12 and FAT16 have nothing there
// that is needed.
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

BOOT_SIGNATURE :: 0xAA55
FLAGS_ONE_FAT :: 0x80 // only the table that the low 4 bits number is kept up to date

// Microsoft FAT 1.03, "FAT Type Determination": only the count of clusters decides which one it is.
Kind :: enum u8 {
	Fat32,
	Fat16, // with fewer than CLUSTERS_LEAST
	Fat12, // with fewer than CLUSTERS_LEAST_16
}
CLUSTERS_LEAST    :: 65525
CLUSTERS_LEAST_16 :: 4085

// Microsoft FAT 1.03, "FAT Data Structure"
ENTRY_MASK :: u32(0x0FFF_FFFF) // the top 4 bits are reserved
ENTRY_BAD :: u32(0x0FFF_FFF7)
ENTRY_END :: u32(0x0FFF_FFF8) // this and above end a chain. FAT16 and FAT12 have the last 16 and 12 bits of these

// Microsoft FAT 1.03, "FAT 32 Byte Directory Entry Structure"
Dir_Entry :: struct #packed {
	name:          [11]u8,
	attributes:    u8,
	unused:        [8]u8,
	cluster_high:  u16,
	written_time:  u16,
	written_date:  u16,
	cluster_low:   u16,
	size:          u32,
}
#assert(offset_of(Dir_Entry, cluster_high) == 20)
#assert(offset_of(Dir_Entry, written_time) == 22)
#assert(offset_of(Dir_Entry, cluster_low) == 26)
#assert(size_of(Dir_Entry) == 32)

NAME_END :: 0x00 // this entry and all after it are free
NAME_DELETED :: 0xE5
NAME_E5 :: 0x05 // as the first character of a name: 0xE5, which is one of Japanese
ATTR_VOLUME_ID :: u8(0x08)
ATTR_DIRECTORY :: u8(0x10)
DIR_ENTRIES_MOST :: 65536 // Microsoft FAT 1.03, "Other Notes Relating to FAT Directories"

// Microsoft FAT 1.03, "FAT Long Directory Entries"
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

ATTR_LONG_NAME :: u8(0x0F)
ATTR_LONG_NAME_MASK :: u8(0x3F)
ORDER_LAST :: u8(0x40) // on the entry of a set that comes first on the disk
LONG_UNITS :: 13 // characters in one entry

SECTOR_BYTES_MOST  :: 4096
CLUSTER_BYTES_MOST :: 64 * 1024 // that any system allows. Microsoft FAT 1.03, "Boot Sector and BPB Structure"

// Sector numbers count from the start of the volume, in the volume's sectors.
Volume :: struct {
	sector_size:     u32,
	cluster_sectors: u32,
	table_start:     u32, // of the allocation table in use
	data_start:      u32, // of cluster 2
	clusters:        u32, // numbered 2 to clusters + 1
	root:            u32, // cluster, of FAT32
	kind:            Kind,
	root_start:      u32, // the root of the others is in no cluster, but in sectors of its own
	root_entries:    u32, // 0: FAT32
}

// Fills in the layout of `v` if every number of the boot sector makes sense.
// Microsoft FAT 1.03, "FAT Data Structure" and "FAT Type Determination"
volume_check :: proc "contextless" (v: ^Volume, b: ^Boot_Sector, block_size: u32, blocks: u64) -> bool {
	sector := u32(b.bytes_per_sector)
	spc := u32(b.sectors_per_cluster)
	if b.signature != BOOT_SIGNATURE || b.fats == 0 || b.reserved_sectors == 0 || (b.media != 0xF0 && b.media < 0xF8) ||
	   sector < 512 || sector > SECTOR_BYTES_MOST || sector & (sector - 1) != 0 || sector < block_size || sector % block_size != 0 ||
	   spc == 0 || spc & (spc - 1) != 0 || spc > CLUSTER_BYTES_MOST / sector {
		return false
	}
	// What tells FAT32 apart from the others, and all of them from other things with this signature, NTFS among them.
	is_32 := b.fat_sectors_16 == 0
	if is_32 != (b.root_entries == 0) || is_32 && b.total_sectors_16 != 0 {
		return false
	}
	total := u64(b.total_sectors_16) if b.total_sectors_16 != 0 else u64(b.total_sectors_32)
	fat_sectors := u64(b.fat_sectors_32) if is_32 else u64(b.fat_sectors_16)
	root_start := u64(b.reserved_sectors) + u64(b.fats) * fat_sectors
	data_start := root_start + (u64(b.root_entries) * size_of(Dir_Entry) + u64(sector) - 1) / u64(sector)
	if data_start >= total || total * u64(sector / block_size) > blocks {
		return false
	}
	clusters := (total - data_start) / u64(spc)
	kind := Kind.Fat32 if clusters >= CLUSTERS_LEAST else .Fat16 if clusters >= CLUSTERS_LEAST_16 else .Fat12
	bits := u64(32) if kind == .Fat32 else 16 if kind == .Fat16 else 12
	if clusters == 0 || is_32 != (kind == .Fat32) || ((clusters + 2) * bits + 7) / 8 > fat_sectors * u64(sector) {
		return false
	}
	table := u32(0) // the number of the one in use
	if is_32 {
		if clusters + 1 >= u64(ENTRY_BAD) || // the last cluster's number stays below the bad mark
		   b.version != 0 || (b.flags & FLAGS_ONE_FAT != 0 && b.flags & 0x0F >= u16(b.fats)) ||
		   (b.info_sector >= b.reserved_sectors && b.info_sector != 0xFFFF) ||
		   (b.backup_sector >= b.reserved_sectors && b.backup_sector != 0xFFFF) ||
		   b.root_cluster < 2 || u64(b.root_cluster) > clusters + 1 {
			return false
		}
		table = u32(b.flags & 0x0F) if b.flags & FLAGS_ONE_FAT != 0 else 0
	}
	v^ = {
		sector_size = sector, cluster_sectors = spc, clusters = u32(clusters), kind = kind,
		table_start = u32(b.reserved_sectors) + table * u32(fat_sectors), data_start = u32(data_start),
		root = b.root_cluster if is_32 else 0, root_start = u32(root_start), root_entries = u32(b.root_entries),
	}
	return true
}
