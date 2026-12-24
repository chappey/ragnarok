package tests

import "core:slice"
import "core:testing"
import "../userspace/lib/ipc"
import "../userspace/programs/exfat"

// A disk that only has a root directory of a million clusters, which never ends. All entries are unused, but for one.
@(private="file")
g_endless: struct {
	reads:     int,
	upcase_at: u64, // the sector of the directory with that one
}

@(private="file")
endless_move :: proc "contextless" (op: ipc.Block_Op, first: u64, count: u32, at: int) -> bool {
	TABLE    :: 24
	HEAP     :: 1 << 14
	CLUSTERS :: 1 << 20
	if op != .Read || count != 1 {
		return false
	}
	g_endless.reads += 1
	into := exfat.s.data.bytes[at:][:512]
	if first < HEAP { // each cluster leads to one whose entry is in another sector of the table
		for &next, i in ([^]u32)(raw_data(into))[:128] {
			next = u32((int(first - TABLE) * 128 + i - 2 + 129) % CLUSTERS + 2)
		}
		return true
	}
	for &byte, i in into {
		byte = 0x05 if i % 32 == 0 else 0
	}
	if first - HEAP == g_endless.upcase_at {
		into[480] = exfat.TYPE_UPCASE
	}
	return true
}

// A hostile volume cannot keep the service, and init with it, reading for long before it is refused.
@(test)
exfat_gives_up_an_endless_root :: proc(t: ^testing.T) {
	exfat.s = new(ipc.Block_Channel)
	defer free(exfat.s)
	exfat.s.block_size = 512
	exfat.g_move = endless_move
	defer exfat.g_move = ipc.block_move

	look :: proc(upcase_at: u64) -> bool {
		exfat.g_volume = {sector_size = 512, cluster_bytes = 512, table_start = 24, heap_start = 1 << 14, clusters = 1 << 20, root = 2}
		g_endless = {upcase_at = upcase_at}
		return exfat.root_entry_find(exfat.TYPE_UPCASE) != nil
	}
	SECTORS :: exfat.ROOT_LOOK_MOST / 512
	testing.expect(t, !look(max(u64)))
	testing.expectf(t, g_endless.reads <= 2 * int(SECTORS), "%d reads", g_endless.reads)
	testing.expect(t, !exfat.upcase_open())
	testing.expect(t, look(129 * 3), "an entry in the fourth cluster is found")
	testing.expect(t, look(129 * (SECTORS - 1)), "and in the last one that is looked at")
	testing.expect(t, !look(129 * SECTORS))
}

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
