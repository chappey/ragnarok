package tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "../userspace/lib/ipc"
import "../userspace/programs/exfat"

// The repair of an exFAT volume: no file and no lost cluster may be worse off, whenever the power goes.

// Does one from its start to its end, on what is on the disk now.
rp_run :: proc(t: ^testing.T, loc := #caller_location) -> (r: ipc.Fs_Check, error: ipc.Fs_Error) {
	ex_restart(t)
	c := new(ipc.Fs_Channel, context.temp_allocator)
	for steps := 0; r.state == .Going; steps += 1 {
		if !testing.expect(t, steps < 100_000, "the repair has no end", loc = loc) {
			break
		}
		ex_call(0, c, .Repair) or_return
		r = (^ipc.Fs_Check)(&c.data)^
	}
	testing.expect(t, !exfat.g_check.on && exfat.g_taken.changes == 0, loc = loc)
	return
}

// What was on the disk is still there: each file by at least one of its names, and each lost cluster, taken and unchanged.
rp_expect_kept :: proc(t: ^testing.T, before, after: []u8, what: string, loc := #caller_location) -> bool {
	old, new := ex_look(before), ex_look(after)
	for f in old.found {
		g, ok := ex_find(new, f.path)
		if !ok { // then it was one of two
			for other in old.found {
				if other.path != f.path && other.first == f.first && other.size == f.size && f.first != 0 && other.is_directory == f.is_directory {
					g, ok = ex_find(new, other.path)
				}
			}
			if !ok && strings.contains(f.path, "/") { // below a folder that had two names
				for other in new.found {
					if other.first == f.first && f.first != 0 && other.size == f.size {
						g, ok = other, true
					}
				}
			}
		}
		if !testing.expectf(t, ok && g.is_directory == f.is_directory && (f.is_directory || slice.equal(g.data, f.data)), "%s: %s is not what it was", what, f.path, loc = loc) {
			return false
		}
	}
	bitmap, now := ex_cluster(before, EX_BITMAP), ex_cluster(after, EX_BITMAP)
	for n in u32(0) ..< EX_CLUSTERS {
		is_lost := bitmap[n / 8] >> (n % 8) & 1 != 0 && old.uses[n + 2] == 0
		is_taken := now[n / 8] >> (n % 8) & 1 != 0
		if is_lost && !testing.expectf(t, is_taken && slice.equal(ex_cluster(before, n + 2), ex_cluster(after, n + 2)), "%s: the lost cluster %d is gone", what, n + 2, loc = loc) {
			return false
		}
	}
	return testing.expectf(t, new.missing == 0 && new.broken == 0 && (new.shared == 0 || old.shared > 0), "%s: %d missing, %d broken, %d shared", what, new.missing, new.broken, new.shared, loc = loc)
}

// Repairs `disk` once with all power there is, and expects it to be sound then and all of it kept.
rp_expect_sound :: proc(t: ^testing.T, disk: []u8, what: string, loc := #caller_location) -> (r: ipc.Fs_Check) {
	copy(g_ex.bytes, disk)
	error: ipc.Fs_Error
	r, error = rp_run(t, loc)
	testing.expectf(t, error == .None && r.state == .Sound, "%s: %v %v, %d lost, problem %v", what, error, r.state, r.lost, r.problem, loc = loc)
	new := ex_look(g_ex.bytes)
	testing.expectf(t, !new.dirty && new.leaked == 0, "%s: marked %v, %d lost", what, new.dirty, new.leaked, loc = loc)
	rp_expect_kept(t, disk, g_ex.bytes, what, loc)
	return
}

Rp_Cut :: struct {
	t:    ^testing.T,
	disk: []u8,
	name: string,
}

// The same, and with the power gone after every write of the repair: that is no worse, and a second one finishes it.
rp_expect_cuts_survived :: proc(t: ^testing.T, disk: []u8, what: string, loc := #caller_location) {
	log := &g_ex.log
	log.on, log.count, log.flushes = true, 0, 0
	rp_expect_sound(t, disk, what, loc)
	log.on = false
	testing.expect(t, log.count > 0 && log.count < len(log.writes), loc = loc)
	data := Rp_Cut{t, disk, what}
	ex_cuts(disk, &data, proc(data: rawptr, cut: Ex_Cut) {
		d := (^Rp_Cut)(data)
		what := fmt.tprintf("%s, %d of %d %s", d.name, cut.at, cut.count, cut.how)
		if rp_expect_kept(d.t, d.disk, cut.disk, what) {
			was, now := ex_look(d.disk), ex_look(cut.disk)
			testing.expectf(d.t, now.dirty || now.leaked + now.shared == 0 || !was.dirty, "%s: not marked", what)
			rp_expect_sound(d.t, cut.disk, what)
			rp_expect_kept(d.t, d.disk, g_ex.bytes, what)
		}
		free_all(context.temp_allocator)
	})
}

// Whatever a power cut leaves of a change, a repair makes sound, and a power cut in that does no harm.
@(test)
repair_survives_power_cuts :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	States :: struct {
		t:     ^testing.T,
		name:  string,
		kinds: [3]int, // seen so far: with lost clusters, with two names, only marked
		disks: [dynamic][]u8, // two of each, to cut the repair of
	}
	pairs := 0
	for change in ex_changes {
		end := ex_logged(t, change, c, start)
		defer delete(end)
		s := States{t = t, name = change.name}
		ex_cuts(start, &s, proc(data: rawptr, cut: Ex_Cut) {
			s := (^States)(data)
			look := ex_look(cut.disk)
			if look.dirty {
				kind := 0 if look.leaked > 0 else 1 if look.shared > 0 else 2
				s.kinds[kind] += 1
				if s.kinds[kind] <= 2 {
					append(&s.disks, slice.clone(cut.disk))
				}
				r := rp_expect_sound(s.t, cut.disk, fmt.tprintf("%s, %d of %d %s", s.name, cut.at, cut.count, cut.how))
				testing.expect(s.t, (r.made > 0) == (look.leaked > 0) && (r.removed_count == 1) == (look.shared > 0) && bool(r.is_cleared))
			}
			free_all(context.temp_allocator)
		})
		pairs += s.kinds[1]
		for disk in s.disks {
			rp_expect_cuts_survived(t, disk, change.name)
			delete(disk)
		}
		delete(s.disks)
	}
	testing.expect_value(t, pairs, 8)
}

rp_taken :: proc(cluster: u32, next: u32) {
	ex_cluster(g_ex.bytes, EX_BITMAP)[(cluster - 2) / 8] |= 1 << ((cluster - 2) % 8)
	ex_table(g_ex.bytes)[cluster] = next
	slice.fill(ex_cluster(g_ex.bytes, cluster), u8(cluster))
}

// Files of lost clusters: all of them, in the right order, and in a folder that was not there.
@(test)
repair_finds_all_lost_clusters :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	ex_call(0, c, .Make_Directory, "found-1")
	ex_write(t, 0, "FOUND-2", 'f', 100)
	ex_write(t, 0, "found-1/piece-1", 'p', 100)
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	Case :: struct {
		name:   string,
		change: proc(),
		pieces: []string, // the clusters of each, from 900 on
	}
	for one in ([]Case {
		{"a chain", proc() {rp_taken(900, 905); rp_taken(905, 902); rp_taken(902, exfat.ENTRY_END)}, {"052"}},
		{"in a row", proc() {rp_taken(900, 0); rp_taken(901, 0); rp_taken(902, 0); rp_taken(904, 0)}, {"012", "4"}},
		{"a circle", proc() {rp_taken(900, 901); rp_taken(901, 902); rp_taken(902, 900)}, {"012"}},
		{"to itself", proc() {rp_taken(900, 900)}, {"0"}},
		{"two that lead to one", proc() {rp_taken(900, 902); rp_taken(901, 902); rp_taken(902, exfat.ENTRY_END)}, {"02", "1"}},
		{"to a file, and to a free one", proc() {rp_taken(900, EX_ROOT); rp_taken(901, 1000)}, {"0", "1"}},
		{"nonsense", proc() {rp_taken(900, 1); rp_taken(903, 0xFFFF_FFF0)}, {"0", "3"}},
	}) {
		copy(g_ex.bytes, start)
		one.change()
		disk := slice.clone(g_ex.bytes)
		defer delete(disk)
		r := rp_expect_sound(t, disk, one.name)
		testing.expectf(t, int(r.made) == len(one.pieces) && r.made_in == 3, "%s: %d files in %d", one.name, r.made, r.made_in)
		look := ex_look(g_ex.bytes)
		for piece, i in one.pieces {
			f, ok := ex_find(look, fmt.tprintf("found-3/piece-%d", i + 1))
			testing.expectf(t, ok && len(f.data) == len(piece) * EX_CLUSTER, "%s: piece %d has %d bytes", one.name, i + 1, len(f.data))
			for digit, n in piece {
				testing.expectf(t, n * EX_CLUSTER < len(f.data) && f.data[n * EX_CLUSTER] == u8(900 + int(digit - '0')), "%s: piece %d, cluster %d is another", one.name, i + 1, n)
			}
		}
		rp_expect_cuts_survived(t, disk, one.name)
		free_all(context.temp_allocator)
	}

	// So many that the folder takes several clusters, and the top has to grow for its name
	copy(g_ex.bytes, start)
	ex_restart(t)
	for i in 0 ..< 20 {
		look := ex_look(g_ex.bytes)
		root := 0
		for at := u32(EX_ROOT); at != exfat.ENTRY_END; at = ex_table(g_ex.bytes)[at] {
			for e := 0; e < EX_CLUSTER; e += 32 {
				root += int(ex_cluster(g_ex.bytes, at)[e] != 0)
			}
		}
		if root % 32 > 29 || look.broken > 0 {
			break
		}
		ex_write(t, 0, fmt.tprintf("fill%d", i), 'x', 0)
	}
	for i in u32(0) ..< 100 {
		rp_taken(700 + 2 * i, exfat.ENTRY_END)
	}
	many := slice.clone(g_ex.bytes)
	defer delete(many)
	r := rp_expect_sound(t, many, "many")
	testing.expect_value(t, r.made, 100)
	free_all(context.temp_allocator)
	rp_expect_cuts_survived(t, many, "many")
	free_all(context.temp_allocator)
}

// What is in doubt stays as it is, to the last bit.
@(test)
repair_leaves_what_is_in_doubt :: proc(t: ^testing.T) {
	c, other := new(ipc.Fs_Channel), new(ipc.Fs_Channel)
	defer {
		free(c)
		free(other)
	}
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	twin :: proc(folder: string, change: proc(set: []u8)) { // puts the set of "a" there once more, as a cut move does
		first := ck_first(folder)
		into := ex_cluster(g_ex.bytes, first)
		at := 0
		for into[at] != 0 {
			at += 32
		}
		set := into[at:][:copy(into[at:], ck_set("a"))]
		if change != nil {
			change(set)
		}
		ck_sums_mend(set)
	}
	Case :: struct {
		name:   string,
		change: proc(),
		is_put_right: bool,
	}
	for one in ([]Case {
		{"two names", proc() {twin("folder", nil)}, true},
		{"two names, one longer", proc() {twin("folder", proc(set: []u8) {set[66] = 'z'})}, true},
		{"three names", proc() {twin("folder", nil); twin("empty", nil)}, false},
		{"another time", proc() {twin("folder", proc(set: []u8) {set[12] ~= 1})}, false},
		{"another size", proc() {twin("folder", proc(set: []u8) {set[56] -= 1; set[40] -= 1})}, false},
		{"other flags", proc() {twin("folder", proc(set: []u8) {set[4] ~= 1})}, false},
		{"two names and a free cluster", proc() {
			twin("folder", nil)
			ex_cluster(g_ex.bytes, EX_BITMAP)[(ck_first("c") - 2) / 8] &~= 1 << ((ck_first("c") - 2) % 8)
		}, false},
		{"two names and a wrong sum", proc() {twin("folder", nil); ck_set("c")[2] ~= 1}, false},
		{"two names, and another file in the same clusters", proc() {
			twin("folder", nil)
			s := ck_set("c")
			x := (^exfat.Stream_Entry)(&s[32])
			x.first, x.bytes, x.valid_bytes, x.flags = ck_first("a") + 1, 10, 10, 3
			ck_sums_mend(s)
		}, false},
		{"a folder in itself", proc() {
			inside := ex_cluster(g_ex.bytes, ck_first("empty"))
			copy(inside, ck_set("empty"))
		}, false},
		{"lost clusters below a damaged folder", proc() {ck_set("folder")[2] ~= 1}, false},
	}) {
		copy(g_ex.bytes, start)
		one.change()
		disk := slice.clone(g_ex.bytes)
		defer delete(disk)
		if one.is_put_right {
			r := rp_expect_sound(t, disk, one.name)
			testing.expectf(t, r.removed_count == 1 && ck_text(&r.removed[0], 0) != ck_text(&r.removed[0], 1), "%s: %d removed", one.name, r.removed_count)
			look := ex_look(g_ex.bytes)
			_, stays := ex_find(look, ck_text(&r.removed[0], 0))
			_, still := ex_find(look, ck_text(&r.removed[0], 1))
			testing.expectf(t, stays && !still, "%s: %s stays: %v, and %s: %v", one.name, ck_text(&r.removed[0], 0), stays, ck_text(&r.removed[0], 1), still)
			rp_expect_cuts_survived(t, disk, one.name)
		} else {
			r, error := rp_run(t)
			testing.expectf(t, error == .None && r.state == .Damaged && r.pairs == 0 && slice.equal(disk, g_ex.bytes), "%s: %v %v, %d pairs, written: %v", one.name, error, r.state, r.pairs, !slice.equal(disk, g_ex.bytes))
		}
		// A look tells the same, and does nothing.
		copy(g_ex.bytes, disk)
		look, _ := ck_run(t, disk)
		testing.expectf(t, look.pairs == (1 if one.is_put_right else 0), "%s: %d pairs", one.name, look.pairs)
		free_all(context.temp_allocator)
	}

	// No room for the folder, or only for that and not for what the top may need
	for free in 0 ..< 3 {
		copy(g_ex.bytes, start)
		rp_taken(900, exfat.ENTRY_END)
		bitmap := ex_cluster(g_ex.bytes, EX_BITMAP)
		for n in u32(2) ..< EX_CLUSTERS + 2 {
			if bitmap[(n - 2) / 8] >> ((n - 2) % 8) & 1 == 0 && (n < 1000 || n >= 1000 + u32(free)) {
				rp_taken(n, exfat.FAT_BAD)
			}
		}
		disk := slice.clone(g_ex.bytes)
		defer delete(disk)
		r, error := rp_run(t)
		if free == 2 {
			testing.expect(t, error == .None && r.state == .Sound && r.made == 1)
			continue
		}
		testing.expectf(t, error == .None && r.state == .Lost && r.problem == .No_Room && slice.equal(disk, g_ex.bytes), "%d free: %v %v %v", free, error, r.state, r.problem)
	}

	// Without the memory for it
	copy(g_ex.bytes, start)
	rp_taken(900, exfat.ENTRY_END)
	disk := slice.clone(g_ex.bytes)
	defer delete(disk)
	ex_restart(t)
	exfat.g_check_bytes = 64
	r: ipc.Fs_Check
	for r.state == .Going {
		testing.expect_value(t, ex_call(0, c, .Repair), ipc.Fs_Error.None)
		r = (^ipc.Fs_Check)(&c.data)^
	}
	testing.expect(t, r.state == .Lost && r.problem == .No_Memory && slice.equal(disk, g_ex.bytes))

	// Nobody else writes meanwhile, and one that is left alone takes back what it had begun.
	for steps in 1 ..< 40 {
		copy(g_ex.bytes, disk)
		ex_restart(t)
		exfat.g_check_bytes = exfat.CHECK_BYTES
		is_over := false
		for _ in 0 ..< steps {
			ex_call(0, c, .Repair)
			is_over = (^ipc.Fs_Check)(&c.data).state != .Going
			if is_over {
				break
			}
			for op in ([]ipc.Fs_Op{.Create, .Remove, .Make_Directory, .Write_At, .Truncate}) {
				testing.expect_value(t, ex_call(1, other, op, "new"), ipc.Fs_Error.Busy)
			}
			testing.expect_value(t, ex_call(1, other, .Repair), ipc.Fs_Error.Busy)
			testing.expect_value(t, ex_call(1, other, .Open, "a"), ipc.Fs_Error.None)
		}
		if is_over {
			break
		}
		exfat.check_leave(0)
		testing.expect(t, exfat.g_taken.changes == 0)
		rp_expect_kept(t, disk, g_ex.bytes, "left alone")
		testing.expect_value(t, ex_call(1, other, .Make_Directory, "new"), ipc.Fs_Error.None)
	}
	free_all(context.temp_allocator)

	// A disk that fails anywhere
	for from := 0; ; from += 1 {
		copy(g_ex.bytes, disk)
		ex_restart(t)
		g_ex.moves, g_ex.bad_from, g_ex.bad_to = 0, from, from + 1
		error := ipc.Fs_Error.None
		for error == .None {
			error = ex_call(0, c, .Repair)
			if error == .None && (^ipc.Fs_Check)(&c.data).state != .Going {
				break
			}
		}
		g_ex.bad_to = 0
		if g_ex.moves <= from {
			break
		}
		testing.expectf(t, error == .Broken, "move %d fails: %v", from, error)
		what := fmt.tprintf("move %d fails", from)
		if rp_expect_kept(t, disk, g_ex.bytes, what) {
			half := slice.clone(g_ex.bytes, context.temp_allocator)
			rp_expect_sound(t, half, what)
		}
		free_all(context.temp_allocator)
	}
}

ck_first :: proc(name: string) -> u32 {
	return (^exfat.Stream_Entry)(&ck_set(name)[32]).first
}

ck_text :: proc(p: ^ipc.Fs_Place, which: int) -> string {
	return string(p.path[which][:p.count[which]])
}

// Whatever is on the disk, it is either put right with nothing lost, or left as it is.
@(test)
repair_never_harms :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	disk := slice.clone(start)
	defer delete(disk)
	dice: Dice
	right, left := 0, 0
	places := [][]u8{disk[EX_FAT * EX_SECTOR:][:200], ex_cluster(disk, EX_BITMAP)[:20], ex_cluster(disk, EX_BITMAP)[:20], ex_cluster(disk, EX_ROOT)}
	for round in 0 ..< 6000 {
		copy(disk, start)
		damage(&dice, places[round % len(places)])
		if round % 3 == 0 {
			ck_sums_mend(ex_cluster(disk, EX_ROOT))
		}
		if !ck_opens(t, disk) {
			continue
		}
		copy(g_ex.bytes, disk)
		r, error := rp_run(t)
		what := fmt.tprintf("round %d", round)
		testing.expectf(t, error == .None, "%s: %v", what, error)
		if r.state == .Sound {
			right += 1
			rp_expect_kept(t, disk, g_ex.bytes, what)
			look := ex_look(g_ex.bytes)
			testing.expectf(t, look.leaked + look.shared == 0 && !look.dirty, "%s: %d lost, %d shared", what, look.leaked, look.shared)
		} else {
			left += 1
			testing.expectf(t, slice.equal(disk, g_ex.bytes), "%s: %v, and written to", what, r.state)
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, right > 500 && left > 500, "%d put right, %d left", right, left)
}