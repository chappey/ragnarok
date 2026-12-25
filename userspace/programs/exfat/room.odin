package exfat

import "base:intrinsics"
import "lib:ipc"

// How much room there is. The bitmap is only read for it when somebody asks, and once: from then on whatever takes or
// frees a cluster counts as well. Services 3.10

g_free: struct {
	is_known: bool,
	clusters: u32,
}

room :: proc "contextless" (c: ^ipc.Fs_Channel) -> ipc.Fs_Error {
	if !g_free.is_known && !free_count() {
		return .Broken
	}
	bytes := u64(g_volume.cluster_bytes)
	c.size, c.offset, c.count = u64(g_volume.clusters) * bytes, u64(g_free.clusters) * bytes, u32(bytes)
	return .None
}

// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#715-allocation-bitmap
@(private="file")
free_count :: proc "contextless" () -> bool {
	caches_write() or_return // the last change to the bitmap may only be in memory
	bitmap_find() or_return
	clusters := u64(g_volume.clusters)
	bytes, taken := (clusters + 7) / 8, u64(0)
	for offset := u64(0); offset < bytes; offset += ipc.FILE_BYTES {
		part := int(min(bytes - offset, ipc.FILE_BYTES))
		if count := chain_read(&g_taken.bitmap, offset, 0, part) or_return; count != part {
			return false
		}
		if used := clusters - offset * 8; used < u64(part) * 8 && used % 8 != 0 { // the bits behind the last cluster mean nothing
			s.data.bytes[part - 1] &= 1 << (used % 8) - 1
		}
		bytes_clear(s.data.bytes[part:min(part + 8, ipc.FILE_BYTES)])
		for word in ([^]u64)(&s.data.bytes[0])[:(part + 7) / 8] {
			taken += intrinsics.count_ones(word)
		}
	}
	g_free = {true, u32(clusters - taken)}
	return true
}