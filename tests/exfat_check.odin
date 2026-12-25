package tests

import "core:slice"
import "core:strings"
import "core:testing"
import "../userspace/lib/ipc"
import "../userspace/programs/exfat"

// The check of an exFAT volume, against the look at it that has nothing of the service.

// Runs one from its start to its end, by a service that starts anew, on that disk.
ck_run :: proc(t: ^testing.T, disk: []u8, bytes := exfat.CHECK_BYTES, loc := #caller_location) -> (r: ipc.Fs_Check, error: ipc.Fs_Error) {
	copy(g_ex.bytes, disk)
	ex_restart(t)
	exfat.g_check_bytes = bytes
	c := new(ipc.Fs_Channel, context.temp_allocator)
	for steps := 0; r.state == .Going; steps += 1 {
		if !testing.expect(t, steps < 100_000, "the check has no end", loc = loc) {
			break
		}
		c.count = 0
		ex_call(0, c, .Check) or_return
		r = (^ipc.Fs_Check)(&c.data)^
	}
	testing.expect(t, !exfat.g_check.on, loc = loc)
	testing.expect(t, slice.equal(g_ex.bytes, disk), "the check has written something", loc = loc)
	return
}

ck_path :: proc(r: ^ipc.Fs_Check, place: int, which := 0) -> string {
	p := &r.places[place]
	return string(p.path[which][:p.count[which]])
}

// Looks at a volume on which nothing but clusters is wrong, with all of the bits at once, and 128 at a time.
ck_expect_same :: proc(t: ^testing.T, disk: []u8, what: string, at: int) {
	want := ex_look(disk)
	for bytes in ([]int{exfat.CHECK_BYTES, 16}) {
		r, error := ck_run(t, disk, bytes)
		testing.expectf(t, error == .None, "%s, %d: %v", what, at, error)
		state := ipc.Fs_Check_State.Damaged if want.missing + want.shared + want.broken > 0 else .Lost if want.leaked > 0 else .Sound
		testing.expectf(t, r.state == state && int(r.lost) == want.leaked && int(r.free) == want.missing && (r.shared > 0) == (want.shared > 0) && (r.damaged > 0) == (want.broken > 0) && bool(r.is_marked) == want.dirty,
			"%s, %d, %d bytes: %v with %d lost, %d free, %d shared, %d damaged, and it is %v with %d, %d, %d, %d", what, at, bytes, r.state, r.lost, r.free, r.shared, r.damaged, state, want.leaked, want.missing, want.shared, want.broken)
	}
}

// It says of every state that a power cut can leave what is wrong with it, and nothing else.
@(test)
check_knows_power_cuts :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	Look :: struct {
		t:    ^testing.T,
		name: string,
	}
	for change in ex_changes {
		end := ex_logged(t, change, c, start)
		defer delete(end)
		l := Look{t, change.name}
		ex_cuts(start, &l, proc(data: rawptr, cut: Ex_Cut) {
			l := (^Look)(data)
			ck_expect_same(l.t, cut.disk, l.name, cut.at)
			free_all(context.temp_allocator)
		})
	}
}

// Whatever is on the disk, the check has an end, and never says that all is known if it is not.
@(test)
check_is_never_sure_of_damage :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	disk := slice.clone(start)
	defer delete(disk)
	dice: Dice
	states: [ipc.Fs_Check_State]int
	folders := ex_look(start).found
	places := make([dynamic][]u8)
	defer delete(places)
	append(&places, disk[EX_FAT * EX_SECTOR:][:200], ex_cluster(disk, EX_BITMAP)[:20], ex_cluster(disk, EX_ROOT))
	for f in folders {
		if f.is_directory {
			append(&places, ex_cluster(disk, f.first)[:200])
		}
	}
	free_all(context.temp_allocator)
	for round in 0 ..< 10_000 {
		copy(disk, start)
		damage(&dice, places[round % len(places)])
		if round % 3 == 0 { // with a sum that is right again
			ck_sums_mend(ex_cluster(disk, EX_ROOT))
		}
		if exfat_opens := ck_opens(t, disk); !exfat_opens {
			continue
		}
		r, error := ck_run(t, disk, 16 if round % 2 == 0 else exfat.CHECK_BYTES)
		testing.expectf(t, error == .None, "%v", error)
		states[r.state] += 1
		if r.state == .Sound || r.state == .Lost {
			want := ex_look(disk)
			testing.expectf(t, want.missing + want.shared + want.broken == 0 && want.leaked == int(r.lost),
				"round %d: %v with %d lost, and it has %d, %d free, %d shared, %d damaged", round, r.state, r.lost, want.leaked, want.missing, want.shared, want.broken)
		}
		free_all(context.temp_allocator)
	}
	for count, state in states { // or this has shown nothing
		testing.expectf(t, (count > 50) == (state != .Going && state != .Changed), "%v: %d", state, count)
	}
}

ck_opens :: proc(t: ^testing.T, disk: []u8) -> bool {
	copy(g_ex.bytes, disk)
	exfat.g_volume, exfat.g_taken = {}, {}
	return exfat.volume_open() == .None && exfat.upcase_open()
}

ck_sums_mend :: proc(entries: []u8) {
	for at := 0; at + 32 <= len(entries); at += 32 {
		file := (^exfat.File_Entry)(&entries[at])
		if length := (1 + int(file.secondary)) * 32; file.type == exfat.TYPE_FILE && at + length <= len(entries) && file.secondary >= 2 {
			names := int((^exfat.Stream_Entry)(&entries[at + 32]).name_length)
			if (names + 14) / 15 + 2 > 1 + int(file.secondary) {
				continue
			}
			file.checksum = exfat.set_sum(entries[at:][:length])
		}
	}
}

// The set of a file at the top.
ck_set :: proc(name: string) -> []u8 {
	root := ex_cluster(g_ex.bytes, EX_ROOT)
	for at := 0; root[at] != 0; at += 32 {
		if root[at] == exfat.TYPE_FILE {
			set := root[at:][:(1 + int(root[at + 1])) * 32]
			if int(set[35]) == len(name) && set[66] == name[0] {
				return set
			}
		}
	}
	panic("no such file")
}

// One thing that is wrong at a time, and where it is.
@(test)
check_tells_where :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	start := slice.clone(g_ex.bytes)
	defer delete(start)
	Case :: struct {
		name:        string,
		change:      proc(),
		state:       ipc.Fs_Check_State,
		kind:        ipc.Fs_Place_Kind,
		one, other:  string,
	}
	first :: proc(name: string) -> u32 {return (^exfat.Stream_Entry)(&ck_set(name)[32]).first}
	taken :: proc(cluster: u32, on: bool) {
		byte, bit := &ex_cluster(g_ex.bytes, EX_BITMAP)[(cluster - 2) / 8], u8(1) << ((cluster - 2) % 8)
		byte^ = byte^ | bit if on else byte^ &~ bit
	}
	for one in ([]Case {
		{"nothing", proc() {}, .Sound, .Entry, "", ""},
		{"a lost cluster", proc() {taken(900, true)}, .Lost, .Entry, "", ""},
		{"a bad cluster", proc() {taken(900, true); ex_table(g_ex.bytes)[900] = exfat.FAT_BAD}, .Sound, .Entry, "", ""},
		{"a chain that goes on", proc() {ex_table(g_ex.bytes)[first("a") + 2] = 900; taken(900, true)}, .Lost, .Entry, "", ""},
		{"a free cluster", proc() {taken(first("a") + 1, false)}, .Damaged, .Free, "a", ""},
		{"free ones of the bitmap", proc() {taken(EX_BITMAP, false)}, .Damaged, .Free, "(what the volume itself needs)", ""},
		{"a free one of a folder", proc() {taken(first("folder"), false)}, .Damaged, .Free, "folder", ""},
		{"a short chain", proc() {ex_table(g_ex.bytes)[first("a")] = exfat.ENTRY_END}, .Damaged, .Chain, "a", ""},
		{"a loop", proc() {ex_table(g_ex.bytes)[first("a") + 1] = first("a")}, .Damaged, .Shared, "a", "a"},
		{"a loop of the root", proc() {ex_table(g_ex.bytes)[EX_ROOT] = EX_ROOT}, .Damaged, .Shared, "", ""},
		{"a wrong sum", proc() {ck_set("a")[2] ~= 1}, .Damaged, .Entry, "", ""},
		{"one that nobody knows", proc() {s := ck_set("a"); s[0] = 0x86}, .Damaged, .Entry, "", ""},
		{"two with the same", proc() {
			s := ck_set("a")
			(^exfat.Stream_Entry)(&s[32]).first = first("c")
			ck_sums_mend(s)
		}, .Damaged, .Shared, "a", "c"},
		{"a folder in itself", proc() {
			inside := ex_cluster(g_ex.bytes, first("empty"))
			s := inside[:copy(inside, ck_set("empty"))]
			ck_sums_mend(s)
		}, .Damaged, .Shared, "empty", "empty/empty"},
		{"something behind the end", proc() {ex_cluster(g_ex.bytes, first("empty"))[64] = exfat.TYPE_FILE}, .Damaged, .Entry, "empty/", ""},
		{"what another system keeps with a file", proc() { // https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification#79-vendor-allocation-directory-entry
			s := ck_set("empty")
			copy(ex_cluster(g_ex.bytes, first("folder"))[96:], s)
			s = ex_cluster(g_ex.bytes, first("folder"))[96:][:128]
			x := (^exfat.Stream_Entry)(&s[32])
			x.first, x.bytes, x.valid_bytes = 0, 0, 0
			(^exfat.File_Entry)(&s[0]).attributes = 0
			s[1] = 3
			v := (^exfat.Stream_Entry)(&s[96])
			v.type, v.flags, v.first, v.bytes = 0xE1, 3, 900, 2000
			ck_sums_mend(s)
			taken(900, true)
			taken(901, true)
		}, .Sound, .Entry, "", ""},
	}) {
		copy(g_ex.bytes, start)
		one.change()
		disk := slice.clone(g_ex.bytes)
		defer delete(disk)
		for bytes in ([]int{exfat.CHECK_BYTES, 16}) {
			r, error := ck_run(t, disk, bytes)
			testing.expectf(t, error == .None && r.state == one.state, "%s: %v %v, %d lost, %d free, %d shared, %d damaged", one.name, error, r.state, r.lost, r.free, r.shared, r.damaged)
			if one.state != .Damaged {
				testing.expectf(t, r.place_count == 0, "%s: %d places", one.name, r.place_count)
				testing.expect_value(t, r.bad, 1 if strings.contains(one.name, "bad") else 0)
				continue
			}
			found := false
			for i in 0 ..< int(r.place_count) {
				one_way := ck_path(&r, i) == one.one && ck_path(&r, i, 1) == one.other
				other_way := ck_path(&r, i) == one.other && ck_path(&r, i, 1) == one.one
				found ||= r.places[i].kind == one.kind && (one_way || other_way)
			}
			testing.expectf(t, found, "%s, %d bytes: %d places, the first is %v '%s' '%s'", one.name, bytes, r.place_count, r.places[0].kind, ck_path(&r, 0), ck_path(&r, 0, 1))
		}
	}
	free_all(context.temp_allocator)
}

// Where there is less memory than it asks for, it takes less.
@(test)
check_needs_little_memory :: proc(t: ^testing.T) {
	c := new(ipc.Fs_Channel)
	defer free(c)
	ex_furnish(t, c)
	defer ex_delete()
	exfat.g_volume.clusters = 1 << 28 // as if: only the memory is asked for
	defer exfat.g_volume.clusters = EX_CLUSTERS
	@(static) asked: [dynamic; 16]int
	clear(&asked)
	exfat.g_check_memory = proc "contextless" (at: rawptr, bytes: int) -> rawptr {
		if at == nil {
			append(&asked, bytes)
		}
		return nil
	}
	c.count = 0
	testing.expect_value(t, ex_call(0, c, .Check), ipc.Fs_Error.No_Memory)
	testing.expect(t, !exfat.g_check.on)
	testing.expect(t, asked[0] == exfat.CHECK_BYTES && asked[len(asked) - 1] == exfat.CHECK_BYTES_LEAST)
}

// It takes turns with all else, and is over when something changes, its client goes, or the disk fails.
@(test)
check_lets_others_work :: proc(t: ^testing.T) {
	c, other := new(ipc.Fs_Channel), new(ipc.Fs_Channel)
	defer {
		free(c)
		free(other)
	}
	ex_furnish(t, c)
	defer ex_delete()
	ex_write(t, 0, "long", 'l', 600_000)
	ex_restart(t)
	state :: proc(c: ^ipc.Fs_Channel) -> ipc.Fs_Check_State {return (^ipc.Fs_Check)(&c.data).state}
	step :: proc(c: ^ipc.Fs_Channel, client: int, count: u32 = 0) -> ipc.Fs_Error {
		c.count = count
		return ex_call(client, c, .Check)
	}
	exfat.g_check_bytes = 8 // so that it takes more than one step
	testing.expect_value(t, step(c, 0), ipc.Fs_Error.None)
	testing.expect_value(t, state(c), ipc.Fs_Check_State.Going)
	testing.expect_value(t, step(other, 1), ipc.Fs_Error.Busy)
	for state(c) == .Going { // somebody reads in between
		testing.expect_value(t, ex_call(1, other, .Open, "folder/d"), ipc.Fs_Error.None)
		other.offset, other.count = 0, 100
		testing.expect_value(t, ex_call(1, other, .Read), ipc.Fs_Error.None)
		testing.expect(t, other.count == 100 && other.data.bytes[0] == 'd')
		testing.expect_value(t, step(c, 0), ipc.Fs_Error.None)
	}
	testing.expect_value(t, state(c), ipc.Fs_Check_State.Sound)
	step(c, 0)
	testing.expect_value(t, ex_call(1, other, .Make_Directory, "new"), ipc.Fs_Error.None)
	testing.expect_value(t, step(c, 0), ipc.Fs_Error.None)
	testing.expect_value(t, state(c), ipc.Fs_Check_State.Changed)
	step(c, 0)
	testing.expect_value(t, step(c, 0, 1), ipc.Fs_Error.None) // stopped
	testing.expect_value(t, step(other, 1), ipc.Fs_Error.None)
	exfat.check_leave(1)
	testing.expect_value(t, ex_call(1, other, .Create, "file"), ipc.Fs_Error.None)
	testing.expect_value(t, step(c, 0), ipc.Fs_Error.Busy)
	testing.expect_value(t, ex_call(1, other, .Forget), ipc.Fs_Error.None)

	disk := slice.clone(g_ex.bytes)
	defer delete(disk)
	for from := 0; ; from += 1 {
		ex_restart(t)
		g_ex.moves, g_ex.bad_from, g_ex.bad_to = 0, from, from + 1
		error := ipc.Fs_Error.None
		for {
			if error = step(c, 0); error != .None || state(c) != .Going {
				break
			}
		}
		if g_ex.moves <= from {
			break
		}
		testing.expectf(t, error == .Broken, "move %d fails: %v, %v", from, error, state(c))
		testing.expect(t, !exfat.g_check.on && slice.equal(disk, g_ex.bytes))
	}
	g_ex.bad_to = 0
	free_all(context.temp_allocator)
}