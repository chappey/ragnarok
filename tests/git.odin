package tests

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:crypto/hash"
import "lib:git"
import "lib:inflate"

// A disk with a repository, in memory
@(private = "file")
g_disk: map[string][]u8
@(private = "file")
g_taken: map[rawptr]int // what the library has, and how much
@(private = "file")
g_wrong_gives: int

@(private = "file")
disk_find :: proc "contextless" (path: string) -> (found: git.Found, error: git.Error) {
	context = runtime.default_context()
	if bytes, ok := g_disk[path]; ok {
		return {size = u64(len(bytes)), modified = 100}, .None
	}
	for name in g_disk {
		if strings.has_prefix(name, path) && len(name) > len(path) && name[len(path)] == '/' {
			return {is_folder = true}, .None
		}
	}
	return {}, .Missing
}

@(private = "file")
disk_load :: proc "contextless" (path: string, offset: u64, into: []u8) -> (count: int, error: git.Error) {
	context = runtime.default_context()
	bytes, ok := g_disk[path]
	if !ok {
		return 0, .Missing
	}
	return copy(into, bytes[min(int(min(offset, 1 << 40)), len(bytes)):]), .None
}

@(private = "file")
disk_list :: proc "contextless" (folder: string, at: ^u64) -> (found: git.Found, more: bool, error: git.Error) {
	context = runtime.default_context()
	start := 0 if folder == "" else len(folder) + 1
	names: [dynamic]string
	defer delete(names)
	for name in g_disk {
		if folder == "" || (strings.has_prefix(name, folder) && len(name) > len(folder) && name[len(folder)] == '/') {
			child := name[start:]
			if slash := strings.index_byte(child, '/'); slash >= 0 {
				child = child[:slash]
			}
			if !slice.contains(names[:], child) {
				append(&names, child)
			}
		}
	}
	if len(names) == 0 {
		return {}, false, .Missing
	}
	slice.sort(names[:])
	if at^ >= u64(len(names)) {
		return
	}
	name := names[at^]
	at^ += 1
	bytes, is_file := g_disk[strings.concatenate({folder, "/", name}, context.temp_allocator) if folder != "" else name]
	return {name, u64(len(bytes)), 100, !is_file}, true, .None
}

@(private = "file")
disk_take :: proc "contextless" (bytes: int) -> []u8 {
	context = runtime.default_context()
	if bytes > 1 << 26 {
		return nil
	}
	memory, _ := runtime.mem_alloc_bytes(bytes, 16)
	g_taken[raw_data(memory)] = bytes
	return memory
}

@(private = "file")
disk_give :: proc "contextless" (memory: []u8) {
	context = runtime.default_context()
	g_wrong_gives += 1 if g_taken[raw_data(memory)] != len(memory) else 0
	delete_key(&g_taken, raw_data(memory))
	runtime.mem_free(raw_data(memory))
}

@(private = "file")
disk_free :: proc() {
	context = runtime.default_context()
	for at in g_taken {
		runtime.mem_free(at)
	}
	clear(&g_taken)
}

// -- Writing one --

@(private = "file")
zlib_of :: proc(bytes: []u8) -> []u8 {
	n := len(bytes)
	sum := inflate.adler_32(bytes)
	return slice.concatenate([][]u8{{0x78, 0x01, 1, u8(n), u8(n >> 8), ~u8(n), ~u8(n >> 8)}, bytes, big(sum)}, context.temp_allocator)
}

@(private = "file")
big :: proc(v: u32) -> []u8 {
	return slice.clone([]u8{u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)}, context.temp_allocator)
}

@(private = "file")
sha1_of :: proc(bytes: []u8) -> git.Id {
	h: hash.Sha1
	hash.sha1_begin(&h)
	hash.sha1_add(&h, bytes)
	return hash.sha1_end(&h)
}

@(private = "file")
hex_of :: proc(id: git.Id) -> string {
	text: [git.ID_DIGITS]u8
	return strings.clone(git.id_write(id, &text), context.temp_allocator)
}

@(private = "file")
Made :: struct {
	kind: git.Kind,
	data: []u8,
	id:   git.Id,
	from: int, // what it is a delta to in the pack, or -1
}

@(private = "file")
made_add :: proc(all: ^[dynamic]Made, kind: git.Kind, data: string, from := -1) -> git.Id {
	bytes := transmute([]u8)strings.clone(data, context.temp_allocator)
	id := git.object_hash(kind, bytes)
	append(all, Made{kind, bytes, id, from})
	return id
}

@(private = "file")
loose_write :: proc(m: Made) {
	name := hex_of(m.id)
	header: [32]u8
	g_disk[fmt.tprintf(".git/objects/%s/%s", name[:2], name[2:])] = zlib_of(slice.concatenate([][]u8{git.header_write(&header, m.kind, u64(len(m.data))), m.data}, context.temp_allocator))
}

// The same start is copied, and the rest comes along.
@(private = "file")
delta_of :: proc(old, new: []u8) -> []u8 {
	size :: proc(out: ^[dynamic]u8, value: int) {
		v := value
		for v >= 0x80 {
			append(out, u8(v) | 0x80)
			v >>= 7
		}
		append(out, u8(v))
	}
	out := make([dynamic]u8, context.temp_allocator)
	size(&out, len(old))
	size(&out, len(new))
	same := 0
	for same < min(len(old), len(new), 0xFFFF) && old[same] == new[same] {
		same += 1
	}
	if same > 0 {
		append(&out, 0x80 | 0x10 | 0x20, u8(same), u8(same >> 8))
	}
	for rest := new[same:]; len(rest) > 0; {
		n := min(len(rest), 127)
		append(&out, u8(n))
		append(&out, ..rest[:n])
		rest = rest[n:]
	}
	return out[:]
}

@(private = "file")
pack_write :: proc(all: []Made) {
	pack := make([dynamic]u8, context.temp_allocator)
	append(&pack, "PACK")
	append(&pack, ..big(2))
	append(&pack, ..big(u32(len(all))))
	places := make([]int, len(all), context.temp_allocator)
	for m, i in all {
		places[i] = len(pack)
		data, type := m.data, u8(m.kind)
		if m.from >= 0 {
			data, type = delta_of(all[m.from].data, m.data), 6 if i % 2 == 0 else 7
		}
		size := len(data)
		append(&pack, type << 4 | u8(size & 15) | (0x80 if size > 15 else 0))
		for size >>= 4; size > 0; size >>= 7 {
			append(&pack, u8(size & 0x7F) | (0x80 if size > 0x7F else 0))
		}
		if type == 6 {
			back := places[i] - places[m.from]
			bytes := [3]u8{u8(back & 0x7F), 0, 0}
			count := 1
			for back >>= 7; back > 0; back >>= 7 {
				back -= 1
				bytes[count] = 0x80 | u8(back & 0x7F)
				count += 1
			}
			for count > 0 {
				count -= 1
				append(&pack, bytes[count])
			}
		} else if type == 7 {
			id := all[m.from].id
			append(&pack, ..id[:])
		}
		append(&pack, ..zlib_of(data))
	}
	sum := sha1_of(pack[:])
	append(&pack, ..sum[:])

	order := make([]int, len(all), context.temp_allocator)
	for &o, i in order {
		o = i
	}
	context.user_ptr = raw_data(all)
	slice.sort_by(order, proc(a, b: int) -> bool {
		list := ([^]Made)(context.user_ptr)
		return hex_of(list[a].id) < hex_of(list[b].id)
	})
	index := make([dynamic]u8, context.temp_allocator)
	append(&index, 0xFF, 't', 'O', 'c')
	append(&index, ..big(2))
	for first in 0 ..< 256 {
		count := u32(0)
		for m in all {
			count += 1 if int(m.id[0]) <= first else 0
		}
		append(&index, ..big(count))
	}
	for o in order {
		id := all[o].id
		append(&index, ..id[:])
	}
	for _ in order {
		append(&index, ..big(0)) // nobody looks at these CRCs
	}
	for o in order {
		append(&index, ..big(u32(places[o])))
	}
	append(&index, ..sum[:])
	sum = sha1_of(index[:])
	append(&index, ..sum[:])
	g_disk[".git/objects/pack/pack-1.pack"] = pack[:]
	g_disk[".git/objects/pack/pack-1.idx"] = index[:]
}

@(private = "file")
Entry :: struct {
	path: string,
	text: string,
}

@(private = "file")
index_write :: proc(entries: []Entry, version: u32) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	append(&out, "DIRC")
	append(&out, ..big(version))
	append(&out, ..big(u32(len(entries))))
	before := ""
	for e in entries {
		start := len(out)
		for v in ([10]u32{0, 0, 50, 0, 0, 0, git.MODE_FILE, 0, 0, u32(len(e.text))}) {
			append(&out, ..big(v))
		}
		id := git.object_hash(.Blob, transmute([]u8)e.text)
		append(&out, ..id[:])
		append(&out, 0, u8(len(e.path)))
		if version == 4 {
			same := strings.prefix_length(before, e.path)
			append(&out, u8(len(before) - same))
			append(&out, e.path[same:])
			append(&out, 0)
			before = e.path
			continue
		}
		append(&out, e.path)
		append(&out, 0)
		for (len(out) - start) % 8 != 0 {
			append(&out, 0)
		}
	}
	sum := sha1_of(out[:])
	append(&out, ..sum[:])
	return out[:]
}

// Three commits on one another and one beside them, a merge, a tag, and an index with three changes in it. Half of the
// objects are in a pack.
@(private = "file")
repository_make :: proc(version: u32) -> (all: [dynamic]Made, merge: git.Id) {
	g_disk = make(map[string][]u8, context.temp_allocator)
	all = make([dynamic]Made, context.temp_allocator)
	raw :: proc(id: git.Id) -> string {
		copy := id
		return strings.clone(string(copy[:]), context.temp_allocator)
	}
	parent: git.Id
	commits: [5]git.Id
	long := strings.repeat("a line that stays\n", 40, context.temp_allocator)
	last_blob, last_tree := -1, -1
	for i in 0 ..< 4 {
		blob := made_add(&all, .Blob, fmt.tprintf("%snumber %d\n", long, i), last_blob)
		last_blob = len(all) - 1
		folder := made_add(&all, .Tree, fmt.tprintf("100644 deep.txt\x00%s", raw(blob)))
		tree := made_add(&all, .Tree, fmt.tprintf("100644 a.txt\x00%s40000 b\x00%s%s", raw(blob), raw(folder), fmt.tprintf("100644 c%d\x00%s", i, raw(blob)) if i > 1 else ""), last_tree)
		last_tree = len(all) - 1
		if i == 3 {
			parent = commits[1]
		}
		text := fmt.tprintf("tree %s\n%sauthor A <a@b> %d +0100\ncommitter C <c@d> %d -0230\n\nCommit %d\n\nMore\n", hex_of(tree), fmt.tprintf("parent %s\n", hex_of(parent)) if i > 0 else "", 1000 + i, 1000 + i, i)
		commits[i] = made_add(&all, .Commit, text)
		parent = commits[i]
	}
	tree := string(all[len(all) - 2].data)
	merge_tree := git.object_hash(.Tree, transmute([]u8)tree)
	commits[4] = made_add(&all, .Commit, fmt.tprintf("tree %s\nparent %s\nparent %s\nauthor A <a@b> 2000 +0000\ncommitter C <c@d> 2000 +0000\n\nBoth\n", hex_of(merge_tree), hex_of(commits[2]), hex_of(commits[3])))
	tag := made_add(&all, .Tag, fmt.tprintf("object %s\ntype commit\ntag v1\ntagger A <a@b> 3000 +0000\n\nThe first\n", hex_of(commits[1])))
	pack_write(all[:10])
	for m in all[10:] {
		loose_write(m)
	}
	g_disk[".git/HEAD"] = transmute([]u8)string("ref: refs/heads/main\n")
	g_disk[".git/refs/heads/main"] = transmute([]u8)fmt.tprintf("%s\n", hex_of(commits[4]))
	g_disk[".git/packed-refs"] = transmute([]u8)fmt.tprintf("# pack-refs with: peeled\n%s refs/heads/main\n%s refs/remotes/x/old\n%s refs/tags/v1\n^%s\n", hex_of(commits[0]), hex_of(commits[2]), hex_of(tag), hex_of(commits[1]))
	g_disk[".git/config"] = transmute([]u8)string("[core]\n\trepositoryformatversion = 0\n\tignorecase = true\n[alias]\n\tx = !halt\n")
	now := fmt.tprintf("%snumber 3\n", long)
	g_disk[".git/index"] = index_write({{"a.txt", now}, {"b/deep.txt", "staged\n"}, {"b/new", "new\n"}, {"gone", "gone\n"}}, version)
	text, _ := strings.replace_all(now, "\n", "\r\n", context.temp_allocator) // as another system has it
	g_disk["a.txt"] = transmute([]u8)text
	return all, commits[4]
}

// Reads all that there is, which has to end whatever the disk has, and says what status tells.
@(private = "file")
repository_read :: proc(all: []Made, s: ^git.Store) -> (told: string, commits, objects: int) {
	b := strings.builder_make(context.temp_allocator)
	if error := git.open(s, {disk_find, disk_load, disk_list, disk_take, disk_give}); error != .None {
		return fmt.tprint(error), 0, 0
	}
	for m in all {
		kind, data, error := git.object_read(s, m.id)
		objects += 1 if error == .None && kind == m.kind && string(data) == string(m.data) else 0
	}
	for name in ([]string{"HEAD", "main", "v1", "v1^{tree}", "HEAD~2", "HEAD^2", "x/old", hex_of(all[0].id)[:6]}) {
		if id, error := git.revision_read(s, name); error == .None {
			text: [git.ID_DIGITS]u8
			git.id_short(s, id, &text)
		}
	}
	refs := git.Refs{store = s}
	for {
		_, more, _ := git.refs_next(&refs)
		if !more {
			break
		}
	}
	head, error := git.revision_read(s, "HEAD")
	if error != .None {
		return fmt.tprint(error), 0, objects
	}
	history: git.History
	git.history_begin(&history, s, nil)
	git.history_add(&history, head)
	for {
		_, more, _ := git.history_next(&history)
		if !more {
			break
		}
		commits += 1
	}
	git.history_end(&history)

	st := new(git.Status, context.temp_allocator)
	d := new(git.Tree_Diff, context.temp_allocator)
	defer {
		git.status_end(st)
		git.tree_diff_end(d)
	}
	tree: git.Id
	if tree, _, error = git.peel(s, head, .Tree); error != .None {
		return fmt.tprint(error), commits, objects
	}
	if error = git.status_open(st, s); error == .None {
		error = git.status_scan(st, nil, true)
	}
	if error == .None {
		error = git.tree_diff_begin(d, s, nil, &tree, nil)
	}
	lines := git.Status_Lines{status = st, head = d}
	for error == .None {
		line: git.Line
		more: bool
		if line, more, error = git.status_next(&lines); !more {
			break
		}
		fmt.sbprintf(&b, "%c%c %s, ", line.index, line.work, line.path)
	}
	for u in st.untracked[:st.untracked_count] {
		if git.untracked_counts(u) {
			fmt.sbprintf(&b, "?? %s%s, ", u.path, "/" if u.is_folder else "")
		}
	}
	return strings.to_string(b) if error == .None else fmt.tprint(error), commits, objects
}

// What was written is read back, and a repository that somebody has damaged ends in an error or in something, but ends.
@(test)
git_reads_repositories :: proc(t: ^testing.T) {
	s := new(git.Store)
	defer free(s)
	defer disk_free()
	dice: Dice
	whole := 0
	for round in 0 ..< 1500 {
		all, _ := repository_make(4 if round % 2 == 0 else 2)
		g_disk[".gitignore"] = transmute([]u8)string("*.o\n!keep.o\n/build/\n")
		g_disk["b/new"] = transmute([]u8)string("other\n")
		for path in ([]string{"x.o", "keep.o", "build/y", "more/z", "more/w.o", "only/w.o"}) {
			g_disk[path] = nil
		}
		if round >= 2 {
			paths, _ := slice.map_keys(g_disk, context.temp_allocator)
			slice.sort(paths)
			path := paths[roll(&dice, len(paths))]
			bytes := slice.clone(g_disk[path], context.temp_allocator)
			if len(bytes) > 0 {
				damage(&dice, bytes)
				if path == ".git/index" && roll(&dice, 2) == 0 { // as somebody would who means it
					sum := sha1_of(bytes[:len(bytes) - 20])
					copy(bytes[len(bytes) - 20:], sum[:])
				}
				g_disk[path] = bytes if roll(&dice, 4) > 0 else bytes[:roll(&dice, len(bytes))]
			}
		}
		s^ = {}
		told, commits, objects := repository_read(all[:], s)
		if round < 2 {
			testing.expect_value(t, told, "MD b/deep.txt, AM b/new, D  c3, AD gone, ?? .gitignore, ?? keep.o, ?? more/, ")
			testing.expect_value(t, commits, 5)
			testing.expect_value(t, objects, len(all))
		}
		whole += 1 if objects == len(all) else 0
		disk_free()
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, g_wrong_gives, 0)
	testing.expect(t, whole > 100 && whole < 1500)
}

// What the hash would catch, so these see it only here.
@(test)
git_objects_survive_damage :: proc(t: ^testing.T) {
	dice: Dice
	all, _ := repository_make(2)
	for _ in 0 ..< 20000 {
		m := all[roll(&dice, len(all))]
		bytes := slice.clone(m.data, context.temp_allocator)
		damage(&dice, bytes)
		bytes = bytes[:len(bytes) - roll(&dice, len(bytes)) if roll(&dice, 3) == 0 else len(bytes)]
		if c, error := git.commit_read(bytes); error == .None {
			for i in 0 ..< c.parent_count {
				git.commit_parent(&c, i)
			}
		}
		git.tag_read(bytes)
		for {
			item, error := git.item_next(&bytes)
			if error != .None || item.mode == 0 {
				break
			}
			testing.expect(t, git.is_path(item.name))
		}
	}
	for bad in ([]string{"", "/", "a//b", "..", "a/../b", ".git", "a/.GIT/b", "a/", "./a", "a\x00b"}) {
		testing.expect(t, !git.is_path(bad))
	}
	for bad in ([]string{"refs/../x", "a..b", "a b", "refs/.x", "a~", "a\\b"}) {
		testing.expect(t, !git.ref_is_name(bad))
	}
	free_all(context.temp_allocator)
}

// gitignore(5), "PATTERN FORMAT"
@(test)
git_patterns_fit :: proc(t: ^testing.T) {
	Case :: struct {
		pattern, path: string,
		fits:          bool,
	}
	for c in ([]Case {
		{"*.o", "a.o", true},
		{"*.o", "a/b.o", false},
		{"a/**/b", "a/b", true},
		{"a/**/b", "a/x/y/b", true},
		{"a/**/b", "a/xb", false},
		{"**/b", "x/y/b", true},
		{"a/**", "a/x/y", true},
		{"a/**", "a", false},
		{"[!a-c]?", "dx", true},
		{"[!a-c]?", "bx", false},
		{"[[:digit:]]*", "7up", true},
		{"\\*", "*", true},
		{"\\*", "a", false},
		{"a[", "a[", false},
		{"**/a*b/**/c*d", "x/a1b/2/3/c4d", true},
	}) {
		testing.expectf(t, git.glob_fits(c.pattern, c.path) == c.fits, "%s %s", c.pattern, c.path)
	}
	// These would take for ever if every way was tried.
	long := strings.concatenate({strings.repeat("a", 1000, context.temp_allocator), "b"}, context.temp_allocator)
	testing.expect(t, !git.glob_fits(strings.repeat("*a", 200, context.temp_allocator), long))
	testing.expect(t, !git.glob_fits(strings.concatenate({strings.repeat("**/a*/", 100, context.temp_allocator), "x"}, context.temp_allocator), strings.repeat("a/", 400, context.temp_allocator)))
	free_all(context.temp_allocator)
}

// Names from strangers, for people and for a screen.
@(test)
git_names_command_nothing :: proc(t: ^testing.T) {
	foul := "a\e]0;x\a\n\t\x7F\u009B31m\u00E9b\xC2"
	room: [64]u8
	testing.expect_value(t, git.text_clean(foul, room[:]), "a?]0;x?????31m\u00E9b\xC2")
	testing.expect_value(t, git.text_clean(foul, room[:4]), "a?]0")

	Case :: struct {
		path, screen, pipe: string,
	}
	quoted: [git.QUOTED_BYTES_MOST]u8
	for c in ([]Case {
		{"x \u00E9", "a/x \u00E9", "a/x \u00E9"},
		{"q\"\u009B1m", `"a/q\"?1m"`, "\"a/q\\\"\u009B1m\""},
		{"\e\n\t\\", `"a/\033\n\t\\"`, `"a/\033\n\t\\"`},
	}) {
		testing.expect_value(t, git.path_quote("a/", c.path, &quoted, false, for_screen = true), c.screen)
		testing.expect_value(t, git.path_quote("a/", c.path, &quoted, false, for_screen = false), c.pipe)
	}
	testing.expect_value(t, git.path_quote("", "x y", &quoted, true, true), `"x y"`)
	long := strings.repeat("\x01", git.PATH_BYTES_MOST, context.temp_allocator)
	testing.expect_value(t, len(git.path_quote("a/", long, &quoted, false, true)), 4 * git.PATH_BYTES_MOST + 4)
	free_all(context.temp_allocator)
}

@(test)
git_index_needs_paths :: proc(t: ^testing.T) {
	s := new(git.Store)
	defer free(s)
	defer disk_free()
	for version in ([]u32{2, 4}) {
		for entries in ([][]Entry{{{"", "x"}}, {{"", "x"}, {"", "y"}}, {{"", "x"}, {"a", "y"}}}) {
			repository_make(version)
			g_disk[".git/index"] = index_write(entries, version)
			s^ = {}
			testing.expect_value(t, git.open(s, {disk_find, disk_load, disk_list, disk_take, disk_give}), git.Error.None)
			_, error := git.index_open(s)
			testing.expect_value(t, error, git.Error.Damaged)
			disk_free()
			free_all(context.temp_allocator)
		}
	}
}

// -- Changing one --

@(private = "file")
g_new: struct { // the file that is being written
	path:   string,
	bytes:  [dynamic]u8,
	calls:  int, // of the writer
	fails:  int, // from this call on nothing works, as if the power was gone. 0: never
}

@(private = "file")
step :: proc "contextless" () -> git.Error {
	g_new.calls += 1
	return .Disk if g_new.fails > 0 && g_new.calls >= g_new.fails else .None
}

@(private = "file")
DISK_WRITER :: git.Writer {
	folder = proc "contextless" (path: string) -> git.Error {
		return step()
	},
	begin = proc "contextless" (path: string) -> git.Error {
		context = runtime.default_context()
		g_new.path = strings.clone(path, context.temp_allocator)
		g_new.bytes = make([dynamic]u8, context.temp_allocator)
		return step()
	},
	put = proc "contextless" (bytes: []u8) -> git.Error {
		context = runtime.default_context()
		append(&g_new.bytes, ..bytes)
		return step()
	},
	keep = proc "contextless" () -> git.Error {
		context = runtime.default_context()
		if error := step(); error != .None {
			return error
		}
		g_disk[g_new.path] = slice.clone(g_new.bytes[:], context.temp_allocator)
		return .None
	},
	forget = proc "contextless" () {},
}

@(private = "file")
disk_open :: proc(t: ^testing.T, s: ^git.Store) {
	s^ = {}
	testing.expect_value(t, git.open(s, {disk_find, disk_load, disk_list, disk_take, disk_give}), git.Error.None)
	s.writer = DISK_WRITER
}

@(private = "file")
add_all :: proc(s: ^git.Store, paths: ..string) -> git.Error {
	a := new(git.Adding, context.temp_allocator)
	defer git.add_end(a)
	return git.add(a, s, paths, 1000)
}

@(private = "file")
commit_all :: proc(s: ^git.Store, message: string) -> (id: git.Id, error: git.Error) {
	c := new(git.Committing, context.temp_allocator)
	c^ = {who = "Å Name <a@b>", time = 1700000000, offset_min = -210, message = message}
	error = git.commit(s, c)
	return c.id, error
}

// The tree of all working files, made another way: folder by folder.
@(private = "file")
tree_of :: proc(folder: string) -> git.Id {
	Entry :: struct {
		key, name: string,
		is_folder: bool,
	}
	entries := make([dynamic]Entry, context.temp_allocator)
	at: u64
	for {
		found, more, _ := disk_list(folder, &at)
		if !more {
			break
		}
		if found.name != ".git" {
			name := strings.clone(found.name, context.temp_allocator)
			append(&entries, Entry{strings.concatenate({name, "/"}, context.temp_allocator) if found.is_folder else name, name, found.is_folder})
		}
	}
	slice.sort_by(entries[:], proc(a, b: Entry) -> bool { return a.key < b.key })
	out := make([dynamic]u8, context.temp_allocator)
	for e in entries {
		path := strings.concatenate({folder, "/", e.name}, context.temp_allocator) if folder != "" else e.name
		id := tree_of(path) if e.is_folder else git.object_hash(.Blob, g_disk[path])
		append(&out, "40000 " if e.is_folder else "100644 ")
		append(&out, e.name)
		append(&out, 0)
		append(&out, ..id[:])
	}
	return git.object_hash(.Tree, out[:])
}

@(private = "file")
commit_check :: proc(t: ^testing.T, s: ^git.Store, id: git.Id, message: string, parents: int, loc := #caller_location) {
	disk_open(t, s) // so that nothing is known from before
	head, error := git.revision_read(s, "HEAD")
	testing.expect_value(t, error, git.Error.None, loc)
	testing.expect_value(t, head, id, loc)
	data, wrong := git.object_expect(s, id, .Commit)
	testing.expect_value(t, wrong, git.Error.None, loc)
	c, bad := git.commit_read(data)
	testing.expect_value(t, bad, git.Error.None, loc)
	testing.expect_value(t, c.message, message, loc)
	testing.expect_value(t, c.author, git.Person{"Å Name <a@b>", 1700000000, -210}, loc)
	testing.expect_value(t, c.committer, c.author, loc)
	testing.expect_value(t, c.parent_count, parents, loc)
	testing.expect_value(t, c.tree, tree_of(""), loc)
}

@(private = "file")
disk_make :: proc(t: ^testing.T, s: ^git.Store) {
	g_disk = make(map[string][]u8, context.temp_allocator)
	g_new = {}
	s^ = {host = {disk_find, disk_load, disk_list, disk_take, disk_give}, writer = DISK_WRITER}
	made, error := git.init(s)
	testing.expect(t, made && error == .None)
	for path in ([]string{"a", "a.txt", "b/c/d/e", "b/c/f", "b.c", "b0", "\u00E9/x y"}) {
		g_disk[path] = transmute([]u8)fmt.tprintf("this is %s\n", path)
	}
	g_disk["empty"] = nil
	disk_open(t, s)
}

@(test)
git_makes_commits :: proc(t: ^testing.T) {
	s := new(git.Store)
	defer free(s)
	defer disk_free()
	disk_make(t, s)
	_, error := commit_all(s, "too early\n")
	testing.expect_value(t, error, git.Error.Nothing)
	testing.expect_value(t, add_all(s, ""), git.Error.None)
	first, wrong := commit_all(s, "First\n")
	testing.expect_value(t, wrong, git.Error.None)
	commit_check(t, s, first, "First\n", 0)
	_, error = commit_all(s, "again\n")
	testing.expect_value(t, error, git.Error.Nothing)

	// A change, a file that is gone with its folders, and a file in place of a folder
	g_disk["a"] = transmute([]u8)string("another\n")
	delete_key(&g_disk, "b/c/d/e")
	delete_key(&g_disk, "b/c/f")
	g_disk["b/c"] = transmute([]u8)string("a file now\n")
	testing.expect_value(t, add_all(s, ""), git.Error.None)
	g_disk[".git/HEAD"] = transmute([]u8)string("ref: refs/heads/feat/new\n") // which has no commit yet
	g_disk[".git/packed-refs"] = transmute([]u8)fmt.tprintf("%s refs/heads/feat/new\n", hex_of(first)) // or rather only there
	delete_key(&g_disk, ".git/refs/heads/main")
	disk_open(t, s)
	second, bad := commit_all(s, "Second\n\nWith more\n")
	testing.expect_value(t, bad, git.Error.None)
	commit_check(t, s, second, "Second\n\nWith more\n", 1)
	testing.expect_value(t, string(g_disk[".git/refs/heads/feat/new"]), fmt.tprintf("%s\n", hex_of(second)))

	// Without a branch it is HEAD that moves.
	g_disk[".git/HEAD"] = transmute([]u8)fmt.tprintf("%s\n", hex_of(first))
	third: git.Id
	third, bad = commit_all(s, "Third\n")
	testing.expect_value(t, bad, git.Error.None)
	commit_check(t, s, third, "Third\n", 1)

	// What only another git can finish, and what a repository must not make us write over
	Case :: struct {
		path, text: string,
		error:      git.Error,
	}
	for c in ([]Case {
		{".git/MERGE_HEAD", "x", .Unfinished},
		{".git/HEAD.lock", "", .Locked},
		{".git/HEAD", "ref: index\n", .Damaged},
		{".git/HEAD", "ref: ../a\n", .Damaged},
	}) {
		g_disk["a"] = transmute([]u8)fmt.tprintf("for %s", c.text)
		disk_open(t, s)
		testing.expect_value(t, add_all(s, "a"), git.Error.None)
		before, had := g_disk[c.path]
		index := g_disk[".git/index"]
		g_disk[c.path] = transmute([]u8)c.text
		_, error = commit_all(s, "no\n")
		testing.expect_value(t, error, c.error)
		testing.expect(t, string(g_disk[".git/index"]) == string(index))
		if had {
			g_disk[c.path] = before
		} else {
			delete_key(&g_disk, c.path)
		}
	}
	g_disk[".git/index"] = index_write({{"x", "1"}, {"x/y", "2"}}, 2)
	disk_open(t, s)
	_, error = commit_all(s, "no\n")
	testing.expect(t, error == .Damaged || error == .Missing)
	free_all(context.temp_allocator)
}

// Whatever call was the last, the repository has the old commit or the new one, and can be used afterwards.
@(test)
git_commits_survive_power_cuts :: proc(t: ^testing.T) {
	s := new(git.Store)
	defer free(s)
	defer disk_free()
	olds, news := 0, 0
	for fails := 1; ; fails += 1 {
		disk_make(t, s)
		testing.expect_value(t, add_all(s, ""), git.Error.None)
		old, _ := commit_all(s, "Old\n")
		g_disk["b/c/f"] = transmute([]u8)string("new\n")
		disk_open(t, s)
		g_new.calls, g_new.fails = 0, fails
		id: git.Id
		error := add_all(s, "b")
		if error == .None {
			id, error = commit_all(s, "New\n")
		}
		is_over := g_new.calls < fails
		g_new.fails = 0
		disk_free()
		disk_open(t, s)
		head, wrong := git.revision_read(s, "HEAD")
		testing.expect_value(t, wrong, git.Error.None)
		testing.expect(t, head == old && error != .None || head == id && error == .None)
		olds += 1 if head == old else 0
		news += 1 if head == id else 0
		if head == old {
			testing.expect_value(t, add_all(s, ""), git.Error.None)
			id, error = commit_all(s, "New\n")
			testing.expect_value(t, error, git.Error.None)
		}
		commit_check(t, s, id, "New\n", 1)
		disk_free()
		free_all(context.temp_allocator)
		if is_over {
			break
		}
	}
	testing.expect(t, olds > 10 && news == 1)
}

@(test)
git_adds_what_it_can_keep :: proc(t: ^testing.T) {
	s := new(git.Store)
	defer free(s)
	defer disk_free()
	disk_make(t, s)
	g_disk["ends"] = transmute([]u8)string("1\r\n2\r\n")
	g_disk["bin"] = transmute([]u8)string("1\r\n2\x00\r\n")
	g_disk[".gitattributes"] = transmute([]u8)string("ends text\n*.x filter=lfs\n")
	g_disk[".gitignore"] = transmute([]u8)string("*.o\n")
	g_disk["no.o"] = nil
	testing.expect_value(t, add_all(s, ""), git.Error.None)
	x, error := git.index_open(s)
	testing.expect_value(t, error, git.Error.None)
	names := make([dynamic]string, context.temp_allocator)
	for e in x.entries {
		append(&names, strings.clone(e.path, context.temp_allocator))
		if e.path == "ends" {
			testing.expect_value(t, e.id, git.object_hash(.Blob, transmute([]u8)string("1\n2\n")))
		} else {
			testing.expect_value(t, e.id, git.object_hash(.Blob, g_disk[e.path]))
		}
	}
	git.index_close(s, &x)
	testing.expect_value(t, strings.join(names[:], " ", context.temp_allocator), ".gitattributes .gitignore a a.txt b.c b/c/d/e b/c/f b0 bin empty ends \u00E9/x y")

	index := string(g_disk[".git/index"])
	for path in ([]string{"big.x", "git~1/x", "no.o", "nowhere", ".git./config"}) {
		if path != "nowhere" && path != "no.o" {
			g_disk[path] = transmute([]u8)string("x")
		}
		error = add_all(s, path)
		testing.expectf(t, error == (.Missing if path == "nowhere" else .Refused), "%s: %v", path, error)
		if path != "no.o" {
			delete_key(&g_disk, path)
		}
	}
	g_disk[".git/index.lock"] = nil
	g_disk["a"] = nil
	testing.expect_value(t, add_all(s, "a"), git.Error.Locked)
	delete_key(&g_disk, ".git/index.lock")
	testing.expect(t, string(g_disk[".git/index"]) == index)

	// And back, first to nothing and then to a commit
	a := new(git.Adding, context.temp_allocator)
	d := new(git.Tree_Diff, context.temp_allocator)
	testing.expect_value(t, git.unstage(a, s, d, nil, {"b", "a"}, 1000), git.Error.None)
	git.add_end(a)
	id, _ := commit_all(s, "Some\n")
	tree, _, _ := git.peel(s, id, .Tree)
	item, _ := git.tree_find(s, tree, "b")
	testing.expect_value(t, item.mode, 0)
	testing.expect_value(t, add_all(s, "a", "b"), git.Error.None)
	a^ = {}
	testing.expect_value(t, git.unstage(a, s, d, &tree, {""}, 1000), git.Error.None)
	git.add_end(a)
	_, error = commit_all(s, "None\n")
	testing.expect_value(t, error, git.Error.Nothing)
	testing.expect_value(t, g_wrong_gives, 0)
	free_all(context.temp_allocator)
}

@(test)
git_knows_who_and_why :: proc(t: ^testing.T) {
	Case :: struct {
		config, who: string,
	}
	buffer: [600]u8
	for c in ([]Case {
		{"[user]\n\tname = A B\n\temail = a@b\n", "A B <a@b>"},
		{"[USER]\r\nName=\"A # B \" ; x\r\nEmail = a@b # y\r\n", "A # B  <a@b>"},
		{"[user]\nname = \"A \\\"B\\\"\"\nemail = a@b\n[user \"x\"]\nname = C\n", "A \"B\" <a@b>"},
		{"[user]\nname = A\nemail = a@b\nname = Last\n", "Last <a@b>"},
		{"[user]\nname = A\n", ""},
		{"[user]\nname = A <x>\nemail = a@b\n", ""},
		{"[user]\nname = \"A\\nB\"\nemail = a@b\n", ""},
		{"name = A\nemail = a@b\n", ""},
		{"", ""},
	}) {
		who, ok := git.person_write(c.config, buffer[:])
		testing.expect_value(t, who, c.who)
		testing.expect_value(t, ok, c.who != "")
	}
	for c in ([][2]string {
		{"a", "a\n"},
		{"\n \n a  \n\n\n\nb\t\n\n", " a\n\nb\n"},
		{" \n\t", ""},
		{"", ""},
	}) {
		testing.expect_value(t, git.message_clean(c[0], buffer[:]), c[1])
	}
}