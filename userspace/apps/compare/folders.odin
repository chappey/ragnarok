package compare

import "lib:dsa"
import "lib:ipc"
import "lib:strings"
import "lib:ui/app"

/*
What two folders have, and whether it is the same. Folders are listed and files read in short steps, first those further
up, so that the window can be used meanwhile. Files with the same name and size are compared byte by byte.
*/

ENTRIES_MOST :: 16384 // our choice
FOUND_MOST   :: 8192 // our choice: in one folder, on both sides together
NAMES_BYTES  :: 1 << 20 // our choice: of all names
LEVELS_MOST  :: 32 // our choice

State :: enum u8 {
	Waiting, // it is not known yet
	Same,
	Differs,
	Left_Only,
	Right_Only,
	Unreadable, // or not all of it could be looked at
}

Entry :: struct {
	name_at:                   u32,
	name_count:                u16,
	depth:                     u8,
	is_folder, is_open:        bool,
	has:                       [2]bool, // the sides that have it
	state:                     State, // of a file, or of listing a folder
	parent, first, last, next: u32, // 0: none
	pending, different:        u32, // of itself and all that is in it: how many wait, and how many are not the same
	sizes:                     [2]u64,
}

g_entries: [ENTRIES_MOST]Entry // 0 is for the two folders
g_entry_count: int
g_version: int // rises when something in there changes
g_is_cut: bool // there was more than fits
g_opened: u32 // the entry whose texts are on show

@(private="file")
Found :: struct {
	name_at:    u32,
	name_count: u16,
	side:       u8,
	is_folder:  bool,
	size:       u64,
}

@(private="file")
Phase :: enum u8 {
	Next, // take another entry
	Open, // the folder on one side
	List,
	Read, // both files
}

@(private="file")
g_names: [NAMES_BYTES]u8
@(private="file")
g_names_count: int
@(private="file")
g_found: [FOUND_MOST]Found
@(private="file")
g_found_count: int
@(private="file")
g_step: struct {
	phase:  Phase,
	entry:  u32,
	side:   int,
	failed: bool,
	offset: u64,
	next:   int, // the first entry that nobody has looked at
	again:  u32, // one that has to be looked at again, or 0
}

entry_name :: proc "contextless" (e: ^Entry) -> string {
	return string(g_names[e.name_at:][:e.name_count])
}

// What is known of an entry, and for a folder of all in it
entry_state :: proc "contextless" (e: ^Entry) -> State {
	switch {
	case !e.has[1]:                      return .Left_Only
	case !e.has[0]:                      return .Right_Only
	case e.state == .Unreadable:         return .Unreadable
	case e.is_folder && e.different > 0: return .Differs
	case e.pending > 0:                  return .Waiting
	}
	return .Same if e.is_folder else e.state
}

// Its path from the two folders on. Empty if it is too long.
entry_path :: proc "contextless" (index: u32, buffer: ^[ipc.PATH_BYTES_MOST]u8) -> (path: string, ok: bool) {
	at := len(buffer)
	for i := index; i != 0; i = g_entries[i].parent {
		name := entry_name(&g_entries[i])
		if len(name) + 1 > at {
			return
		}
		at -= len(name)
		copy(buffer[at:], name)
		if g_entries[i].parent != 0 {
			at -= 1
			buffer[at] = '/'
		}
	}
	return string(buffer[at:]), true
}

folders_begin :: proc "contextless" () {
	g_entry_count, g_names_count, g_is_cut, g_opened = 1, 0, false, 0
	g_entries[0] = {is_folder = true, is_open = true, has = {true, true}, pending = 1}
	g_step = {}
	g_version += 1
	overview_begin()
}

// Shows the two texts of an entry.
entry_open :: proc "contextless" (index: u32) {
	path: [ipc.PATH_BYTES_MOST]u8
	name, ok := entry_path(index, &path)
	if !ok {
		message_set("Its path is too long")
		return
	}
	has := g_entries[index].has
	g_opened = index
	if g_step.phase != .Next && g_step.again == 0 { // the texts need the connections, so that has to begin anew
		g_step.phase, g_step.again = .Next, g_step.entry
	} else if g_step.phase != .Next {
		g_step.phase, g_step.next = .Next, min(g_step.next, int(g_step.entry))
	}
	g_showing, g_refused = .Pair, "Comparing..."
	window_draw()
	g_refused = pair_compare(name, {!has[0], !has[1]})
}

// The texts are closed. One of them may be another one now.
folders_return :: proc "contextless" () {
	index := g_opened
	g_opened = 0
	g_version += 1
	if index == 0 {
		return
	}
	e := &g_entries[index]
	path: [ipc.PATH_BYTES_MOST]u8
	name, _ := entry_path(index, &path)
	for &has, side in e.has { // a file may have been made
		has ||= ipc.fs_call(&app.g_folders[side].files, .Open, name) == .None
	}
	if e.pending > 0 {
		return
	}
	was := e.state
	e.state = .Waiting
	for at := index; ; at = g_entries[at].parent {
		g_entries[at].pending += 1
		g_entries[at].different -= 1 if was != .Same else 0
		if at == 0 {
			break
		}
	}
	entry_look(index)
}

// Has an entry looked at next.
@(private="file")
entry_look :: proc "contextless" (index: u32) {
	if g_step.again != 0 { // that one waits, and everything behind it is looked at once more or for the first time
		g_step.next = min(g_step.next, int(g_step.again))
	}
	g_step.again = index
}

@(private="file")
entry_settle :: proc "contextless" (index: u32, state: State) {
	g_entries[index].state = state
	for at := index; ; at = g_entries[at].parent {
		g_entries[at].pending -= 1
		g_entries[at].different += 1 if state != .Same else 0
		if at == 0 {
			break
		}
	}
	g_step.phase = .Next
	g_version += 1
}

// Goes on for about that long. False once all is known.
folders_work :: proc "contextless" (us: u64) -> bool {
	until := ipc.now_us() + us
	for ipc.now_us() < until {
		if !folders_step() {
			return false
		}
	}
	return true
}

folders_step :: proc "contextless" () -> bool {
	s := &g_step
	e := &g_entries[s.entry]
	path: [ipc.PATH_BYTES_MOST]u8
	switch s.phase {
	case .Next:
		if s.again != 0 {
			s.entry, s.again = s.again, 0
		} else if s.next < g_entry_count {
			s.entry = u32(s.next)
			s.next += 1
		} else {
			return false
		}
		e = &g_entries[s.entry]
		if e.pending == 0 || (e.is_folder && e.state != .Waiting) { // it was looked at already
			return true
		}
		s.offset, s.failed, s.side, g_found_count = 0, false, 0, 0
		s.phase = .Open if e.is_folder else .Read
		if !e.is_folder {
			files_open(s.entry)
		}
	case .Open:
		if s.side == 2 {
			found_add(s.entry)
			return true
		}
		if !e.has[s.side] {
			s.side += 1
			return true
		}
		f := &app.g_folders[s.side].files
		name, ok := entry_path(s.entry, &path)
		if !ok || ipc.fs_call(f, .Open, name) != .None || !f.channel.is_directory {
			s.failed = true
			s.side += 1
			return true
		}
		s.phase = .List
	case .List:
		f := &app.g_folders[s.side].files
		error := ipc.fs_call(f, .Next)
		if error == .None && found_take(f.channel) {
			return true
		}
		s.failed |= error != .Not_Found
		s.side += 1
		s.phase = .Open
	case .Read:
		data: [2][]u8
		for &d, side in data {
			d, _ = ipc.fs_read(&app.g_folders[side].files, s.offset)
		}
		count := min(len(data[0]), len(data[1]))
		s.offset += u64(count)
		switch {
		case count == 0:                                         entry_settle(s.entry, .Unreadable)
		case string(data[0][:count]) != string(data[1][:count]): entry_settle(s.entry, .Differs)
		case s.offset >= e.sizes[0]:                             entry_settle(s.entry, .Same)
		}
	}
	return true
}

// Opens a file on both sides, and is done with it if that already tells.
@(private="file")
files_open :: proc "contextless" (index: u32) {
	e := &g_entries[index]
	path: [ipc.PATH_BYTES_MOST]u8
	name, ok := entry_path(index, &path)
	for side in 0 ..< 2 {
		if !e.has[side] {
			continue
		}
		f := &app.g_folders[side].files
		if !ok || ipc.fs_call(f, .Open, name) != .None || f.channel.is_directory {
			entry_settle(index, .Unreadable)
			return
		}
		e.sizes[side] = f.channel.size
	}
	switch {
	case !e.has[0]:                entry_settle(index, .Right_Only)
	case !e.has[1]:                entry_settle(index, .Left_Only)
	case e.sizes[0] != e.sizes[1]: entry_settle(index, .Differs)
	case e.sizes[0] == 0:          entry_settle(index, .Same)
	}
}

// Notes what a folder has. False if there is no room.
@(private="file")
found_take :: proc "contextless" (c: ^ipc.Fs_Channel) -> bool {
	name := c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)]
	if g_found_count == FOUND_MOST || g_names_count + len(name) > NAMES_BYTES {
		g_is_cut = true
		return false
	}
	found := Found {
		name_at    = u32(g_names_count),
		name_count = u16(len(name)),
		side       = u8(g_step.side),
		is_folder  = bool(c.is_directory),
		size       = c.size,
	}
	kept := g_names[g_names_count:][:copy(g_names[g_names_count:], name)]
	if len(kept) == 0 || !ipc.path_is_below(string(kept)) || strings.contains_byte(string(kept), '/') { // no service should say that
		return true
	}
	g_found[g_found_count] = found
	g_found_count += 1
	g_names_count += len(kept)
	return true
}

@(private="file")
found_name :: proc "contextless" (f: ^Found) -> string {
	return string(g_names[f.name_at:][:f.name_count])
}

// Folders first, then by name, and what both sides have next to each other
@(private="file")
found_before :: proc "contextless" (a, b: ^Found) -> bool {
	if a.is_folder != b.is_folder {
		return a.is_folder
	}
	if !strings.equal_fold(found_name(a), found_name(b)) {
		return strings.before_fold(found_name(a), found_name(b))
	}
	return a.side < b.side
}

// Makes the entries of a folder that was listed on both sides.
@(private="file")
found_add :: proc "contextless" (parent: u32) {
	above := &g_entries[parent]
	found := g_found[:g_found_count]
	dsa.sort(found, found_before)
	for i := 0; i < len(found); {
		f := &found[i]
		i += 1
		if g_entry_count == ENTRIES_MOST || above.depth == LEVELS_MOST {
			g_is_cut, g_step.failed = true, true
			break
		}
		index := u32(g_entry_count)
		g_entry_count += 1
		e := &g_entries[index]
		e^ = {name_at = f.name_at, name_count = f.name_count, is_folder = f.is_folder, parent = parent, depth = above.depth + 1}
		e.has[f.side], e.sizes[f.side] = true, f.size
		// exFAT and FAT32 take names that differ only in the case of letters for the same.
		if i < len(found) {
			other := &found[i]
			if other.side != f.side && other.is_folder == f.is_folder && strings.equal_fold(found_name(f), found_name(other)) {
				e.has[other.side], e.sizes[other.side] = true, other.size
				i += 1
			}
		}
		if above.last == 0 {
			above.first = index
		} else {
			g_entries[above.last].next = index
		}
		above.last = index
		for at := index; ; at = g_entries[at].parent {
			g_entries[at].pending += 1
			if at == 0 {
				break
			}
		}
	}
	state := State.Same
	switch {
	case g_step.failed: state = .Unreadable
	case !above.has[1]: state = .Left_Only
	case !above.has[0]: state = .Right_Only
	}
	entry_settle(parent, state)
}
