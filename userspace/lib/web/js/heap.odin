package js

import "base:intrinsics"

/*
The heap: blocks of whole granules one after the other in the memory of the caller, each with a Header. Free ones are in
lists by size. Nothing ever moves. When there is no room, `collect` marks what can be reached and frees the rest.

What counts as reached is precise, and natives need not do anything for it: each block that is made, and each value that
`get` or `call` returns, is noted in `vm.temps` until the native returns. A native with a loop sets `vm.temps_count` back
in each round, once it has put what it made into something that is kept.
*/

GRANULE    :: 16
SMALL_MOST :: 64 // granules: smaller blocks have a list for each size, larger ones one for each power of two
BINS       :: SMALL_MOST + 26
TEMPS_MOST :: 256 // our choice. With more than that nothing is collected until there are less again
GRANULES_MOST :: 1 << 28 // our choice: 4 GiB, so that no sum of two of them wraps
GARBAGE_MOST :: 32 << 20 / GRANULE // our choice: how much may be made at least before the next collection, once that much is in use
TRIES_MOST :: 32 // our choice: blocks looked at in a list of large ones before the next one is taken

// To test natives: a collection at every chance, and what it frees is overwritten. A value that a native forgot to keep is
// gone at once then, and not once in a million runs. `odin build ... -define:JS_COLLECT_EVERY=1`, or more for long scripts
COLLECT_EVERY :: #config(JS_COLLECT_EVERY, 0)

when COLLECT_EVERY > 0 {
	@(private="file")
	collect_turn: int
}

@(private)
block_at :: #force_inline proc "contextless" (vm: ^VM, at: u32) -> ^Header {
	return (^Header)(vm.heap[int(at) * GRANULE:])
}

@(private)
block_index :: #force_inline proc "contextless" (vm: ^VM, h: ^Header) -> u32 {
	return u32((uintptr(h) - uintptr(vm.heap)) / GRANULE)
}

@(private="file")
bin_of :: proc "contextless" (granules: u32) -> u32 {
	return granules if granules < SMALL_MOST else SMALL_MOST + bits_for(granules) - 7
}

@(private="file")
bin_push :: proc "contextless" (vm: ^VM, at, granules: u32) {
	h := block_at(vm, at)
	bin := bin_of(granules)
	h^ = {size = granules, kind = .Free, link = vm.bins[bin]}
	vm.bins[bin] = at
	if bin < SMALL_MOST {
		vm.bins_used |= 1 << bin
	}
}

@(private="file")
block_split :: proc "contextless" (vm: ^VM, at, granules: u32) -> ^Header {
	h := block_at(vm, at)
	if h.size > granules {
		bin_push(vm, at + granules, h.size - granules)
		h.size = granules
	}
	return h
}

@(private="file")
block_take :: proc "contextless" (vm: ^VM, granules: u32, end: u32, thorough: bool) -> ^Header {
	if granules < SMALL_MOST && vm.bins[granules] != 0 {
		h := block_at(vm, vm.bins[granules])
		vm.bins[granules] = h.link
		if h.link == 0 {
			vm.bins_used &~= 1 << granules
		}
		return h
	}
	if granules < SMALL_MOST { // Holes come first, so that what is behind the frontier is left for large blocks.
		if fitting := vm.bins_used >> granules; fitting != 0 {
			bin := granules + u32(intrinsics.count_trailing_zeros(fitting))
			at := vm.bins[bin]
			vm.bins[bin] = block_at(vm, at).link
			if vm.bins[bin] == 0 {
				vm.bins_used &~= 1 << bin
			}
			return block_split(vm, at, granules)
		}
	}
	for bin in max(bin_of(granules), SMALL_MOST) ..< BINS {
		before: ^Header
		tries := 0
		for at := vm.bins[bin]; at != 0 && (thorough || tries < TRIES_MOST); tries += 1 {
			h := block_at(vm, at)
			if h.size >= granules {
				if before == nil {
					vm.bins[bin] = h.link
				} else {
					before.link = h.link
				}
				return block_split(vm, at, granules)
			}
			before, at = h, h.link
		}
	}
	if end >= vm.frontier && end - vm.frontier >= granules {
		h := block_at(vm, vm.frontier)
		h.size = granules
		vm.frontier += granules
		return h
	}
	return nil
}

// Asks the host for more. False if that is not enough.
@(private="file")
heap_grow :: proc "contextless" (vm: ^VM, granules: u32) -> bool {
	if vm.on_more == nil || granules > GRANULES_MOST - vm.granules {
		return false
	}
	more := vm.on_more(vm, vm.host_user_ptr, int(granules) * GRANULE) / GRANULE
	vm.granules += u32(min(more, GRANULES_MOST - int(vm.granules)))
	return more >= int(granules)
}

// All zero behind the header. Nil when the memory is full, which ends the script.
@(private)
block_new :: proc "contextless" (vm: ^VM, kind: Kind, bytes: int) -> ^Header {
	h := block_try(vm, kind, bytes)
	if h == nil {
		abort(vm, .Out_Of_Memory)
	}
	return h
}

// The same, but if there is no room, that is for the caller to say.
@(private="file")
block_try :: proc "contextless" (vm: ^VM, kind: Kind, bytes: int) -> ^Header {
	no_collection(vm)
	if bytes > (int(vm.granules) if vm.on_more == nil else GRANULES_MOST) * GRANULE {
		return nil
	}
	granules := u32((bytes + GRANULE - 1) / GRANULE)
	when COLLECT_EVERY > 0 {
		collect_turn += 1
		if vm.compiling == 0 && vm.temps_count <= TEMPS_MOST && collect_turn % COLLECT_EVERY == 0 {
			collect(vm)
		}
	}
	h := block_take(vm, granules, vm.limit, false)
	if h == nil {
		if vm.compiling == 0 && vm.temps_count <= TEMPS_MOST {
			collect(vm)
		}
		h = block_take(vm, granules, vm.granules, true)
	}
	if h == nil && heap_grow(vm, granules - (vm.granules - vm.frontier)) {
		h = block_take(vm, granules, vm.granules, false)
	}
	if h == nil {
		return nil
	}
	h^ = {size = granules, kind = kind}
	intrinsics.mem_zero(rawptr(uintptr(h) + GRANULE), int(granules - 1) * GRANULE)
	vm.fuel -= i64(granules >> 4)
	keep_block(vm, h)
	// Whoever asks has to handle nil, so a script that has nothing left can end here. The host still gets what it asks for.
	if vm.fuel <= 0 && (vm.depth > 0 || vm.compiling > 0) && !fuel_more(vm) {
		return nil
	}
	return h
}

@(private)
keep_block :: #force_inline proc "contextless" (vm: ^VM, h: ^Header) {
	if vm.temps_count < TEMPS_MOST {
		vm.temps[vm.temps_count] = h
	}
	vm.temps_count += 1
}

// Keeps a value alive until the native that runs returns.
keep :: proc "contextless" (vm: ^VM, v: Value) -> Value {
	if tag := tag_of(v); tag >= u64(Tag.Object) && tag <= u64(Tag.Internal) {
		keep_block(vm, header_value(v))
	}
	return v
}

// Room for `count` items that belong to some other block. Until then only `vm.temps` keeps it alive. If such a block grows,
// the new one has to take the place of the old one there, as in `builder_room`. Behind it, it goes when somebody sets
// `temps_count` back to what it was before, though it is still in use.
@(private)
raw_new :: proc "contextless" (vm: ^VM, $T: typeid, count: int) -> [^]T {
	h := block_new(vm, .Raw, size_of(Header) + count * size_of(T))
	return nil if h == nil else ([^]T)(uintptr(h) + size_of(Header))
}

// Bytes, or nil if there is no room. A script asks for these with a length of its own, so it only gets an exception then.
@(private)
raw_try :: proc "contextless" (vm: ^VM, count: int) -> [^]u8 {
	h := block_try(vm, .Raw, size_of(Header) + count)
	return nil if h == nil else ([^]u8)(uintptr(h) + size_of(Header))
}

// For what has one owner, which does not need it any more
@(private)
raw_free :: proc "contextless" (vm: ^VM, raw: rawptr) {
	if raw == nil {
		return
	}
	no_collection(vm)
	h := header_of(raw)
	at := block_index(vm, h)
	when COLLECT_EVERY > 0 {
		for &byte in ([^]u8)(raw)[:int(h.size - 1) * GRANULE] {
			byte = 0xDD
		}
	}
	for i in 0 ..< min(vm.temps_count, TEMPS_MOST) {
		if vm.temps[i] == h {
			vm.temps[i] = nil
		}
	}
	if at + h.size == vm.frontier {
		vm.frontier = at
	} else {
		bin_push(vm, at, h.size)
	}
}

// Gives back what is behind so many bytes of a block, for one that was made before its size was known.
@(private)
block_trim :: proc "contextless" (vm: ^VM, h: ^Header, bytes: int) {
	granules := u32((bytes + GRANULE - 1) / GRANULE)
	if at := block_index(vm, h); at + h.size == vm.frontier {
		h.size = granules
		vm.frontier = at + granules
	} else {
		block_split(vm, at, granules)
	}
}

@(private)
object_new :: proc "contextless" (vm: ^VM, $T: typeid, kind: Kind, proto: ^Object) -> ^T {
	o := (^T)(block_new(vm, kind, size_of(T)))
	if o != nil {
		o.proto = proto
	}
	return o
}

// -- Collecting --

@(private="file")
mark_raw :: #force_inline proc "contextless" (raw: rawptr) {
	if raw != nil {
		header_of(raw).flags += {.Marked}
	}
}

@(private="file")
mark_block :: proc "contextless" (vm: ^VM, h: ^Header) {
	if h == nil || .Marked in h.flags {
		return
	}
	if .Awaited in h.flags {
		entries_ready(vm, h)
	}
	h.flags += {.Marked}
	if h.kind != .Raw && h.kind != .Free {
		h.link = vm.gray
		vm.gray = block_index(vm, h)
	}
}

@(private="file")
mark :: #force_inline proc "contextless" (vm: ^VM, v: Value) {
	if tag := tag_of(v); tag >= u64(Tag.Object) && tag <= u64(Tag.Internal) {
		mark_block(vm, header_value(v))
	}
}

@(private="file")
mark_values :: proc "contextless" (vm: ^VM, values: [^]Value, #any_int count: int) {
	mark_raw(values)
	for i in 0 ..< count {
		mark(vm, values[i])
	}
}

@(private="file")
mark_table :: proc "contextless" (vm: ^VM, t: ^Table) {
	mark_raw(t.entries)
	for i in 0 ..< t.count {
		mark(vm, t.entries[i].key)
		mark(vm, t.entries[i].value)
	}
}

// What a block refers to
@(private="file")
mark_inside :: proc "contextless" (vm: ^VM, h: ^Header) {
	#partial switch h.kind {
	case .String:
		s := (^String)(h)
		mark_block(vm, s.owner)
		mark_block(vm, s.atom)
		return
	case .Symbol:
		mark(vm, (^Symbol)(h).description)
		return
	case .Cell:
		c := (^Cell)(h)
		mark(vm, c.at^)
		mark(vm, c.closed) // or what `at` points into
		return
	case .Accessor:
		a := (^Accessor)(h)
		mark(vm, a.get)
		mark(vm, a.set)
		return
	case .Code:
		c := (^Code)(h)
		mark_raw(c.insts)
		mark_raw(c.captures)
		mark_raw(c.handlers)
		mark_raw(c.lines)
		mark_block(vm, c.source)
		mark_values(vm, c.constants, c.constant_count)
		mark(vm, c.name)
		if c.lazy != nil {
			mark_raw(c.lazy)
			for l in lazy_names(c.lazy) {
				mark(vm, l.name)
			}
		}
		return
	case .Source:
		mark(vm, (^Source)(h).name)
		mark(vm, (^Source)(h).base)
		mark_block(vm, (^Source)(h).module)
		mark_block(vm, (^Source)(h).scope)
		return
	case .Scope:
		mark_block(vm, (^Scope)(h).global)
		mark_table(vm, &(^Scope)(h).lexicals)
		return
	case .Big_Int: return
	case .Values:
		for v in values_of((^Values)(h)) {
			mark(vm, v)
		}
		return
	}
	o := (^Object)(h)
	mark_block(vm, o.proto)
	mark_table(vm, &o.table)
	#partial switch h.kind {
	case .Array:
		a := (^Array)(h)
		mark_values(vm, a.items, a.count)
	case .Arguments:
		a := (^Arguments)(h)
		mark_values(vm, a.items, a.count)
		mark_raw(a.cells)
		for i in 0 ..< a.mapped {
			mark_block(vm, a.cells[i])
		}
	case .Function:
		f := (^Function)(h)
		mark_block(vm, f.code)
		mark_block(vm, f.home)
		mark(vm, f.name)
		mark(vm, f.data[0])
		mark(vm, f.data[1])
		if f.cells != nil {
			mark_raw(f.cells)
			for i in 0 ..< f.code.capture_count {
				mark_block(vm, f.cells[i])
			}
		}
	case .Error:
		e := (^Error_Object)(h)
		mark(vm, e.stack)
		mark_raw(e.trace)
		for step in e.trace[:e.steps] {
			mark_block(vm, step.source)
			mark(vm, step.name)
		}
	case .Wrapper, .Date:
		mark(vm, (^Wrapper)(h).primitive)
	case .Number_Format, .Plural_Rules, .Collator, .Date_Time_Format, .List_Format, .Relative_Time_Format, .Locale, .Display_Names,
	     .Segmenter, .Segments, .Segment_Iterator, .Duration_Format:
		mark(vm, (^Intl_Service)(h).locale)
		mark(vm, (^Intl_Service)(h).bound)
	case .Proxy:
		mark(vm, (^Proxy)(h).ends[0])
		mark(vm, (^Proxy)(h).ends[1])
	case .Map, .Set:
		mark_table(vm, &(^Map)(h).content)
	case .Weak_Map, .Weak_Set, .Weak_Ref, .Finalization_Registry:
		mark_weak(vm, (^Weak)(h))
	case .Regexp:
		r := (^Regexp)(h)
		mark(vm, r.source)
		mark_raw(r.program)
		mark_block(vm, r.names)
	case .Promise:
		p := (^Promise)(h)
		mark(vm, p.value)
		mark_block(vm, p.reactions)
	case .Iterator:
		mark(vm, (^Iterator)(h).target)
	case .From_Async:
		s := (^From_Async)(h)
		mark_block(vm, s.promise)
		mark_block(vm, s.made)
		for v in ([?]Value{s.source, s.iterator, s.next, s.function, s.this, s.reason}) {
			mark(vm, v)
		}
	case .Disposable_Stack, .Async_Disposable_Stack:
		d := (^Disposable_Stack)(h)
		mark_block(vm, d.resources)
		mark_block(vm, d.promise)
		mark(vm, d.error)
	case .Iterator_Helper:
		i := (^Iterator_Helper)(h)
		for v in ([?]Value{i.iterator, i.next, i.inner, i.inner_next, i.function}) {
			mark(vm, v)
		}
		for list in ([?]^Array{i.items, i.padding, i.keys}) {
			mark_block(vm, list)
		}
	case .Generator, .Async_Generator, .Coroutine:
		c := (^Coroutine)(h)
		mark_block(vm, c.waiting)
		mark_block(vm, c.function)
		mark_values(vm, c.values, c.count)
		for cell := c.cells; cell != nil; cell = cell.next {
			mark_block(vm, cell)
		}
	case .Host:
		if class := (^Host)(h).class; class != nil && class.trace != nil {
			class.trace(vm, (^Host)(h))
		}
	case .Module:
		m := (^Module)(h)
		mark_block(vm, m.source)
		mark_block(vm, m.function)
		mark_block(vm, m.body)
		mark_block(vm, m.itself)
		mark_block(vm, m.deferred)
		mark_block(vm, m.defers)
		mark_block(vm, m.needs)
		mark_block(vm, m.promise)
		mark_block(vm, m.meta)
		mark_block(vm, m.root)
		mark_block(vm, m.later)
		mark_block(vm, m.parents)
		mark(vm, m.error)
		mark_raw(m.requests)
		for r in m.requests[:m.request_count] {
			mark(vm, r.specifier)
			mark_block(vm, r.module)
		}
		mark_raw(m.imports)
		for i in m.imports[:m.import_count] {
			mark(vm, i.name)
		}
		mark_raw(m.exports)
		for e in m.exports[:m.export_count] {
			mark(vm, e.name)
			mark(vm, e.from)
		}
		mark_raw(m.stars)
		mark_raw(m.index.entries)
		if m.cells != nil {
			mark_raw(m.cells)
			for cell in m.cells[:m.cell_count] {
				mark_block(vm, cell)
			}
		}
	case .Url:
		u := (^Url)(h)
		mark(vm, u.href)
		mark_block(vm, u.params)
	case .Url_Params:
		p := (^Url_Params)(h)
		mark_block(vm, p.list)
		mark_block(vm, p.url)
	case .Buffer: mark_raw((^Buffer)(h).bytes)
	case .View, .Data_View: mark_block(vm, (^View)(h).buffer)
	}
}

// -- What does not keep what it refers to --

@(private="file")
entry_index :: proc "contextless" (vm: ^VM, entry: ^Entry) -> u32 {
	return u32((uintptr(entry) - uintptr(vm.heap)) / align_of(Entry))
}

@(private="file")
entry_at :: proc "contextless" (vm: ^VM, index: u32) -> ^Entry {
	return (^Entry)(vm.heap[int(index) * align_of(Entry):])
}

@(private="file")
is_marked :: proc "contextless" (v: Value) -> bool {
	return .Marked in header_value(v).flags
}

/*
The value of an entry of a WeakMap is kept if both the map and the key are, so it is only marked once both have been: such
a pair is an ephemeron, https://en.wikipedia.org/wiki/Ephemeron. To go through all maps again and again until nothing is
new takes quadratic time for a chain of keys. So an entry whose key is not marked yet is put in a list of that key, in the
field that only a marked block needs, and each entry is looked at twice at most.
*/
@(private="file")
mark_weak :: proc "contextless" (vm: ^VM, w: ^Weak) {
	w.next, vm.weak = vm.weak, w
	#partial switch w.kind {
	case .Weak_Set:
		mark_raw((^Weak_Map)(w).content.entries)
	case .Weak_Map:
		t := &(^Weak_Map)(w).content
		mark_raw(t.entries)
		for i in 0 ..< t.count {
			entry := &t.entries[i]
			if entry.key == HOLE {
				continue
			}
			if is_marked(entry.key) {
				mark(vm, entry.value)
				continue
			}
			key := header_value(entry.key)
			entry.wait = key.link if .Awaited in key.flags else 0
			key.link = entry_index(vm, entry)
			key.flags += {.Awaited}
		}
	case .Weak_Ref:
		if r := (^Weak_Ref)(w); r.job == vm.job_count {
			mark(vm, r.target)
		}
	case .Finalization_Registry:
		r := (^Finalization_Registry)(w)
		mark(vm, r.cleanup)
		mark_raw(r.cells)
		for i in 0 ..< r.count {
			mark(vm, r.cells[i].held)
		}
	}
}

// A key that entries wait for is about to be marked. Their values are marked later, as this has no end otherwise.
@(private="file")
entries_ready :: proc "contextless" (vm: ^VM, key: ^Header) {
	for at := key.link; at != 0; {
		entry := entry_at(vm, at)
		at, entry.wait, vm.ready = entry.wait, vm.ready, at
	}
	key.link = 0
	key.flags -= {.Awaited}
}

// Forgets what is not there after this collection.
@(private="file")
weak_clear :: proc "contextless" (vm: ^VM) {
	for w := vm.weak; w != nil; w = w.next {
		#partial switch w.kind {
		case .Weak_Map, .Weak_Set:
			t := &(^Weak_Map)(w).content
			for i in 0 ..< t.count {
				if entry := &t.entries[i]; entry.key != HOLE && !is_marked(entry.key) {
					entry.key = HOLE
					t.live -= 1
				}
			}
			if t.live < t.count {
				table_pack(t)
			}
		case .Weak_Ref:
			if r := (^Weak_Ref)(w); r.target != UNDEFINED && !is_marked(r.target) {
				r.target = UNDEFINED
			}
		case .Finalization_Registry:
			r := (^Finalization_Registry)(w)
			has_lost := false
			for &cell in r.cells[:r.count] {
				if cell.token != UNDEFINED && !is_marked(cell.token) {
					cell.token = UNDEFINED
				}
				if cell.target != HOLE && !is_marked(cell.target) {
					cell.target = HOLE
				}
				has_lost |= cell.target == HOLE
			}
			if has_lost {
				registry_queue(vm, r)
			}
		}
	}
	vm.weak = nil
}

// Mark and sweep. McCarthy, Recursive Functions of Symbolic Expressions (1960), with a list through the headers in
// place of a stack, so that no structure is too deep for it.
@(private)
collect :: proc "contextless" (vm: ^VM) {
	no_collection(vm)
	vm.phase = .Marking
	for i in 0 ..< vm.top {
		mark(vm, vm.stack[i])
	}
	for f in vm.frames[:vm.frame_count] {
		mark_block(vm, f.function)
		mark(vm, f.new_target)
	}
	for i in 0 ..< min(vm.temps_count, TEMPS_MOST) {
		mark_block(vm, vm.temps[i])
	}
	for c := vm.open_cells; c != nil; c = c.next {
		mark_block(vm, c)
	}
	for o in vm.protos {
		mark_block(vm, o)
	}
	for name in vm.names {
		mark(vm, name)
	}
	for c in vm.characters {
		mark_block(vm, c)
	}
	mark_block(vm, vm.last_match.text)
	mark_block(vm, vm.last_match.input)
	mark_block(vm, vm.global)
	mark_block(vm, vm.scope)
	mark_block(vm, vm.callee)
	mark(vm, vm.new_target)
	mark(vm, vm.exception)
	mark(vm, vm.caught)
	mark_block(vm, vm.error_place.source)
	mark_block(vm, vm.jobs)
	mark_block(vm, vm.rejections)
	mark_block(vm, vm.waiters)
	mark_block(vm, vm.retained)
	mark_block(vm, vm.modules)
	mark_block(vm, vm.classes)
	mark_raw(vm.atoms)
	for r := vm.registries; r != nil; r = r.later {
		mark_block(vm, r)
	}
	if vm.host_roots != nil {
		vm.host_roots(vm, vm.host_user_ptr)
	}
	for {
		if vm.gray != 0 {
			h := block_at(vm, vm.gray)
			vm.gray = h.link
			h.link = 0
			mark_inside(vm, h)
		} else if vm.ready != 0 {
			entry := entry_at(vm, vm.ready)
			vm.ready = entry.wait
			mark(vm, entry.value)
		} else {
			break
		}
	}
	vm.phase = .Sweeping
	if vm.host_sweep != nil {
		vm.host_sweep(vm, vm.host_user_ptr)
	}
	weak_clear(vm)
	// A key that nothing has any more is forgotten.
	for i in 0 ..< vm.atom_capacity {
		if s := vm.atoms[i]; uintptr(s) > ATOM_DELETED && .Marked not_in s.flags {
			vm.atoms[i] = (^String)(uintptr(ATOM_DELETED))
		}
	}
	sweep(vm)
	// The next one is due when there is about as much again, or some more if that is a lot. If it came only when the memory is
	// full, what is in use would be all over it, with no room for anything large in between.
	vm.limit = max(vm.used + min(vm.used, GARBAGE_MOST) + vm.granules / 8, vm.frontier + vm.granules / 32)
	if vm.limit > vm.granules {
		heap_grow(vm, vm.limit - vm.granules)
	}
	// If there is no more to get, then at most half of what is left. Small blocks would take the rest as well, and stay in it
	// here and there, and a list that grows would find no room though a third of the memory is free.
	if half := vm.used + (vm.granules - vm.used) / 2; vm.limit > half && (vm.on_more == nil || vm.limit > vm.granules) {
		vm.limit = min(max(half, vm.frontier + vm.granules / 32), vm.granules)
	}
	vm.collections += 1
	vm.phase = .None
}

// Keeps a value. Only for what the host does while marking: host.odin.
vm_mark :: proc "contextless" (vm: ^VM, v: Value) {
	if vm.phase != .Marking {
		intrinsics.trap()
	}
	mark(vm, v)
}

// Whether it is kept, which is only certain once all is marked. Only while collecting
vm_is_marked :: proc "contextless" (vm: ^VM, v: Value) -> bool {
	if vm.phase == .None {
		intrinsics.trap()
	}
	tag := tag_of(v)
	return tag < u64(Tag.Object) || tag > u64(Tag.Internal) || is_marked(v)
}

@(private="file")
sweep :: proc "contextless" (vm: ^VM) {
	vm.bins, vm.bins_used = {}, 0
	free_from, blocks: u32 // 0: the block before is in use
	last: [BINS]u32 // of each list
	vm.used = 0
	for at := u32(1); at < vm.frontier; blocks += 1 {
		h := block_at(vm, at)
		size := h.size
		if .Marked in h.flags {
			h.flags -= {.Marked}
			vm.used += size
			if free_from != 0 {
				// Behind the others, so that the lowest are taken first. What is at the end of the heap gets empty then, and
				// has room for large blocks.
				bin := bin_of(at - free_from)
				if last[bin] == 0 {
					bin_push(vm, free_from, at - free_from)
				} else {
					block_at(vm, free_from)^ = {size = at - free_from, kind = .Free}
					block_at(vm, last[bin]).link = free_from
				}
				last[bin] = free_from
				free_from = 0
			}
		} else {
			if free_from == 0 {
				free_from = at
			}
			when COLLECT_EVERY > 0 {
				for &byte in ([^]u8)(h)[:int(size) * GRANULE] {
					byte = 0xDD
				}
			}
		}
		at += size
	}
	if free_from != 0 {
		vm.frontier = free_from
	}
	// With little left, there is one collection after the other. They have to end as well.
	when COLLECT_EVERY == 0 {
		vm.fuel -= i64(blocks >> 3)
	}
}
