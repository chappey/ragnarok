#+vet !unused-procedures
package lib_fat

// Reading along the chains of clusters of FAT, which exFAT has too. Drivers 10.4

// Where the clusters of a volume are. Sector numbers count from its start, in its own sectors.
Heap :: struct {
	sector_size:   u32,
	cluster_bytes: u32,
	heap_start:    u64, // the sector of cluster 2
	clusters:      u32, // numbered 2 to clusters + 1
}

// The clusters of a file or directory, and the place of a reader in them.
Chain :: struct {
	first:      u32, // cluster
	contiguous: bool, // of exFAT: they follow each other, and the table does not have them
	// The cluster last found, so that reading on does not walk the chain from the start.
	at_index:   u32,
	at_cluster: u32, // 0: none
	mark:       u32, // a cluster passed earlier: meeting it again is a loop
}

// The cluster that follows in the table, or 0 where a chain ends. False for anything else: free, bad or outside the volume.
Table_Next :: #type proc "contextless" (cluster: u32) -> (next: u32, ok: bool)

Chain_Disk :: struct {
	heap:         ^Heap,
	table_next:   Table_Next,
	sectors_read: proc "contextless" (first: u64, count: u32, into: int) -> bool, // waits until they are at `into` in `bytes`
	bytes:        []u8,
	sector_at:    int, // where in `bytes` there is room for one sector
}

// The first sector of a cluster.
cluster_sector :: proc "contextless" (h: ^Heap, cluster: u32) -> u64 {
	return h.heap_start + u64(cluster - 2) * u64(h.cluster_bytes / h.sector_size)
}

// The cluster that is number `index` of the chain; 0 if it ends before that.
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
		// A loop: the mark moves up at every power of two, so one of any length comes back to it.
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

// Brings `length` bytes of the chain to `into` in the memory of the disk, less only where it ends.
// What is not a whole sector passes through `sector_at`, where a single sector may also stay.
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
		// A disk can only write at multiples of 512, so behind a part of a sector the rest lands a little further on, where
		// there still is room, and moves up.
		to := (into + count + 511) &~ 511
		whole := (into + length - to) / sector_size * sector_size
		if skip != 0 || whole <= 0 {
			d.sectors_read(sector, 1, d.sector_at) or_return
			count += copy(d.bytes[into + count:into + length], d.bytes[d.sector_at + skip:][:sector_size - skip])
			continue
		}
		// With as many clusters behind it as follow each other on the disk, as each command takes about as long. The place in
		// the chain, which is only walked forwards, is never beyond what comes next: it stops there, or at the end of these.
		run := cluster_size - within
		for ; run < whole; run += cluster_size {
			index += 1
			next, good := chain_cluster(d.heap, d.table_next, c, index)
			if !good || next != cluster + 1 { // the next round says what is wrong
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
