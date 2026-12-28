#+vet !unused-procedures
package git

import "lib:encoding/hex"
import "lib:strings"

// Names of commits: branches, tags and HEAD, each a file or a line in packed-refs, and what people type to tell which
// commit they mean. gitrepository-layout(5), gitrevisions(7)

REF_DEEP_MOST :: 5 // refs that only name another one, as git has it

// Whether a name can be that of a ref. It becomes a path, and may come from the repository. git-check-ref-format(1)
ref_is_name :: proc "contextless" (name: string) -> bool {
	if !is_path(name) || len(name) > PATH_BYTES_MOST - len(DIR) - 1 {
		return false
	}
	for i in 0 ..< len(name) {
		switch name[i] {
		case 0 ..= ' ', 0x7F, '~', '^', ':', '?', '*', '[', '\\':
			return false
		case '.':
			if i == 0 || name[i - 1] == '.' || name[i - 1] == '/' {
				return false
			}
		}
	}
	return true
}

// The commit, or whatever else, that a ref has. Its name is whole, such as HEAD or refs/heads/master.
ref_read :: proc "contextless" (s: ^Store, name: string) -> (id: Id, error: Error) {
	buffer: [PATH_BYTES_MOST]u8
	at := name
	for _ in 0 ..< REF_DEEP_MOST {
		text: string
		text, error = ref_text(s, at, &buffer)
		if error == .Missing {
			return packed_find(s, at)
		}
		if error != .None {
			return
		}
		if !begins(text, "ref:") {
			ok: bool
			id, ok = id_read(text)
			return id, .None if ok else .Damaged
		}
		at = strings.trim_controls(text[len("ref:"):])
	}
	return {}, .Too_Deep
}

// The name of the ref that another one stands for, such as the branch that HEAD is on, and "" if it has a commit itself.
ref_target :: proc "contextless" (s: ^Store, name: string, buffer: ^[PATH_BYTES_MOST]u8) -> (target: string, error: Error) {
	text := ref_text(s, name, buffer) or_return
	if !begins(text, "ref:") {
		return
	}
	target = strings.trim_controls(text[len("ref:"):])
	return target, .None if ref_is_name(target) else .Damaged
}

// What is in the file of a ref. The name may be in `buffer` itself.
@(private)
ref_text :: proc "contextless" (s: ^Store, name: string, buffer: ^[PATH_BYTES_MOST]u8) -> (text: string, error: Error) {
	if !ref_is_name(name) {
		return "", .Damaged
	}
	path: [PATH_BYTES_MOST]u8
	n := copy(path[:], DIR + "/")
	n += copy(path[n:], name)
	found := s.host.find(string(path[:n])) or_return
	if found.is_folder {
		return "", .Missing
	}
	count := s.host.load(string(path[:n]), 0, buffer[:]) or_return
	return strings.trim_controls(string(buffer[:count])), .None
}

@(private)
packed_find :: proc "contextless" (s: ^Store, name: string) -> (id: Id, error: Error) {
	rest := string(s.packed_refs)
	for line in line_next(&rest) {
		if len(line) == ID_DIGITS + 1 + len(name) && line[ID_DIGITS + 1:] == name {
			ok: bool
			id, ok = id_read(line)
			return id, .None if ok else .Damaged
		}
	}
	return {}, .Missing
}

// -- All of them --

Ref :: struct {
	name:      string, // whole. It stays until the next one
	id:        Id,
	peeled:    Id, // what the tag stands for
	is_peeled: bool, // that is known
}

// Goes through all below refs/, in no order. Set `store` before.
Refs :: struct {
	store:     ^Store,
	levels:    [16]struct { // our choice
		at:    u64,
		count: int, // of the path
	},
	depth:     int, // 0 before the start, and -1 for those that are packed
	path:      [PATH_BYTES_MOST]u8, // with .git/ before it
	rest:      string,
}

refs_next :: proc "contextless" (r: ^Refs) -> (ref: Ref, more: bool, error: Error) {
	host := &r.store.host
	if r.depth == 0 {
		r.levels[0] = {count = copy(r.path[:], DIR + "/refs")}
		r.depth, r.rest = 1, string(r.store.packed_refs)
	}
	for r.depth > 0 {
		level := &r.levels[r.depth - 1]
		found, there, wrong := host.list(string(r.path[:level.count]), &level.at)
		if wrong != .None && wrong != .Missing {
			return {}, false, wrong
		}
		if !there || wrong == .Missing {
			r.depth -= 1
			if r.depth == 0 {
				r.depth = -1
			}
			continue
		}
		if level.count + 1 + len(found.name) > len(r.path) {
			continue
		}
		r.path[level.count] = '/'
		count := level.count + 1 + copy(r.path[level.count + 1:], found.name)
		name := string(r.path[len(DIR) + 1:count])
		if !ref_is_name(name) || (len(name) > 5 && name[len(name) - 5:] == ".lock") {
			continue
		}
		if found.is_folder {
			if r.depth == len(r.levels) {
				return {}, false, .Too_Deep
			}
			r.levels[r.depth] = {count = count}
			r.depth += 1
			continue
		}
		if id, bad := ref_read(r.store, name); bad == .None { // or else it stands for one that is not there yet
			return {name = name, id = id}, true, .None
		}
	}
	for line in line_next(&r.rest) {
		if len(line) < ID_DIGITS + 2 || line[ID_DIGITS] != ' ' || !ref_is_name(line[ID_DIGITS + 1:]) {
			continue
		}
		ref.name = line[ID_DIGITS + 1:]
		ok: bool
		if ref.id, ok = id_read(line); !ok {
			continue
		}
		n := len(DIR) + 1 + copy(r.path[len(DIR) + 1:], ref.name)
		if other, wrong := host.find(string(r.path[:n])); wrong == .None && !other.is_folder {
			continue // which counts instead
		}
		if len(r.rest) > ID_DIGITS && r.rest[0] == '^' { // the next line is what it stands for
			ref.peeled, ref.is_peeled = id_read(r.rest[1:])
		}
		return ref, true, .None
	}
	return {}, false, .None
}

// -- What people type --

// What a name stands for: HEAD, a branch, a tag, the start of a hash of 4 digits or more, and behind it any of ~2, ^2,
// ^{commit}, ^{tree} and ^{}. gitrevisions(7)
revision_read :: proc "contextless" (s: ^Store, text: string) -> (id: Id, error: Error) {
	end := 0
	for end < len(text) && text[end] != '~' && text[end] != '^' {
		end += 1
	}
	id = name_read(s, text[:end]) or_return
	rest := text[end:]
	for rest != "" {
		sign := rest[0]
		rest = rest[1:]
		if sign == '^' && begins(rest, "{") {
			what := to_first(rest[1:], '}')
			if len(what) + 1 == len(rest) {
				return id, .Missing
			}
			rest = rest[len(what) + 2:]
			kind := kind_find(what)
			if what != "" && kind == .None {
				return id, .Missing
			}
			id, _ = peel(s, id, kind) or_return
			continue
		}
		digits := 0
		for digits < len(rest) && rest[digits] >= '0' && rest[digits] <= '9' {
			digits += 1
		}
		number := u64(1)
		if digits > 0 {
			ok: bool
			if number, ok = number_read(rest[:digits]); !ok {
				return id, .Missing
			}
			rest = rest[digits:]
		}
		if rest != "" && rest[0] != '~' && rest[0] != '^' {
			return id, .Missing
		}
		id, _ = peel(s, id, .Commit) or_return
		for number > 0 {
			data := object_expect(s, id, .Commit) or_return
			c := commit_read(data) or_return
			which := int(min(number, 1 << 30)) - 1 if sign == '^' else 0
			if which >= c.parent_count {
				return id, .Missing
			}
			id = commit_parent(&c, which)
			number = 0 if sign == '^' else number - 1
		}
	}
	return
}

@(private)
name_read :: proc "contextless" (s: ^Store, text: string) -> (id: Id, error: Error) {
	name := "HEAD" if text == "@" else text
	if len(name) == ID_DIGITS {
		if whole, ok := id_read(name); ok {
			return whole, .None
		}
	}
	if !ref_is_name(name) || len(name) > PATH_BYTES_MOST - 64 {
		return {}, .Missing
	}
	is_top := begins(name, "refs/") // beside those that have names like HEAD, in .git itself
	if to_first(name, '/') == name {
		is_top = true
		for i in 0 ..< len(name) {
			is_top &= name[i] >= 'A' && name[i] <= 'Z' || name[i] == '_'
		}
	}
	path: [PATH_BYTES_MOST]u8
	for before, i in ([?]string{"", "refs/", "refs/tags/", "refs/heads/", "refs/remotes/", "refs/remotes/"}) {
		if i == 0 && !is_top {
			continue
		}
		n := copy(path[:], before)
		n += copy(path[n:], name)
		n += copy(path[n:], "/HEAD" if i == 5 else "")
		id, error = ref_read(s, string(path[:n]))
		if error != .Missing {
			return
		}
	}
	return start_find(s, name)
}

// The object whose hash begins like that, if there is one alone.
@(private)
start_find :: proc "contextless" (s: ^Store, text: string) -> (id: Id, error: Error) {
	if len(text) < 4 || len(text) > ID_DIGITS {
		return {}, .Missing
	}
	low: Id
	for i in 0 ..< len(text) {
		digit := hex.digit_value(text[i])
		if digit > 15 {
			return {}, .Missing
		}
		low[i / 2] |= u8(digit) << (4 if i % 2 == 0 else 0)
	}
	found := false
	for number in 0 ..< s.pack_count {
		pack_begin(s, number) or_return
		at := index_find(s, number, &low) or_return
		for ; at < s.packs[number].count; at += 1 {
			other := index_id(s, number, at) or_return
			if digits_same(other, low) < len(text) {
				break
			}
			if found && other != id {
				return {}, .Ambiguous
			}
			id, found = other, true
		}
	}
	path: [80]u8
	loose_path(low, &path)
	folder := string(path[:len(DIR + "/objects/xx")])
	at: u64
	for {
		file, more, wrong := s.host.list(folder, &at)
		if wrong == .Missing || (wrong == .None && !more) {
			break
		}
		if wrong != .None {
			return {}, wrong
		}
		if len(file.name) != ID_DIGITS - 2 {
			continue
		}
		name: [ID_DIGITS]u8
		copy(name[:], folder[len(folder) - 2:])
		copy(name[2:], file.name)
		other, ok := id_read(string(name[:]))
		if !ok || digits_same(other, low) < len(text) {
			continue
		}
		if found && other != id {
			return {}, .Ambiguous
		}
		id, found = other, true
	}
	return id, .None if found else .Missing
}

@(private)
digits_same :: proc "contextless" (a, b: Id) -> int {
	for i in 0 ..< ID_BYTES {
		if different := a[i] ~ b[i]; different != 0 {
			return 2 * i + (1 if different < 16 else 0)
		}
	}
	return ID_DIGITS
}

// The start of a hash that is long enough to tell it from all others in packs. As many digits as git takes: about half
// of them would be the same by chance somewhere among that many objects, and 7 at least.
id_short :: proc "contextless" (s: ^Store, id: Id, text: ^[ID_DIGITS]u8) -> (short: string, error: Error) {
	id_write(id, text)
	name := id
	packs_begin(s) or_return
	bits := 0
	for rest := s.object_count; rest > 0; rest >>= 1 {
		bits += 1
	}
	digits := max(7, (bits + 1) / 2)
	for number in 0 ..< s.pack_count {
		count := s.packs[number].count
		at := index_find(s, number, &name) or_return
		for i in max(at, 1) - 1 ..< min(at + 2, count) {
			if other := index_id(s, number, i) or_return; other != id {
				digits = max(digits, digits_same(other, id) + 1)
			}
		}
	}
	return string(text[:min(digits, ID_DIGITS)]), .None
}
