package update

import "lib:fat"
import "lib:fmt"
import "lib:ipc"

// Where a file of the new system is read from: the folder that it was brought to, or, if it is not there, the system that
// runs. Neither is trusted: whoever reads here compares the hash. Services 73.8

Source :: struct {
	size, at:  u64,
	is_staged: bool,
	cluster:   u32, // the next one, if we read the volume ourselves
}

source_open :: proc "contextless" (path: string) -> (s: Source, error: ipc.Fs_Error) {
	s.size, error = staged_open(path)
	if error != .Not_Found {
		s.is_staged = true
		return
	}
	if ipc.g_block != nil {
		return running_find(path)
	}
	if ipc.fs_call(&g_running, .Open, path) != .None || g_running.channel.is_directory {
		return {}, .Not_Found
	}
	return {size = g_running.channel.size}, .None
}

// The next bytes, in memory of the caller: as many as fit, or up to the end of the file. Never none.
source_read :: proc "contextless" (s: ^Source, into: []u8) -> (data: []u8, error: ipc.Fs_Error) {
	wanted := int(min(s.size - s.at, u64(len(into))))
	if !s.is_staged && ipc.g_block != nil {
		running_read(s, into, wanted) or_return
		data = into[:wanted]
	} else {
		shared := ipc.fs_read(&g_staged if s.is_staged else &g_running, s.at, wanted) or_return
		data = into[:copy(into, shared)]
	}
	if len(data) == 0 {
		return nil, .Broken
	}
	s.at += u64(len(data))
	return
}

staged_open :: proc "contextless" (path: string) -> (bytes: u64, error: ipc.Fs_Error) {
	name: [ipc.NAME_BYTES_MOST]u8
	count := copy(name[:], path)
	for &c in name[:count] {
		c = '+' if c == '/' else c
	}
	ipc.fs_call(&g_staged, .Open, string(name[:count])) or_return
	if g_staged.channel.is_directory {
		return 0, .Not_Found
	}
	return g_staged.channel.size, .None
}

// -- The volume that is being changed --

/*
While we write, the volume has no service, so we read it ourselves, with the table that the replacer has in memory. It
never gives a cluster that something leads to to a new file, so the old files are whole until it commits.
Microsoft FAT 1.03, "FAT 32 Byte Directory Entry Structure" and "FAT Long Directory Entries"
*/

g_folder: [fat.CLUSTER_BYTES_MOST]u8 // one cluster of a folder

running_find :: proc "contextless" (path: string) -> (s: Source, error: ipc.Fs_Error) {
	rest := path
	entry := fat.Dir_Entry{attributes = fat.ATTR_DIRECTORY}
	at := g_replacer.volume.root
	for name in ipc.path_next(&rest) {
		if entry.attributes & fat.ATTR_DIRECTORY == 0 {
			return {}, .Not_Found
		}
		entry = entry_find(at, name) or_return
		at = u32(entry.cluster_high) << 16 | u32(entry.cluster_low)
	}
	if entry.attributes & fat.ATTR_DIRECTORY != 0 {
		return {}, .Not_Found
	}
	return {size = u64(entry.size), cluster = at}, .None
}

// The entry of a name in the folder that begins at a cluster.
entry_find :: proc "contextless" (folder: u32, name: string) -> (found: fat.Dir_Entry, error: ipc.Fs_Error) {
	cluster_bytes := int(g_replacer.volume.cluster_sectors) * fat.SECTOR
	long: fat.Long_Name // in front of the next entry
	at := folder
	for seen := 0; seen < fat.DIR_ENTRIES_MOST && at < fat.ENTRY_BAD; {
		if !cluster_is_good(at) {
			return {}, .Broken
		}
		if !move(nil, false, cluster_sector(at), g_folder[:cluster_bytes]) {
			return {}, .Broken
		}
		for &entry in ([^]fat.Dir_Entry)(&g_folder)[:cluster_bytes / size_of(fat.Dir_Entry)] {
			seen += 1
			if entry.name[0] == fat.NAME_END {
				return {}, .Not_Found
			}
			if entry.name[0] == fat.NAME_DELETED {
				fat.long_forget(&long)
				continue
			}
			if entry.attributes & fat.ATTR_LONG_NAME_MASK == fat.ATTR_LONG_NAME {
				fat.long_add(&long, (^fat.Long_Entry)(&entry))
				continue
			}
			text: [fat.NAME_UNITS_MOST]u8
			has := fat.name_ascii(&long, entry.name, &text)
			if entry.attributes & fat.ATTR_VOLUME_ID == 0 && fmt.equal_fold(has, name) {
				return entry, .None
			}
		}
		at = g_replacer.table[at] & fat.ENTRY_MASK
	}
	return {}, .Not_Found
}

// Whole clusters each time, but for the last one, and as many at once as lie behind each other.
running_read :: proc "contextless" (s: ^Source, into: []u8, wanted: int) -> ipc.Fs_Error {
	cluster_bytes := int(g_replacer.volume.cluster_sectors) * fat.SECTOR
	for done := 0; done < wanted; {
		first, count := s.cluster, 0
		for done + count * cluster_bytes < wanted && s.cluster == first + u32(count) {
			if !cluster_is_good(s.cluster) {
				return .Not_Found // shorter than its entry says
			}
			s.cluster = g_replacer.table[s.cluster] & fat.ENTRY_MASK
			count += 1
		}
		bytes := min(count * cluster_bytes, (wanted - done + fat.SECTOR - 1) / fat.SECTOR * fat.SECTOR)
		if !move(nil, false, cluster_sector(first), into[done:][:bytes]) {
			return .Broken
		}
		done += bytes
	}
	return .None
}

cluster_is_good :: proc "contextless" (cluster: u32) -> bool {
	return cluster >= 2 && cluster <= g_replacer.volume.clusters + 1
}

cluster_sector :: proc "contextless" (cluster: u32) -> u64 {
	v := &g_replacer.volume
	return u64(v.data_start) + u64(cluster - 2) * u64(v.cluster_sectors)
}
