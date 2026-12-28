package files

import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:ui"

/*
Renaming many files at once, as far as it needs no window and no volume: the new names, what is wrong with them, and an
order in which each name is free by the time that it is taken. Services 23.15
*/

Rule_Part :: enum u8 {
	Find,
	Replace,
	Prefix,
	Suffix,
	Number,
}

// As it is typed.
Rule :: [Rule_Part]Name

Trouble :: enum u8 {
	None,
	Same, // it keeps its name, which is fine
	Bad, // nothing can be named so
	Taken, // by something that keeps its name
	Twice, // two would get it
}

Rename :: struct {
	old, new:  string,
	is_folder: bool,
	trouble:   Trouble,
	now:       enum u8 {Old, Aside, New}, // which name it has
	waits:     u16, // for this one to give up its name, + 1
	placed:    bool, // in `steps`
}

Rename_Step :: struct {
	item:   u16,
	kind:   enum u8 {Straight, Aside, Back},
	begins: bool, // what is done as a whole or not at all: one, or all that go around in a circle
}

Rename_Plan :: struct {
	items:      [ENTRIES_MOST]Rename,
	count:      int,
	old_names:  ipc.Names, // of the items. Its own, as the folder is read again when it is done
	new_names:  ipc.Names,
	steps:      [ENTRIES_MOST * 3 / 2]Rename_Step, // a circle has at least two, and takes one step more
	step_count: int,
	troubles:   [Trouble]int,
	there:      Name_Table, // all names in the folder
	wanted:     Name_Table, // and the new ones
}

// Hashed by the letters without regard to case, with open addresses. Twice as many places as names, so there is an end.
Name_Table :: [2 * ENTRIES_MOST]struct {
	name: string, // "": free
	item: u16, // + 1, or 0 for what is not renamed
}

// Gives the place of a name in a table, which is free if the name is not there.
@(private="file")
table_place :: proc "contextless" (t: ^Name_Table, text: string) -> int {
	hash := u64(0xCBF29CE484222325) // FNV-1a, http://www.isthe.com/chongo/tech/comp/fnv/
	for i in 0 ..< len(text) {
		hash = (hash ~ u64(strings.lower(text[i]))) * 0x100000001B3
	}
	at := int((hash ~ hash >> 32) % u64(len(t)))
	for t[at].name != "" && !strings.equal_fold(t[at].name, text) {
		at = (at + 1) % len(t)
	}
	return at
}

/*
The new name: what is found is replaced, everywhere in the name; "*" stands for all in front of the ending. Then come the
prefix in front, and the suffix and the number in front of the ending. The digits at the end of the number count up, and
keep their width. Not ok if it is too long.
*/
rename_apply :: proc "contextless" (rule: ^Rule, old: string, is_folder: bool, index: int) -> (name: Name, ok: bool) {
	find, replace := ui.field_text(&rule[.Find]), ui.field_text(&rule[.Replace])
	body: Name
	ok = true
	add :: proc "contextless" (to: ^Name, text: string, ok: ^bool) {
		n := copy(to.bytes[to.count:], text)
		to.count += n
		ok^ &&= n == len(text)
	}
	dot := len(old) if is_folder else ending_at(old)
	switch find {
	case "":
		add(&body, old, &ok)
	case "*":
		add(&body, replace, &ok)
		at := body.count
		add(&body, old[dot:], &ok)
		dot = at
	case:
		for at := 0; at < len(old); {
			if len(old) - at >= len(find) && old[at:][:len(find)] == find {
				add(&body, replace, &ok)
				at += len(find)
			} else {
				add(&body, old[at:][:1], &ok)
				at += 1
			}
		}
		dot = body.count if is_folder else ending_at(ui.field_text(&body))
	}
	text := ui.field_text(&body)
	add(&name, ui.field_text(&rule[.Prefix]), &ok)
	add(&name, text[:dot], &ok)
	add(&name, ui.field_text(&rule[.Suffix]), &ok)
	number := ui.field_text(&rule[.Number])
	first := len(number)
	for first > 0 && len(number) - first < 9 && number[first - 1] >= '0' && number[first - 1] <= '9' {
		first -= 1
	}
	add(&name, number[:first], &ok)
	if first < len(number) {
		value, _ := strconv.read_u64(number[first:])
		buffer: [20]u8
		digits := strconv.format_u64(&buffer, value + u64(index))
		for _ in len(digits) ..< len(number) - first {
			add(&name, "0", &ok)
		}
		add(&name, digits, &ok)
	}
	add(&name, text[dot:], &ok)
	return
}

// What a volume takes as a name, as the service `exfat` has it.
name_good :: proc "contextless" (name: string) -> bool {
	for r in name {
		switch r {
		case 0 ..< ' ', 0x7F, '"', '*', '/', ':', '<', '>', '?', '\\', '|', 0xFFFD:
			return false
		}
	}
	return name != "" && name != "." && name != ".." && ipc.name_units(name) <= ipc.NAME_UNITS_MOST
}

// Finds all new names, and what is wrong with them. `entries` is all that is in the folder.
rename_check :: proc "contextless" (p: ^Rename_Plan, entries: []Entry, rule: ^Rule) {
	p.there = {} // one at a time: together they would go through the stack, which has no room for them
	p.wanted = {}
	p.troubles, p.step_count = {}, 0
	ipc.names_clear(&p.new_names)
	for &e in entries {
		if at := table_place(&p.there, e.name); p.there[at].name == "" {
			p.there[at] = {e.name, 0}
		}
	}
	for &item, i in p.items[:p.count] {
		if at := table_place(&p.there, item.old); p.there[at].name != "" {
			p.there[at].item = u16(i + 1)
		}
		new, ok := rename_apply(rule, item.old, item.is_folder, i)
		item.new = ipc.names_add(&p.new_names, ui.field_text(&new))
		item.trouble, item.now, item.waits, item.placed = .None, .Old, 0, false
		if !ok || !name_good(item.new) {
			item.trouble = .Bad
		} else if item.new == item.old {
			item.trouble = .Same
		}
	}
	for &item, i in p.items[:p.count] {
		if item.trouble == .Bad {
			continue
		}
		if at := table_place(&p.wanted, item.new); p.wanted[at].name == "" {
			p.wanted[at] = {item.new, u16(i + 1)}
		} else {
			first := &p.items[p.wanted[at].item - 1]
			first.trouble = .Twice if first.trouble != .Same else .Same
			item.trouble = .Twice if item.trouble != .Same else .Same
		}
	}
	for &item, i in p.items[:p.count] {
		if item.trouble == .None {
			if at := table_place(&p.there, item.new); p.there[at].name != "" {
				holder := int(p.there[at].item) - 1
				if holder < 0 {
					item.trouble = .Taken
				} else if holder != i { // else only the case of its letters changes
					item.waits = u16(holder + 1)
				}
			}
		}
		p.troubles[item.trouble] += 1
	}
}

rename_ready :: proc "contextless" (p: ^Rename_Plan) -> bool {
	return p.troubles[.None] > 0 && p.troubles[.None] + p.troubles[.Same] == p.count
}

/*
Puts the renames in order, once there is no trouble. Each waits for one other at most, and no two for the same one, as all
new names differ. So they form lines, which are done from their ends, and circles. One of a circle steps aside to a name
that nothing has, and goes to its own when the others are done.
*/
rename_order :: proc "contextless" (p: ^Rename_Plan) {
	add :: proc "contextless" (p: ^Rename_Plan, step: Rename_Step) {
		p.steps[p.step_count] = step
		p.step_count += 1
	}
	@(static) line: [ENTRIES_MOST]u16
	p.step_count = 0
	for i in 0 ..< p.count {
		if p.items[i].trouble != .None || p.items[i].placed {
			continue
		}
		count, at := 0, i
		circle := false
		for {
			p.items[at].placed = true
			line[count] = u16(at)
			count += 1
			next := int(p.items[at].waits) - 1
			circle = next == i
			if next < 0 || p.items[next].placed {
				break
			}
			at = next
		}
		if circle {
			add(p, {line[0], .Aside, true})
		}
		for n := count - 1; n >= (1 if circle else 0); n -= 1 {
			add(p, {line[n], .Straight, !circle})
		}
		if circle {
			add(p, {line[0], .Back, false})
		}
	}
}

// Gives something another name. `begins` as in Rename_Step: it can refuse to go on there. False if it was not done.
Rename_Do :: proc "contextless" (user_ptr: rawptr, from, to: string, begins: bool) -> bool

/*
Takes the steps. When one fails, what was done of its circle is undone, and nothing after it is tried. `now` of each item
says what became of it in any case. Returns the item that failed, or -1.
*/
rename_run :: proc "contextless" (p: ^Rename_Plan, aside: string, rename: Rename_Do, user_ptr: rawptr) -> (failed: int) {
	first := 0
	for step, at in p.steps[:p.step_count] {
		if step.begins {
			first = at
		}
		item := &p.items[step.item]
		from := aside if step.kind == .Back else item.old
		to := aside if step.kind == .Aside else item.new
		if rename(user_ptr, from, to, step.begins) {
			item.now = .Aside if step.kind == .Aside else .New
			continue
		}
		for back := at - 1; back >= first && !p.steps[at].begins; back -= 1 {
			undone := &p.items[p.steps[back].item]
			if !rename(user_ptr, aside if undone.now == .Aside else undone.new, undone.old, false) {
				break
			}
			undone.now = .Old
		}
		return int(step.item)
	}
	return -1
}
