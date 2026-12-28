package git_tool

import "lib:git"
import "lib:ipc"
import "lib:strconv"
import "lib:system/utility"
import "lib:time"

REFS_MOST :: 4096 // our choice

Named :: struct {
	name: string,
	id:   git.Id, // of the commit
}

g_history: git.History
g_refs: []Named
g_ref_count: int
g_ref_names: ipc.Names
g_head: string // the branch that HEAD is on
g_head_buffer: [git.PATH_BYTES_MOST]u8
g_head_id: git.Id
g_head_error: git.Error // of reading that, such as .Missing before the first commit
g_message: []u8 // a commit, while others are read
g_message_count: int

log_put :: proc "contextless" () {
	most := max(u64)
	if word, given := utility.option("n"); given {
		ok: bool
		if most, ok = strconv.parse_u64(word.text); !ok {
			utility.fail("-n needs a number, not ", word.text)
		}
	}
	_, is_short := utility.option("oneline")
	_, has_patch := utility.option("p")
	_, has_names := utility.option("name-status")
	refs_read()
	git.history_begin(&g_history, &g_store, g_paths[:g_path_count])
	has_start := false
	for r in g_revisions[:g_revision_count] {
		id, _, error := git.peel(&g_store, r.id, .Commit)
		check(error, "that revision")
		check(git.history_add(&g_history, id, r.is_out), "the history")
		has_start |= !r.is_out
	}
	if !has_start {
		id, error := git.revision_read(&g_store, "HEAD")
		if error == .Missing {
			utility.fail("there is no commit yet")
		}
		check(error, "HEAD")
		check(git.history_add(&g_history, id), "the history")
	}
	for count := u64(0); count < most; count += 1 {
		id, more, error := git.history_next(&g_history)
		check(error, "the history")
		if !more {
			break
		}
		if count > 0 && !is_short {
			put("\n")
		}
		c := commit_load(id)
		commit_put(id, &c, is_short)
		if (has_patch || has_names) && c.parent_count < 2 {
			commit_changes(&c, has_names, !is_short)
		}
	}
}

// Reads a commit to where it stays while other objects are read.
commit_load :: proc "contextless" (id: git.Id) -> git.Commit {
	data, error := git.object_expect(&g_store, id, .Commit)
	text: [git.ID_DIGITS]u8
	check(error, git.id_write(id, &text))
	c, wrong := git.commit_read(bytes_keep(&g_message, data))
	check(wrong, git.id_write(id, &text))
	return c
}

// Copies bytes into memory that grows with what it has to hold.
bytes_keep :: proc "contextless" (memory: ^[]u8, data: []u8) -> []u8 {
	if len(memory) < len(data) || memory^ == nil {
		if memory^ != nil {
			give(memory^)
		}
		bytes := max(2 * len(data), 64 << 10)
		memory^ = ipc.memory_new(bytes)[:bytes]
	}
	return memory[:copy(memory^, data)]
}

commit_put :: proc "contextless" (id: git.Id, c: ^git.Commit, is_short: bool) {
	color_put(.Name)
	if is_short {
		short_put(id)
		names_of_put(id)
		color_put(.None)
		put(" ")
		subject_put(c.message)
		put("\n")
		return
	}
	put("commit ")
	id_put(id)
	names_of_put(id)
	color_put(.None)
	put("\n")
	if c.parent_count > 1 {
		put("Merge:")
		for i in 0 ..< c.parent_count {
			put(" ")
			short_put(git.commit_parent(c, i))
		}
		put("\n")
	}
	put("Author: ")
	text_put(c.author.name)
	put("\nDate:   ")
	date_put(c.author)
	put("\n\n")
	message_put(c.message, "    ")
}

// As git has it: Fri Dec 25 18:30:00 2026 +0100
date_put :: proc "contextless" (p: git.Person) {
	days := "SunMonTueWedThuFriSat"
	months := "JanFebMarAprMayJunJulAugSepOctNovDec"
	d := time.date_with_offset(p.time, p.offset_min)
	day, month := int(time.weekday(d[0], d[1], d[2])) * 3, int(d[1] - 1) * 3
	put(days[day:day + 3], " ", months[month:month + 3], " ")
	utility.put_number(u64(d[2]))
	for part, i in d[3:] {
		put(" " if i == 0 else ":")
		two_put(part)
	}
	put(" ")
	utility.put_number(u64(d[0]))
	zone := u32(abs(p.offset_min))
	put(" -" if p.offset_min < 0 else " +")
	two_put(zone / 60)
	two_put(zone % 60)
}

two_put :: proc "contextless" (value: u32) {
	utility.put_bytes({'0' + u8(value / 10), '0' + u8(value % 10)})
}

// The lines of a message, without empty ones before and behind it, and with tabs as blanks so that they keep their place.
message_put :: proc "contextless" (message, before: string) {
	rest := message
	empty, is_first := 0, true
	for line in line_next(&rest) {
		text := line
		for len(text) > 0 && text[len(text) - 1] <= ' ' {
			text = text[:len(text) - 1]
		}
		if text == "" {
			empty += 1 if !is_first else 0
			continue
		}
		for ; empty > 0; empty -= 1 {
			put(before, "\n")
		}
		is_first = false
		put(before)
		column, from := 0, 0
		for i in 0 ..< len(text) {
			if text[i] == '\t' {
				text_put(text[from:i])
				from = i + 1
				for {
					put(" ")
					column += 1
					if column % 8 == 0 {
						break
					}
				}
			} else if text[i] & 0xC0 != 0x80 {
				column += 1
			}
		}
		text_put(text[from:])
		put("\n")
	}
}

line_next :: proc "contextless" (rest: ^string) -> (line: string, ok: bool) {
	if rest^ == "" {
		return
	}
	end := 0
	for end < len(rest^) && rest[end] != '\n' {
		end += 1
	}
	line = rest[:end]
	rest^ = rest[min(end + 1, len(rest^)):]
	return line, true
}

// The lines up to the first empty one, as one.
subject_put :: proc "contextless" (message: string) {
	rest := message
	is_first := true
	for line in line_next(&rest) {
		end := len(line)
		for end > 0 && line[end - 1] <= ' ' {
			end -= 1
		}
		if end == 0 {
			if is_first {
				continue
			}
			return
		}
		put("" if is_first else " ")
		is_first = false
		text_put(line[:end])
	}
}

// What a commit has different from its first parent.
commit_changes :: proc "contextless" (c: ^git.Commit, only_names, has_gap: bool) {
	old: git.Id
	if c.parent_count > 0 {
		id, _, error := git.peel(&g_store, git.commit_parent(c, 0), .Tree)
		if error == .Missing { // the older part of the history was left out
			text: [git.ID_DIGITS]u8
			put("" if !has_gap else "\n", "What it was made from is not in this repository: ", git.id_write(git.commit_parent(c, 0), &text), "\n")
			return
		}
		check(error, "its parent")
		old = id
	}
	trees_put(&old if c.parent_count > 0 else nil, &c.tree, only_names, has_gap)
}

// -- One object --

show_put :: proc "contextless" (words: []utility.Word) {
	_, only_names := utility.option("name-status")
	refs_read()
	count := len(words) - plain_count()
	for word in words[count:] {
		g_paths[g_path_count] = path_of(word.text)
		g_path_count += 1
	}
	if count == 0 {
		object_put("HEAD", only_names)
	}
	for word, i in words[:count] {
		if i > 0 {
			put("\n")
		}
		object_put(word.text, only_names)
	}
}

object_put :: proc "contextless" (name: string, only_names: bool) {
	colon := 0
	for colon < len(name) && name[colon] != ':' {
		colon += 1
	}
	id, error := git.revision_read(&g_store, name[:colon] if colon > 0 else "HEAD")
	check(error, name[:colon])
	mode := u32(0)
	if colon < len(name) { // a file or folder in it, from the top unless it begins with ./
		id, _, error = git.peel(&g_store, id, .Tree)
		check(error, name[:colon])
		path := name[colon + 1:]
		if git.begins(path, "./") || git.begins(path, "../") {
			path = path_of(path)
		}
		item, wrong := git.tree_find(&g_store, id, path)
		check(wrong if wrong != .None || item.mode != 0 else .Missing, name)
		id, mode = item.id, item.mode
	}
	if mode == git.MODE_MODULE {
		put("commit ")
		id_put(id)
		put(" of another repository\n")
		return
	}
	for _ in 0 ..< 16 { // as deep as tags of tags go
		kind, data, wrong := git.object_read(&g_store, id)
		check(wrong, name)
		switch kind {
		case .None:
		case .Commit:
			c := commit_load(id)
			commit_put(id, &c, false)
			commit_changes(&c, only_names, true)
		case .Blob:
			bytes_put(data)
			if len(data) > 0 && data[len(data) - 1] != '\n' && g_columns > 0 {
				utility.open_line()
			}
		case .Tree:
			color_put(.Name)
			put("tree ")
			text_put(name)
			color_put(.None)
			put("\n\n")
			for {
				item, bad := git.item_next(&data)
				check(bad, name)
				if item.mode == 0 {
					break
				}
				text_put(item.name)
				put("/\n" if item.mode == git.MODE_FOLDER else "\n")
			}
		case .Tag:
			t, bad := git.tag_read(bytes_keep(&g_message, data))
			check(bad, name)
			color_put(.Name)
			put("tag ")
			text_put(t.name)
			color_put(.None)
			put("\n")
			if t.tagger.name != "" {
				put("Tagger: ")
				text_put(t.tagger.name)
				put("\nDate:   ")
				date_put(t.tagger)
				put("\n")
			}
			put("\n")
			message_put(t.message, "")
			put("\n")
			id = t.object
			continue
		}
		return
	}
	check(.Too_Deep, name)
}

// -- Names of commits --

// All branches and tags, with the commits that they stand for.
refs_read :: proc "contextless" (always := false) {
	if g_columns == 0 && !always { // only a person reads them beside a commit
		return
	}
	target, error := git.ref_target(&g_store, "HEAD", &g_head_buffer)
	check(error, "HEAD")
	g_head = target
	g_head_id, g_head_error = git.ref_read(&g_store, "HEAD")
	g_refs = ([^]Named)(ipc.memory_new(REFS_MOST * size_of(Named)))[:REFS_MOST]
	r := git.Refs{store = &g_store}
	for {
		ref, more, wrong := git.refs_next(&r)
		check(wrong, "the branches")
		if !more || g_ref_count == len(g_refs) {
			break
		}
		id := ref.peeled if ref.is_peeled else ref.id
		if !ref.is_peeled && git.begins(ref.name, "refs/tags/") && !always {
			id, _, wrong = git.peel(&g_store, ref.id, .None)
			if wrong != .None {
				continue
			}
		}
		g_refs[g_ref_count] = {ipc.names_add(&g_ref_names, ref.name), id}
		g_ref_count += 1
	}
	for i in 1 ..< g_ref_count { // by their names
		ref := g_refs[i]
		j := i
		for ; j > 0 && is_before(ref.name, g_refs[j - 1].name); j -= 1 {
			g_refs[j] = g_refs[j - 1]
		}
		g_refs[j] = ref
	}
}

is_before :: proc "contextless" (a, b: string) -> bool {
	for i in 0 ..< min(len(a), len(b)) {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return len(a) < len(b)
}

// Behind a commit, what its names are.
names_of_put :: proc "contextless" (id: git.Id) {
	if g_ref_count == 0 {
		return
	}
	count := 0
	next :: proc "contextless" (count: ^int) {
		put(" (" if count^ == 0 else ", ")
		count^ += 1
	}
	is_head := g_head_error == .None && g_head_id == id
	if is_head {
		next(&count)
		put("HEAD -> " if g_head != "" else "HEAD")
		text_put(name_short(g_head))
	}
	for ref in g_refs[:g_ref_count] {
		if ref.id != id || (is_head && ref.name == g_head) {
			continue
		}
		next(&count)
		put("tag: " if git.begins(ref.name, "refs/tags/") else "")
		text_put(name_short(ref.name))
	}
	put(")" if count > 0 else "")
}

name_short :: proc "contextless" (name: string) -> string {
	for start in ([?]string{"refs/heads/", "refs/tags/", "refs/remotes/", "refs/"}) {
		if git.begins(name, start) {
			return name[len(start):]
		}
	}
	return name
}

names_put :: proc "contextless" (start: string) {
	refs_read(always = true)
	is_branch := start == "refs/heads/"
	if is_branch && g_head == "" {
		check(g_head_error, "HEAD")
		color_put(.New)
		put("* (HEAD detached at ")
		short_put(g_head_id)
		put(")\n")
		color_put(.None)
	}
	_, has_all := utility.option("a")
	for ref in g_refs[:g_ref_count] {
		is_far := is_branch && has_all && git.begins(ref.name, "refs/remotes/")
		if !git.begins(ref.name, start) && !is_far {
			continue
		}
		is_current := is_branch && ref.name == g_head
		color_put(.New if is_current else .Gone if is_far else .None)
		put("* " if is_current else "  " if is_branch else "")
		text_put(ref.name[len("refs/") if is_far else len(start):])
		color_put(.None)
		put("\n")
	}
}
