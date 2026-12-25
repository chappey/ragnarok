#+vet !unused-procedures
package git

import "lib:crypto/hash"

/*
Goes through the history: the commits that lead to some others, the newest first. Those that lead to commits
that were ruled out are left out, and with paths also those that changed nothing there. Of a commit with
several parents one of which has the same at these paths, only that parent counts, as in git-log(1), "History
Simplification".
*/

COMMITS_MOST :: 1 << 20 // our choice: 48 bytes for each

@(private)
Known :: struct {
	id:           Id,
	time:         i64, // of the committer
	state:        u64, // of what it has at the paths: the same number for the same
	first_link:   u32, // its parents, in `links`
	parent_count: u16,
	flags:        bit_set[enum u8 {Read, Seen, Done, Out, Shown}; u16],
}

History :: struct {
	store:       ^Store,
	paths:       []string, // none: all commits
	first_only:  bool, // follow only the first parent of each
	known:       []Known,
	count:       int,
	table:       []u32, // where a commit is in `known` and 1 more, by its hash. Twice as large at least
	links:       []u32,
	link_count:  int,
	queue:       []Queued, // a heap
	queue_count: int,
	added:       u32, // to that, ever
	work:        []u32, // for going down from one that is out
	inside:      int, // in the queue and not out
	has_out:     bool,
	list:        []u32, // what was found, if some are out
	list_count:  int,
	list_at:     int, // -1 as long as there is no list
}

@(private)
Queued :: struct {
	time:   i64,
	number: u32, // as they came, for those of one time
	at:     u32,
}

// Before all other calls, on zeros. The commits come with history_add.
history_begin :: proc "contextless" (h: ^History, s: ^Store, paths: []string) {
	h.store, h.paths, h.list_at = s, paths, -1
}

history_end :: proc "contextless" (h: ^History) {
	list_give(h.store, &h.known)
	list_give(h.store, &h.table)
	list_give(h.store, &h.links)
	list_give(h.store, &h.queue)
	list_give(h.store, &h.work)
	list_give(h.store, &h.list)
	h^ = {}
}

// A commit to begin at or, with `out`, one to rule out with all that lead to it.
history_add :: proc "contextless" (h: ^History, id: Id, out := false) -> Error {
	at := known_find(h, id) or_return
	known_read(h, at) or_return
	if out {
		h.has_out = true
		out_mark(h, at) or_return
	}
	return queue_put(h, at)
}

// The next one that counts. Its object has to be read again for more than its name.
history_next :: proc "contextless" (h: ^History) -> (id: Id, more: bool, error: Error) {
	if !h.has_out {
		for h.queue_count > 0 {
			at := queue_take(h)
			if known_expand(h, at) or_return {
				return h.known[at].id, true, .None
			}
		}
		return {}, false, .None
	}
	if h.list_at < 0 {
		history_list(h) or_return
	}
	for h.list_at < h.list_count {
		c := &h.known[h.list[h.list_at]]
		h.list_at += 1
		if .Out not_in c.flags {
			return c.id, true, .None
		}
	}
	return {}, false, .None
}

// With some ruled out, it is only sure at the end which ones: an older commit can still lead to one of those. Clocks are
// not always right, so it goes on for a little once all that is left is out, as git does.
@(private)
history_list :: proc "contextless" (h: ^History) -> Error {
	SLOP :: 5
	slop := SLOP
	last := max(i64)
	for h.queue_count > 0 {
		if h.inside > 0 || h.queue[0].time >= last {
			slop = SLOP
		} else {
			slop -= 1
			if slop < 0 {
				break
			}
		}
		at := queue_take(h)
		shown := known_expand(h, at) or_return
		if .Out in h.known[at].flags {
			continue
		}
		last = h.known[at].time
		if shown {
			if h.list_count == len(h.list) {
				grow(h.store, &h.list, 1024, COMMITS_MOST) or_return
			}
			h.list[h.list_count] = at
			h.list_count += 1
		}
	}
	h.list_at = 0
	return .None
}

// Puts the parents of a commit into the queue, and says whether it counts itself.
@(private)
known_expand :: proc "contextless" (h: ^History, at: u32) -> (shown: bool, error: Error) {
	c := h.known[at]
	h.known[at].flags += {.Done}
	parents := h.links[c.first_link:][:c.parent_count]
	if h.first_only && len(parents) > 1 {
		parents = parents[:1]
	}
	shown = true
	is_out := .Out in c.flags
	if len(h.paths) > 0 && !is_out {
		shown = len(parents) > 0 || c.state != 0
		for p in parents {
			known_read(h, p) or_return
			if h.known[p].state == c.state {
				shown = false
				parents = {p}
				break
			}
		}
	}
	for p in parents {
		known_read(h, p) or_return
		if is_out {
			out_mark(h, p) or_return
		}
		queue_put(h, p) or_return
	}
	return
}

// Where a commit is in the list, or will be.
@(private)
known_find :: proc "contextless" (h: ^History, id: Id) -> (at: u32, error: Error) {
	if 2 * (h.count + 1) > len(h.table) {
		grow(h.store, &h.table, 1 << 12, 1 << 22) or_return
		for &t in h.table {
			t = 0
		}
		for i in 0 ..< h.count {
			h.table[table_place(h, h.known[i].id)] = u32(i) + 1
		}
	}
	place := table_place(h, id)
	if h.table[place] != 0 {
		return h.table[place] - 1, .None
	}
	if h.count == len(h.known) {
		grow(h.store, &h.known, 1 << 11, COMMITS_MOST) or_return
	}
	h.known[h.count] = {id = id}
	h.count += 1
	h.table[place] = u32(h.count)
	return u32(h.count) - 1, .None
}

@(private)
table_place :: proc "contextless" (h: ^History, id: Id) -> int {
	mask := len(h.table) - 1
	place := int(u32(id[0]) | u32(id[1]) << 8 | u32(id[2]) << 16 | u32(id[3]) << 24) & mask
	for h.table[place] != 0 && h.known[h.table[place] - 1].id != id {
		place = (place + 1) & mask
	}
	return place
}

@(private)
known_read :: proc "contextless" (h: ^History, at: u32) -> Error {
	if .Read in h.known[at].flags {
		return .None
	}
	id := h.known[at].id
	data := object_expect(h.store, id, .Commit) or_return
	c := commit_read(data) or_return
	if is_shallow(h.store, id) {
		c.parent_count = 0
	}
	if c.parent_count > 1000 { // our choice. git itself refuses more than some hundred
		return .Too_Many
	}
	first := h.link_count
	for i in 0 ..< c.parent_count {
		if h.link_count == len(h.links) {
			grow(h.store, &h.links, 1 << 11, 4 * COMMITS_MOST) or_return
		}
		h.links[h.link_count] = known_find(h, commit_parent(&c, i)) or_return
		h.link_count += 1
	}
	k := &h.known[at]
	k.time, k.first_link, k.parent_count = c.committer.time, u32(first), u16(c.parent_count)
	k.flags += {.Read}
	if len(h.paths) > 0 {
		h.known[at].state = paths_state(h, c.tree) or_return
	}
	return .None
}

// A number for what a tree has at the paths, or 0 if it has nothing at any.
@(private)
paths_state :: proc "contextless" (h: ^History, tree: Id) -> (state: u64, error: Error) {
	sum: hash.Sha1
	hash.sha1_begin(&sum)
	is_there := false
	for path in h.paths {
		item := tree_find(h.store, tree, path) or_return
		is_there |= item.mode != 0
		hash.sha1_add(&sum, {u8(item.mode), u8(item.mode >> 8)})
		hash.sha1_add(&sum, item.id[:])
	}
	digest := hash.sha1_end(&sum)
	for b in digest[:8] {
		state = state << 8 | u64(b)
	}
	return state | 1 if is_there else 0, .None
}

// In a repository that has only the newest part of a history, what comes before was left out at these.
@(private)
is_shallow :: proc "contextless" (s: ^Store, id: Id) -> bool {
	rest := string(s.shallow)
	for line in line_next(&rest) {
		if other, ok := id_read(line); ok && other == id {
			return true
		}
	}
	return false
}

// Rules out a commit, and those that lead to it as far as they are known already.
@(private)
out_mark :: proc "contextless" (h: ^History, from: u32) -> Error {
	count := 0
	push :: proc "contextless" (h: ^History, at: u32, count: ^int) -> Error {
		c := &h.known[at]
		if .Out in c.flags {
			return .None
		}
		c.flags += {.Out}
		if .Seen in c.flags && .Done not_in c.flags {
			h.inside -= 1
		}
		if count^ == len(h.work) {
			grow(h.store, &h.work, 1 << 10, COMMITS_MOST) or_return
		}
		h.work[count^] = at
		count^ += 1
		return .None
	}
	push(h, from, &count) or_return
	for count > 0 {
		count -= 1
		c := h.known[h.work[count]]
		if .Read not_in c.flags {
			continue // nobody knows its parents yet
		}
		for p in h.links[c.first_link:][:c.parent_count] {
			push(h, p, &count) or_return
		}
	}
	return .None
}

// -- The queue: the newest first, and of those with one time the one that came first --

@(private)
queue_put :: proc "contextless" (h: ^History, at: u32) -> Error {
	c := &h.known[at]
	if .Seen in c.flags {
		return .None
	}
	if h.queue_count == len(h.queue) {
		grow(h.store, &h.queue, 256, COMMITS_MOST) or_return
	}
	c.flags += {.Seen}
	h.inside += 1 if .Out not_in c.flags else 0
	i := h.queue_count
	h.queue[i] = {c.time, h.added, at}
	h.added += 1
	h.queue_count += 1
	for i > 0 && queue_before(h.queue[i], h.queue[(i - 1) / 2]) {
		h.queue[i], h.queue[(i - 1) / 2] = h.queue[(i - 1) / 2], h.queue[i]
		i = (i - 1) / 2
	}
	return .None
}

@(private)
queue_take :: proc "contextless" (h: ^History) -> u32 {
	at := h.queue[0].at
	h.inside -= 1 if .Out not_in h.known[at].flags else 0
	h.queue_count -= 1
	h.queue[0] = h.queue[h.queue_count]
	i := 0
	for {
		first := i
		for child in 2 * i + 1 ..= 2 * i + 2 {
			if child < h.queue_count && queue_before(h.queue[child], h.queue[first]) {
				first = child
			}
		}
		if first == i {
			return at
		}
		h.queue[i], h.queue[first] = h.queue[first], h.queue[i]
		i = first
	}
}

@(private)
queue_before :: proc "contextless" (a, b: Queued) -> bool {
	return a.time > b.time || (a.time == b.time && a.number < b.number)
}
