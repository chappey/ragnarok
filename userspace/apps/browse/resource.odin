package browse

import "base:intrinsics"
import "lib:encoding/charset"
import "lib:draw/svg"
import "lib:ipc"
import "lib:net/url"
import "lib:web/viewer"

/*
What came from servers, as long as there is room: pages, sheets and pictures. The bytes of each are a chain of blocks,
as nobody knows at first how many there will be. What was not used for the longest goes first.
*/

RESOURCES_MOST :: 768 // our choice, 1.3 KiB each. The page of a large site has over 300 scripts alone
BLOCK_BYTES    :: 16 * 1024 // our choice
PIECE_BLOCKS   :: 512 // our choice: as many come at a time, 8 MiB, as each piece takes one of the 64 mappings of a program
PIECES_MOST    :: 8 // our choice, 64 MiB, for a page that uses all of it. What nothing uses goes from g_blocks_most on
BLOCKS_MOST    :: 1024 // our choice: 16 MiB, or fewer for a large screen: memory_plan
ONE_BYTES      :: 24 << 20 // our choice: the most that one can have. The script of a large site is 10 MiB
FLAT_BYTES     :: 6 << 20 // our choice: what g_flat has at first

Address :: struct {
	bytes: [url.BYTES_MOST]u8,
	count: int,
}

// The same for each of the many parts: few are long, and those are in a block.
Part_Address :: struct {
	short: [512]u8, // our choice
	block: u16, // or 0
	count: int,
}

State :: enum u8 {
	Free,
	Waiting, // for a connection
	Asking,
	Body, // it is coming
	Done,
	Failed,
}

Type :: viewer.Type

// Whether the page may see what is in a part from another server. https://fetch.spec.whatwg.org/#concept-request-mode
Mode :: enum u8 {
	Plain, // no: it is only shown, or run
	Anonymous, // if that server says so, and it gets no cookies
	Credentials, // the same, with cookies
}

Resource :: struct {
	url:         Part_Address, // without a fragment; where it was in the end
	asked:       Part_Address, // the same when it was asked for
	state:       State,
	type:        Type,
	charset:     charset.Encoding,
	part:        bool, // of a page, and no page
	post:        bool, // the answer to a form
	stale:       bool, // the user wants a new one
	unkept:      bool, // it stays out of the history
	worker:      bool, // the script of a worker, whose policy counts for that
	framed:      bool, // the page for a frame, which has to be of the same site
	near:        bool, // it came from home, so what it asks for can be at home, too
	outside:     bool, // a page that did not, or its script, has asked for this one, so it must not come from there
	mode:        Mode,
	by:          Key, // the page that asked, if it has a mode
	call:        u16, // what a script of the page has asked for, see calls.odin, or 0
	strayed:     bool, // another server than the first was on the way
	exact:       bool, // its server wants it to be nothing else than its type
	policy:      u16, // the block with its Content-Security-Policy, or 0
	policy_count: int,
	policy_lost: bool, // it did not fit
	short:       bool, // its end did not fit
	status:      u32, // of HTTP
	serial:      u32, // no two have the same
	first, last: u16, // blocks, 0 for none
	count:       int, // bytes
	expected:    int, // or 0
	wrong:       [96]u8,
	wrong_count: int,
	// A picture
	whole:       [2]int, // its size, once it is known
	tried:       bool, // its bytes were looked at
	broken:      bool,
	vector:      bool, // an SVG: it is drawn in each size that it is seen in, see vectors.odin
	loose:       svg.Loose, // what it does not say about its size
	moves:       bool, // a GIF that may have more than one frame, see moving.odin
	using place: Place, // of its pixels
}

// Of a picture in g_pixels
Place :: struct {
	at:    int,
	size:  [2]int, // 0: it has none there
	stamp: u64, // when it was used
	seen:  u32, // g_sight when it was last painted
}

// Another one could be in its place by now, so the serial tells.
Key :: struct {
	index:  int,
	serial: u32,
}

g_resources: [^]Resource // 0 is none
@(private = "file")
g_pieces: [PIECES_MOST]^[PIECE_BLOCKS][BLOCK_BYTES]u8
@(private = "file")
g_piece_count: int
@(private = "file")
g_block_next: [PIECES_MOST * PIECE_BLOCKS]u16
g_block_free: u16
g_flat: []u8 // one of them as a whole, for whoever reads it next: at least FLAT_BYTES, and at least as much as any of them has
g_serial: u32
g_stamp: u64

address_set :: proc "contextless" (a: ^Address, parts: ..string) -> bool {
	a.count = 0
	fits := true
	for part in parts {
		fits &&= a.count + len(part) <= len(a.bytes)
		a.count += copy(a.bytes[a.count:], part)
	}
	return fits
}

address_text :: proc {
	address_text_whole,
	address_text_part,
}

address_text_whole :: proc "contextless" (a: ^Address) -> string {
	return string(a.bytes[:a.count])
}

address_text_part :: proc "contextless" (a: ^Part_Address) -> string {
	return string(a.short[:a.count] if a.block == 0 else block_at(a.block)[:a.count])
}

// `a` is one of those of `r`. False if there is no room for it.
address_put :: proc "contextless" (r: ^Resource, a: ^Part_Address, text: string) -> bool {
	address_drop(a)
	if len(text) > len(a.short) {
		#assert(url.BYTES_MOST <= BLOCK_BYTES)
		(len(text) <= url.BYTES_MOST) or_return
		a.block = block_new(r) or_return
		a.count = copy(block_at(a.block)[:], text)
	} else {
		a.count = copy(a.short[:], text)
	}
	return true
}

@(private = "file")
address_drop :: proc "contextless" (a: ^Part_Address) {
	if a.block != 0 {
		g_block_next[a.block] = g_block_free
		g_block_free = a.block
	}
	a.block, a.count = 0, 0
}

without_fragment :: proc "contextless" (address: string) -> string {
	for i in 0 ..< len(address) {
		if address[i] == '#' {
			return address[:i]
		}
	}
	return address
}

resources_open :: proc "contextless" () {
	g_resources = ([^]Resource)(ipc.memory_new(RESOURCES_MOST * size_of(Resource)))
	g_flat = ipc.memory_new(FLAT_BYTES)[:FLAT_BYTES]
	if !piece_add() {
		ipc.exit("Not enough memory")
	}
}

// More room for what comes. False if there is none, or if too little would be left to unpack pictures.
@(private = "file")
piece_add :: proc "contextless" () -> bool {
	BYTES :: PIECE_BLOCKS * BLOCK_BYTES
	if g_piece_count == PIECES_MOST {
		return false
	}
	at := memory_try(BYTES)
	if at == nil {
		return false
	}
	if g_piece_count > 0 && !memory_is_there(UNPACK_LEAST) {
		ipc.memory_free(at, BYTES)
		return false
	}
	g_pieces[g_piece_count] = (^[PIECE_BLOCKS][BLOCK_BYTES]u8)(at)
	first := g_piece_count * PIECE_BLOCKS
	g_piece_count += 1
	for i in max(first, 1) ..< first + PIECE_BLOCKS { // 0 is none
		g_block_next[i] = g_block_free
		g_block_free = u16(i)
	}
	return true
}

block_at :: proc "contextless" (block: u16) -> ^[BLOCK_BYTES]u8 {
	return &g_pieces[block / PIECE_BLOCKS][block % PIECE_BLOCKS]
}

// Makes g_flat at least that large, which can lose what is in it. False if there is not enough memory.
flat_fit :: proc "contextless" (bytes: int) -> bool {
	if bytes <= len(g_flat) {
		return true
	}
	size := max(bytes, 2 * len(g_flat))
	at := memory_try(size)
	if at == nil {
		size = bytes
		at = memory_try(size)
	}
	if at == nil {
		return false
	}
	ipc.memory_free(raw_data(g_flat), len(g_flat))
	g_flat = at[:size]
	return true
}

resource_of :: proc "contextless" (k: Key) -> ^Resource {
	if k.index <= 0 || k.index >= RESOURCES_MOST {
		return nil
	}
	r := &g_resources[k.index]
	return r if r.serial == k.serial && r.state != .Free else nil
}

// A new one, in place of the one that was not used for the longest. Not ok if all are in use.
resource_new :: proc "contextless" (address: string, part: bool) -> (k: Key, ok: bool) {
	best := 0
	for i in 1 ..< RESOURCES_MOST {
		if g_resources[i].state == .Free {
			best = i
			break
		}
		if can_go(i) && (best == 0 || g_resources[i].stamp < g_resources[best].stamp) {
			best = i
		}
	}
	if best == 0 {
		return
	}
	part_let_go(best)
	resource_drop(best)
	r := &g_resources[best]
	intrinsics.mem_zero(r, size_of(Resource))
	plain := without_fragment(address)
	g_serial += 1
	g_stamp += 1
	r.serial, r.stamp, r.state, r.part, r.outside = g_serial, g_stamp, .Waiting, part, part && !is_near()
	if !address_put(r, &r.url, plain) || !address_put(r, &r.asked, plain) {
		resource_drop(best)
		return
	}
	return {best, g_serial}, true
}

can_go :: proc "contextless" (index: int) -> bool {
	r := &g_resources[index]
	return (r.state == .Done || r.state == .Failed) && !is_shown(index)
}

resource_drop :: proc "contextless" (index: int) {
	r := &g_resources[index]
	blocks_drop(r)
	address_drop(&r.url)
	address_drop(&r.asked)
	r.state, r.size = .Free, {}
}

blocks_drop :: proc "contextless" (r: ^Resource) {
	if r.first != 0 {
		g_block_next[r.last] = g_block_free
		g_block_free = r.first
	}
	r.first, r.last, r.count = 0, 0, 0
	policy_drop(r)
}

policy_drop :: proc "contextless" (r: ^Resource) {
	if r.policy != 0 {
		g_block_next[r.policy] = g_block_free
		g_block_free = r.policy
	}
	r.policy, r.policy_count, r.policy_lost = 0, 0, false
}

// The newest one from that address, if there is one that will do. What a part of the page on show could not be asked for
// is not there for it either, only because a page from home had it.
resource_find :: proc "contextless" (address: string, mode := Mode.Plain) -> (k: Key, ok: bool) {
	plain := without_fragment(address)
	at_home := is_near()
	for i in 1 ..< RESOURCES_MOST {
		r := &g_resources[i]
		if r.state == .Free || r.stale || r.post || r.call != 0 || r.serial < k.serial || address_text(&r.asked) != plain && address_text(&r.url) != plain {
			continue
		}
		if r.near && !at_home || r.state == .Failed && r.outside && (at_home || !r.part) { // who asks now may be allowed to have it
			continue
		}
		if r.mode != mode || mode != .Plain && r.by != page_key() { // another server allows it to one page, and not to all
			continue
		}
		k, ok = {i, r.serial}, true
	}
	return
}

page_key :: proc "contextless" () -> Key {
	e := entry()
	return e.key if e != nil else {}
}

resource_add :: proc "contextless" (r: ^Resource, data: []u8) -> bool {
	if r.count + len(data) > ONE_BYTES || !flat_fit(r.count + len(data)) {
		return false
	}
	for done := 0; done < len(data); {
		used := r.count % BLOCK_BYTES
		if r.first == 0 || used == 0 {
			block := block_new(r) or_return
			if r.first == 0 {
				r.first = block
			} else {
				g_block_next[r.last] = block
			}
			r.last = block
		}
		n := copy(block_at(r.last)[used:], data[done:])
		done += n
		r.count += n
	}
	return true
}

block_new :: proc "contextless" (r: ^Resource) -> (block: u16, ok: bool) {
	for g_block_free == 0 {
		if g_piece_count * PIECE_BLOCKS < g_blocks_most && piece_add() {
			break
		}
		oldest := 0
		for i in 1 ..< RESOURCES_MOST {
			if g_resources[i].first != 0 && can_go(i) && (oldest == 0 || goes_first(&g_resources[i], &g_resources[oldest])) {
				oldest = i
			}
		}
		if oldest == 0 {
			piece_add() or_return
			break
		}
		if r.part && r.type == .Picture && !is_seen(r) && is_seen(&g_resources[oldest]) {
			part_let_go(intrinsics.ptr_sub(r, &g_resources[0]))
			return
		}
		part_let_go(oldest)
		resource_drop(oldest)
	}
	block = g_block_free
	g_block_free = g_block_next[block]
	g_block_next[block] = 0
	return block, true
}

// All of its bytes in a row, in g_flat from `at` on, until that is used for something else. Nothing if they do not fit there.
resource_bytes :: proc "contextless" (r: ^Resource, at := 0) -> []u8 {
	if !flat_fit(at + r.count) {
		return nil
	}
	count := at
	left := r.count
	for block := r.first; block != 0 && left > 0; block = g_block_next[block] {
		n := copy(g_flat[count:], block_at(block)[:min(left, BLOCK_BYTES)])
		count += n
		left -= n
	}
	g_stamp += 1
	r.stamp = g_stamp
	return g_flat[at:count]
}

resource_fail :: proc "contextless" (r: ^Resource, why: string) {
	blocks_drop(r)
	r.state = .Failed
	r.wrong_count = copy(r.wrong[:], why)
}
