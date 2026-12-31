package exfat

import "base:intrinsics"
import "lib:fmt"
import "lib:fs/fat"
import "lib:ipc"
import "lib:math"
import "lib:text/utf16"

/*
Repairs what a check has found where nothing can be lost by it. It frees no cluster and overwrites no file.
After each repair the whole volume is checked again, and only a check that finds nothing clears VolumeDirty.
So it can be interrupted at any time and run again. [doc:services/03-file-systems#3] (3.12)

  - A chain that goes on behind the end of its file ends there.
  - Lost clusters become files in a new folder. All of that is on the disk before the folder gets its name, in one step.
  - Of two names for one file, which are the same but for that, one goes.
*/

FOUND_FILES :: 4096 // our choice: files in the folder
FOUND_FOLDERS :: 999 // our choice
REPAIR_ROUNDS :: 10 // our choice: more than all of the above can need

Repair :: struct {
	on:      bool,
	is_open: bool, // a change to the volume is going on
	rounds:  int,
	all:     u64, // of the report
	pairs:   [ipc.CHECK_PLACES][2]Dir_Slot, // for the places: the sets of both names
	// Lost clusters, which are the bits that are left in `seen`
	links:   []u64, // those that another one leads to
	pieces:  []Piece,
	loops:   bool, // only those are left that lead to each other in a circle
	piece:   Piece, // the one that is being followed
	cluster: u32, // the next one of it, or 0
	number:  int, // of the piece whose clusters get their chain
	// The folder for them
	folder:  File, // until it has its name
	last:    u32, // cluster of it
	size:    u64,
	found:   int, // the number in its name
}

Piece :: struct {
	first, count: u32, // clusters
}

// Whether a repair blocks writes. One that its client has abandoned is ended here.
repair_holds :: proc "contextless" () -> bool {
	k := &g_check
	if !k.on || !k.repair.on {
		return false
	}
	if ipc.now_us() < k.last_us + CHECK_IDLE_US {
		return true
	}
	check_end()
	return false
}

// Ends the change that is going on, if there is one. What has no name yet is given back.
repair_end :: proc "contextless" () -> bool {
	p := &g_check.repair
	if !p.is_open {
		return true
	}
	p.is_open = false
	good := p.folder.first == 0 || clusters_free(p.folder)
	p.folder = {}
	return change_end(.None if good else .Broken) == .None
}

// Starts the next repair for what was found: none for a check alone, or where anything is in doubt.
repair_plan :: proc "contextless" () -> bool {
	k := &g_check
	p, r := &k.repair, &k.report
	state := check_state()
	if state == .Lost && r.problem == .None {
		folder_pick() or_return
	}
	if !p.on || p.rounds == REPAIR_ROUNDS {
		return true
	}
	p.rounds += 1
	switch {
	case state == .Damaged:
		return r.pairs == 0 || pair_remove()
	case r.tails > 0:
		p.is_open = change_begin()
		k.phase, k.table = .Cut, 0
		walk_begin()
		return p.is_open
	case state == .Lost && r.problem == .None:
		return folder_begin()
	case state == .Sound && bool(r.is_marked):
		g_alloc.stays_dirty = false
		dirty_set(false) or_return
		r.is_marked, r.is_cleared = false, true
	}
	return true
}

// -- Two names for one file --

// Where the set is that is being looked at, if it can be one of two that a change of name has left.
pair_slot :: proc "contextless" (cluster: u32) -> Dir_Slot {
	k := &g_check
	d := &k.dirs[k.level]
	if k.entries == 0 || g_set[0] != TYPE_FILE || k.entry != 2 || (^Stream_Entry)(&g_set[ENTRY_BYTES]).first != cluster {
		return {}
	}
	for above in k.dirs[1:k.level + 1] {
		if above.file.first == cluster { // it is within itself
			return {}
		}
	}
	return {d.file, d.index - k.entries, k.entries}
}

// Whether all that is wrong are files with two names, and nothing else leads to their clusters.
pairs_find :: proc "contextless" () -> bool {
	k := &g_check
	r := &k.report
	places := r.places[:r.place_count]
	if r.damaged + r.free > 0 || len(places) > ipc.CHECK_PAIRS {
		return true
	}
	clusters := u64(0)
	for &p, i in places {
		for other in 0 ..< i {
			if k.wanted[other] == k.wanted[i] { // a third name
				return true
			}
		}
		slots := &k.repair.pairs[i]
		if p.kind != .Shared || slots[0].entries == 0 || slots[1].entries == 0 {
			return true
		}
		(sets_are_same(slots) or_return) or_continue
		clusters += math.ceil_div((^Stream_Entry)(&g_set[ENTRY_BYTES]).bytes, u64(g_volume.cluster_bytes))
	}
	k.entries, k.sector = 0, 0
	if clusters != r.shared {
		return true
	}
	for &p in places {
		p.kind = .Twice
	}
	r.pairs = u32(len(places))
	return true
}

// Whether two sets differ in nothing but the name, its length and its hash, and the sum of all.
@(private="file")
sets_are_same :: proc "contextless" (slots: ^[2]Dir_Slot) -> (same, ok: bool) {
	@(static) first: [SET_ENTRIES_MOST * ENTRY_BYTES]u8
	one := first[:copy(first[:], set_read(slots[0]) or_return)]
	other := set_read(slots[1]) or_return
	for i in 0 ..< 2 * ENTRY_BYTES {
		is_name := i >= 1 && i < 4 || i == ENTRY_BYTES + 3 || i == ENTRY_BYTES + 4 || i == ENTRY_BYTES + 5
		if !is_name && one[i] != other[i] {
			return false, true
		}
	}
	// What lies behind the names could have clusters too, so then nobody touches it.
	for set in ([2][]u8{one, other}) {
		if len(set) != (2 + math.ceil_div(int(set[ENTRY_BYTES + 3]), NAME_ENTRY_UNITS)) * ENTRY_BYTES {
			return false, true
		}
	}
	return true, true
}

// Takes the second name of the first pair away. Its clusters stay as they are.
@(private="file")
pair_remove :: proc "contextless" () -> bool {
	k := &g_check
	r := &k.report
	if !change_begin() {
		return false
	}
	readers_move(k.repair.pairs[0][1], k.repair.pairs[0][0])
	if change_end(.None if set_remove(k.repair.pairs[0][1]) else .Broken) != .None {
		return false
	}
	if r.removed_count < ipc.CHECK_PAIRS {
		r.removed[r.removed_count] = r.places[0]
		r.removed_count += 1
	}
	check_restart()
	return true
}

// -- Lost clusters --

lost_begin :: proc "contextless" () -> bool {
	k := &g_check
	p := &k.repair
	links := g_check_memory(nil, len(k.seen) * 8)
	if links == nil {
		return false
	}
	p.links = ([^]u64)(links)[:len(k.seen)]
	pieces := g_check_memory(nil, FOUND_FILES * size_of(Piece))
	if pieces == nil {
		return false
	}
	p.pieces = ([^]Piece)(pieces)[:FOUND_FILES]
	p.loops, p.cluster = false, 0
	k.phase, k.at = .Link, 0
	return true
}

lost_free :: proc "contextless" () {
	p := &g_check.repair
	if p.links != nil {
		g_check_memory(raw_data(p.links), len(p.links) * 8)
	}
	if p.pieces != nil {
		g_check_memory(raw_data(p.pieces), len(p.pieces) * size_of(Piece))
	}
	p.links, p.pieces = nil, nil
}

@(private="file")
is_lost :: proc "contextless" (cluster: u32) -> bool {
	n := cluster - 2
	return g_check.seen[n / 64] >> (n % 64) & 1 != 0
}

// The lost cluster that comes after a lost one, or 0. Where the table says nothing, as for a file that had its clusters
// in a row, it is the next on the disk.
@(private="file")
lost_next :: proc "contextless" (cluster: u32) -> (next: u32, ok: bool) {
	k := &g_check
	k.steps += 1
	next = check_table(cluster) or_return
	if next == ENTRY_END {
		return 0, true
	}
	if !in_heap(next) {
		next = cluster + 1
	}
	return next if in_heap(next) && next != cluster && is_lost(next) else 0, true
}

@(private="file")
in_heap :: proc "contextless" (cluster: u32) -> bool {
	return cluster >= 2 && u64(cluster) <= u64(g_volume.clusters) + 1
}

// Notes which of 64 clusters lead to others.
lost_link :: proc "contextless" () -> bool {
	k := &g_check
	if int(k.at) == len(k.seen) {
		k.phase, k.at = .Count, 0
		return true
	}
	for lost := k.seen[k.at]; lost != 0; lost &= lost - 1 {
		if next := lost_next(k.at * 64 + u32(intrinsics.count_trailing_zeros(lost)) + 2) or_return; next != 0 {
			k.repair.links[(next - 2) / 64] |= 1 << ((next - 2) % 64)
		}
	}
	k.at += 1
	k.steps += 1
	return true
}

// Follows one cluster further, from those that nothing leads to first. Each goes to one piece, whatever the table says.
// False once there is none left.
lost_count :: proc "contextless" () -> (more, ok: bool) {
	k := &g_check
	p, r := &k.repair, &k.report
	if p.cluster != 0 {
		n := p.cluster - 2
		k.seen[n / 64] &~= 1 << (n % 64)
		p.piece.count += 1
		p.cluster = lost_next(p.cluster) or_return
		if p.cluster == 0 {
			if int(r.pieces) < len(p.pieces) {
				p.pieces[r.pieces] = p.piece
			}
			r.pieces += 1
		}
		return true, true
	}
	k.steps += 1
	if int(k.at) == len(k.seen) {
		if p.loops {
			return false, true
		}
		p.loops, k.at = true, 0
		return true, true
	}
	heads := k.seen[k.at] if p.loops else k.seen[k.at] &~ p.links[k.at]
	if heads == 0 {
		k.at += 1
		return true, true
	}
	p.cluster = k.at * 64 + u32(intrinsics.count_trailing_zeros(heads)) + 2
	p.piece = {p.cluster, 0}
	return true, true
}

// -- The folder for them --

@(private="file")
found_path :: proc "contextless" (buffer: []u8) -> string {
	return fmt.bprintf(buffer, "found-%i", g_check.repair.found)
}

// Finds a name that is not taken, and whether there is room.
@(private="file")
folder_pick :: proc "contextless" () -> bool {
	k, bytes := &g_check, u64(g_volume.cluster_bytes)
	p, r := &k.repair, &k.report
	if int(r.pieces) > len(p.pieces) {
		r.problem = .Too_Many
		return true
	}
	if !g_free.is_known && !free_count() {
		return false
	}
	p.size = math.ceil_div(u64(r.pieces) * 3 * ENTRY_BYTES, bytes) * bytes
	if u64(g_free.clusters) < p.size / bytes + 1 { // and one that the top may need for the name
		r.problem = .No_Room
		return true
	}
	path: [16]u8
	for p.found = 1; ; p.found += 1 {
		if p.found > FOUND_FOLDERS {
			r.problem = .Too_Many
			return true
		}
		if change_find(found_path(path[:])) != .None {
			return false
		}
		if !g_change.exists {
			break
		}
	}
	return true
}

@(private="file")
folder_begin :: proc "contextless" () -> bool {
	p := &g_check.repair
	p.is_open = change_begin()
	p.folder, p.last, p.number, p.cluster = {}, 0, 0, 0
	g_check.phase = .Build
	return p.is_open
}

// Writes the next part of the folder, to clusters that were free.
folder_build :: proc "contextless" () -> bool {
	k, v := &g_check, &g_volume
	p, f := &k.repair, &k.repair.folder
	if f.size == p.size {
		k.phase, k.table = .Chain, 0
		return true
	}
	within := f.size % u64(v.cluster_bytes)
	if within == 0 {
		cluster, error := cluster_alloc()
		if error != .None || !table_set(cluster, ENTRY_END) || p.last != 0 && !table_set(p.last, cluster) {
			return false
		}
		f.first = f.first if p.last != 0 else cluster
		p.last = cluster
	}
	part := min(u64(v.cluster_bytes) - within, CHECK_PART)
	entries := ([^][ENTRY_BYTES]u8)(&g_disk.data.bytes[0])[:part / ENTRY_BYTES]
	for &entry, i in entries {
		n := int(f.size / ENTRY_BYTES) + i
		entry = {}
		if n / 3 < int(k.report.pieces) {
			set := piece_set(n / 3)
			copy(entry[:], set[n % 3 * ENTRY_BYTES:][:ENTRY_BYTES])
		}
	}
	k.moves += 1
	f.size += part
	return sectors_write(fat.cluster_sector(&g_volume, p.last) + within / u64(v.sector_size), u32(part) / v.sector_size, 0)
}

@(private="file")
piece_set :: proc "contextless" (number: int) -> (set: [3 * ENTRY_BYTES]u8) {
	piece := g_check.repair.pieces[number]
	buffer: [NAME_ENTRY_UNITS]u8
	n := &g_change
	n.length, _ = utf16.encode_string(n.name[:], fmt.bprintf(buffer[:], "piece-%i", number + 1))
	upper := n.name
	n.hash = name_upper(upper[:n.length])
	made := set_make(ATTR_ARCHIVE)
	set_contents(made, piece.first, u64(piece.count) * u64(g_volume.cluster_bytes))
	file := (^File_Entry)(&made[0])
	file.secondary = 2
	file.checksum = set_sum(made)
	copy(set[:], made)
	return
}

// Has the table say of one more cluster what comes after it in its piece. Mostly it does already.
pieces_chain :: proc "contextless" () -> bool {
	k := &g_check
	p := &k.repair
	if p.number == int(k.report.pieces) {
		k.phase = .Enter
		return true
	}
	if p.cluster == 0 {
		p.piece = p.pieces[p.number]
		p.cluster = p.piece.first
	}
	k.steps += 1
	says := check_table(p.cluster) or_return
	p.piece.count -= 1
	next := ENTRY_END if p.piece.count == 0 else says if in_heap(says) else p.cluster + 1
	if next != says {
		k.moves += 1
		table_set(p.cluster, next) or_return
	}
	p.cluster = next
	if p.piece.count == 0 {
		p.cluster = 0
		p.number += 1
	}
	return true
}

// Until now nothing led to the folder, so the volume was as before, but for some more lost clusters if the power goes.
folder_name :: proc "contextless" () -> bool {
	k, n := &g_check, &g_change
	p, r := &k.repair, &k.report
	path: [16]u8
	if change_find(found_path(path[:])) != .None || n.exists {
		return false
	}
	n.entries = name_entries()
	if error := slots_find(); error != .None {
		r.problem = .No_Room
		k.phase = .Done
		return error == .Full && repair_end()
	}
	if !caches_flush() {
		return false
	}
	set := set_make(ATTR_DIRECTORY)
	set_contents(set, p.folder.first, p.folder.size)
	p.folder = {} // from here on it may have its name
	if !set_write(n.slot, set) {
		return false
	}
	r.made, r.made_in = r.pieces, u32(p.found)
	repair_end() or_return
	check_restart()
	return true
}