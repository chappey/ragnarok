#+vet !unused-procedures
package lib_fat

// Reading files and directories, which are chains of clusters. FAT and exFAT share this. Drivers 10.4 [doc:drivers#10]

// Where the clusters of a volume are. Sector numbers count from the start of the volume, in units of sector_size.
Heap :: struct {
	sector_size:   u32,
	cluster_bytes: u32,
	heap_start:    u64, // the first sector of cluster 2
	clusters:      u32, // how many there are. They have the numbers 2 to clusters + 1
}

// The clusters of a file or directory, and the current position in them
Chain :: struct {
	first:      u32, // cluster
	contiguous: bool, // only on exFAT: the clusters are consecutive, and not in the allocation table
	// The cluster found last, so that reading on does not start again from the beginning
	at_index:   u32,
	at_cluster: u32, // 0: none yet
	mark:       u32, // an earlier cluster of the chain. Finding it again means that the chain is a loop
}

// Looks up the next cluster of a chain in the allocation table, or 0 at its end. Not ok if the entry is invalid: free, bad or
// outside the volume.
Table_Next :: #type proc "contextless" (cluster: u32) -> (next: u32, ok: bool)

Chain_Disk :: struct {
	heap:         ^Heap,
	table_next:   Table_Next,
	sectors_read: proc "contextless" (first: u64, count: u32, into: int) -> bool, // reads to the offset `into` in `bytes`, and waits
	bytes:        []u8, // memory that the disk can write to
	sector_at:    int, // the offset of a buffer for one sector in `bytes`
}

// The first sector of a cluster
cluster_sector :: proc "contextless" (h: ^Heap, cluster: u32) -> u64 {
	return h.heap_start + u64(cluster - 2) * u64(h.cluster_bytes / h.sector_size)
}

// Finds the cluster at `index` in a chain, or 0 if the chain is shorter. Not ok if the chain is damaged.
// https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#6342-nofatchain-field
chain_cluster :: proc "contextless" (h: ^Heap, table_next: Table_Next, c: ^Chain, index: u64) -> (cluster: u32, ok: bool) {
	last := u64(h.clusters) + 1
	if c.first < 2 || u64(c.first) > last {
		return
	}
	if c.contiguous {
		at := u64(c.first) + index
		return u32(at), at <= last
	}
	if c.at_cluster == 0 || index < u64(c.at_index) {
		c.at_index, c.at_cluster, c.mark = 0, c.first, c.first
	}
	for u64(c.at_index) < index {
		next := table_next(c.at_cluster) or_return
		if next == 0 {
			return 0, true
		}
		// Detect loops: `mark` moves to the current cluster at each power of two, so a loop of any length gets back to it.
		if next == c.mark || c.at_index + 1 >= h.clusters {
			return
		}
		c.at_index += 1
		c.at_cluster = next
		if c.at_index & (c.at_index - 1) == 0 {
			c.mark = next
		}
	}
	return c.at_cluster, true
}

// Reads `length` bytes from a chain to the offset `into` in `d.bytes`. `count` is only less if the chain ends before that. Parts of
// a sector go through the buffer at `sector_at`, which may also be `into` when reading a single sector.
chain_read :: proc "contextless" (d: Chain_Disk, c: ^Chain, offset: u64, into, length: int) -> (count: int, ok: bool) {
	sector_size, cluster_size := int(d.heap.sector_size), int(d.heap.cluster_bytes)
	for count < length {
		at := offset + u64(count)
		index := at / u64(cluster_size)
		cluster := chain_cluster(d.heap, d.table_next, c, index) or_return
		if cluster == 0 {
			break
		}
		within := int(at % u64(cluster_size))
		sector := cluster_sector(d.heap, cluster) + u64(within / sector_size)
		skip := within % sector_size
		// A disk can only write to multiples of 512. After a partial sector the target is not aligned, so read to the next
		// multiple of 512, and then move the data down.
		to := (into + count + 511) &~ 511
		whole := (into + length - to) / sector_size * sector_size
		if skip != 0 || whole <= 0 {
			d.sectors_read(sector, 1, d.sector_at) or_return
			count += copy(d.bytes[into + count:into + length], d.bytes[d.sector_at + skip:][:sector_size - skip])
			continue
		}
		// Read as many consecutive clusters as possible with one command, as the time per command hardly depends on its size.
		// This moves the position of the chain at most to the cluster that is needed next, so no part is walked twice.
		run := cluster_size - within
		for ; run < whole; run += cluster_size {
			index += 1
			next, good := chain_cluster(d.heap, d.table_next, c, index)
			if !good || next != cluster + 1 { // the next iteration returns the error, if it is one
				break
			}
			cluster = next
		}
		run = min(run, whole)
		d.sectors_read(sector, u32(run / sector_size), to) or_return
		if to != into + count {
			copy(d.bytes[into + count:], d.bytes[to:][:run])
		}
		count += run
	}
	return count, true
}
