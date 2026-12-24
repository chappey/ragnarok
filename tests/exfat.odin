package tests

import "core:slice"
import "core:testing"
import "../userspace/programs/exfat"

// A boot sector that is taken describes a volume that is within its disk.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#31-main-and-backup-boot-sector-sub-regions
@(test)
exfat_checks_the_boot_sector :: proc(t: ^testing.T) {
	SECTORS  :: 1 << 16
	CLUSTERS :: (SECTORS - 256) / 8
	good := exfat.Boot_Sector {
		volume_length = SECTORS, fat_offset = 128, fat_length = 64 + 1, heap_offset = 256, clusters = CLUSTERS, root_cluster = 4, revision = 0x100,
		sector_shift = 9, cluster_shift = 3, fats = 1, signature = 0xAA55,
	}
	copy(good.name[:], "EXFAT   ")
	v: exfat.Volume
	testing.expect(t, exfat.volume_check(&v, &good, SECTORS, false))
	testing.expect(t, v.clusters == CLUSTERS && v.cluster_bytes == 4096 && v.root == 4)
	testing.expect(t, !exfat.volume_check(&v, &good, SECTORS - 1, false))
	dice: Dice
	for _ in 0 ..< 200_000 {
		b := good
		damage(&dice, slice.bytes_from_ptr(&b, 113)[64:])
		if b.sector_shift != 9 { // whoever asks has compared it with that of the disk
			continue
		}
		if exfat.volume_check(&v, &b, SECTORS, b.flags & 1 != 0) {
			end := v.heap_start + u64(v.clusters) * u64(v.cluster_bytes / v.sector_size)
			is_good := end <= SECTORS && v.table_start < v.heap_start && v.root >= 2 && v.root <= v.clusters + 1
			testing.expectf(t, is_good, "%v from %v", v, b)
		}
	}
}
