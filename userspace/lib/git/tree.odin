#+vet !unused-procedures
package git

/*
What differs between two trees: every file that only one has, or that is not the same in both. Folders with
the same hash are not even looked at. The order is that of the index, by the bytes of the whole path.
*/

FOLDERS_DEEP_MOST :: 128 // our choice
CHANGES_MOST      :: 1 << 20 // our choice: entries that are looked at, as trees in trees can have more than anybody could count

// A mode of 0 means that it is not there.
Change :: struct {
	path:             string,
	old_mode, mode:   u32,
	old_id, id:       Id,
}

Tree_Diff :: struct {
	store:      ^Store,
	paths:      []string, // only what is there, or all
	levels:     [FOLDERS_DEEP_MOST]struct {
		old, new:   []u8, // what is left of both
		path_count: int,
		used:       int, // of the memory, before this one
	},
	depth:      int,
	path:       [PATH_BYTES_MOST]u8,
	memory:     []u8,
	used:       int,
	seen:       int,
}

@(private)
TREES_BYTES :: 8 << 20 // our choice: for all that are open at a time

// Either tree may be nil, for one without anything.
tree_diff_begin :: proc "contextless" (d: ^Tree_Diff, s: ^Store, old, new: ^Id, paths: []string) -> Error {
	if d.memory == nil {
		d.memory = take(s, TREES_BYTES) or_return
	}
	d.store, d.paths, d.depth, d.used, d.seen = s, paths, 0, 0, 0
	return level_add(d, old, new, 0)
}

tree_diff_end :: proc "contextless" (d: ^Tree_Diff) {
	if d.memory != nil {
		d.store.host.give(d.memory)
		d.memory = nil
	}
}

@(private)
level_add :: proc "contextless" (d: ^Tree_Diff, old, new: ^Id, path_count: int) -> Error {
	if d.depth == len(d.levels) {
		return .Too_Deep
	}
	keep :: proc "contextless" (d: ^Tree_Diff, id: ^Id) -> (bytes: []u8, error: Error) {
		if id == nil {
			return
		}
		data := object_expect(d.store, id^, .Tree) or_return
		if len(data) > len(d.memory) - d.used {
			return nil, .Too_Large
		}
		bytes = d.memory[d.used:][:copy(d.memory[d.used:], data)]
		d.used += len(bytes)
		return
	}
	level := &d.levels[d.depth]
	level.used, level.path_count = d.used, path_count
	level.old = keep(d, old) or_return
	level.new = keep(d, new) or_return
	d.depth += 1
	return .None
}

// The path stays until the next call.
tree_diff_next :: proc "contextless" (d: ^Tree_Diff) -> (c: Change, more: bool, error: Error) {
	for d.depth > 0 {
		level := &d.levels[d.depth - 1]
		old_rest, new_rest := level.old, level.new
		old := item_next(&old_rest) or_return
		new := item_next(&new_rest) or_return
		if old.mode == 0 && new.mode == 0 {
			d.used = level.used
			d.depth -= 1
			continue
		}
		if d.seen += 1; d.seen > CHANGES_MOST {
			return {}, false, .Too_Many
		}
		order := items_compare(old, new)
		if order > 0 {
			old = {}
		} else {
			level.old = old_rest
		}
		if order < 0 {
			new = {}
		} else {
			level.new = new_rest
		}
		if old.mode == new.mode && old.id == new.id {
			continue
		}
		name := old.name if old.mode != 0 else new.name
		count := level.path_count
		if count + 1 + len(name) > len(d.path) {
			return {}, false, .Too_Large
		}
		if count > 0 {
			d.path[count] = '/'
			count += 1
		}
		count += copy(d.path[count:], name)
		path := string(d.path[:count])
		if old.mode == MODE_FOLDER || new.mode == MODE_FOLDER {
			if len(d.paths) == 0 || paths_have(d.paths, path) || paths_below(d.paths, path) {
				level_add(d, &old.id if old.mode != 0 else nil, &new.id if new.mode != 0 else nil, count) or_return
			}
		} else if len(d.paths) == 0 || paths_have(d.paths, path) {
			return {path, old.mode, new.mode, old.id, new.id}, true, .None
		}
	}
	return {}, false, .None
}

// In the order of a tree, where a folder is sorted as if its name had a / at the end. One that is not there comes last.
@(private)
items_compare :: proc "contextless" (a, b: Item) -> int {
	if a.mode == 0 || b.mode == 0 {
		return 1 if a.mode == 0 else -1
	}
	n := min(len(a.name), len(b.name))
	if order := compare_bytes(a.name[:n], b.name[:n]); order != 0 {
		return order
	}
	next :: proc "contextless" (i: Item, at: int) -> int {
		return int(i.name[at]) if at < len(i.name) else '/' if i.mode == MODE_FOLDER else 0
	}
	if order := next(a, n) - next(b, n); order != 0 {
		return order
	}
	return len(a.name) - len(b.name)
}

// Whether a path is one of these, or in one that is a folder.
paths_have :: proc "contextless" (paths: []string, path: string) -> bool {
	for p in paths {
		if p == "" || path == p || (begins(path, p) && path[len(p)] == '/') {
			return true
		}
	}
	return false
}

// Whether one of them is in this folder.
paths_below :: proc "contextless" (paths: []string, folder: string) -> bool {
	for p in paths {
		if begins(p, folder) && len(p) > len(folder) && p[len(folder)] == '/' {
			return true
		}
	}
	return false
}
