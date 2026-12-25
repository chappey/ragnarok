package net

// What TCP does when segments are lost, both ways: selective acknowledgments, RFC 2018, and which data goes out again,
// RFC 6675, or RFC 6582 for a host that does not know them. Services 4.32

RANGES       :: 32 // our choice: chunks that came too early, or that the other side has beyond a hole
SACK_BLOCKS  :: 4 // https://www.rfc-editor.org/rfc/rfc2018.html#section-3
REPEATS_LOST :: 3 // DupThresh, https://www.rfc-editor.org/rfc/rfc5681.html#section-3.2

// The sequence numbers from `from` up to but not `to`. Empty if both are equal.
Range :: struct {
	from, to: u32,
}

// Ranges that neither touch nor overlap
Ranges :: struct {
	count: int,
	all:   [RANGES]Range,
}

touches :: proc "contextless" (a, b: Range) -> bool {
	return !after(a.from, b.to) && !after(b.from, a.to)
}

joined :: proc "contextless" (a, b: Range) -> Range {
	return {a.from if after(b.from, a.from) else b.from, a.to if after(a.to, b.to) else b.to}
}

range_remove :: proc "contextless" (r: ^Ranges, at: int) {
	copy(r.all[at:], r.all[at + 1:r.count])
	r.count -= 1
}

range_insert :: proc "contextless" (r: ^Ranges, at: int, new: Range) {
	copy(r.all[at + 1:], r.all[at:r.count])
	r.all[at] = new
	r.count += 1
}

// -- What came too early --

// Notes a chunk that came before what is missing in front of it. The one that changed last is always the first, as the
// other side has to hear of it first. https://www.rfc-editor.org/rfc/rfc2018.html#section-4
early_add :: proc "contextless" (r: ^Ranges, chunk: Range) {
	new := chunk
	for i := 0; i < r.count; {
		if touches(r.all[i], new) {
			new = joined(r.all[i], new)
			range_remove(r, i)
		} else {
			i += 1
		}
	}
	if r.count < RANGES { // or else it has to come again
		range_insert(r, 0, new)
	}
}

// Where data that goes up to `end` goes up to together with the chunks behind it, which are not early any more.
early_take :: proc "contextless" (r: ^Ranges, up_to: u32) -> (end: u32) {
	end = up_to
	for i := 0; i < r.count; {
		if after(r.all[i].from, end) {
			i += 1
			continue
		}
		if after(r.all[i].to, end) {
			end = r.all[i].to
		}
		range_remove(r, i)
		i = 0
	}
	return
}

// The option for an acknowledgment, with two that mean nothing before it, so that all is a multiple of 4 bytes.
sack_put :: proc "contextless" (c: ^Connection, into: []u8) -> int {
	count := min(c.early.count, SACK_BLOCKS)
	if !c.sacks || count == 0 {
		return 0
	}
	into[0], into[1], into[2], into[3] = 1, 1, 5, u8(2 + count * 8)
	for r, i in c.early.all[:count] {
		(^[2]u32be)(raw_data(into[4 + i * 8:]))^ = {u32be(r.from), u32be(r.to)}
	}
	return 4 + count * 8
}

// -- What the other side has --

// Takes what an acknowledgment says about data beyond a hole. True if we did not know some of it. It only helps to choose
// what to send again, and all of it stays here until it is really acknowledged, so a lie costs the other side alone.
// https://www.rfc-editor.org/rfc/rfc2018.html#section-5
sack_in :: proc "contextless" (c: ^Connection, options: []u8) -> (news: bool) {
	if !c.sacks {
		return
	}
	for rest := options; len(rest) > 0 && rest[0] != 0; {
		if rest[0] == 1 {
			rest = rest[1:]
			continue
		}
		if len(rest) < 2 || rest[1] < 2 || int(rest[1]) > len(rest) {
			break
		}
		if rest[0] == 5 {
			for blocks := rest[2:rest[1]]; len(blocks) >= 8; blocks = blocks[8:] {
				pair := (^[2]u32be)(raw_data(blocks))^
				r := Range{u32(pair[0]), u32(pair[1])}
				if !after(r.to, r.from) || after(r.to, c.high) || !after(r.from, c.una) {
					continue // it makes no sense, or tells of something that came twice: RFC 2883, 4
				}
				news |= sacked_add(&c.sacked, r)
			}
		}
		rest = rest[rest[1]:]
	}
	return
}

// These are in their order.
sacked_add :: proc "contextless" (r: ^Ranges, block: Range) -> bool {
	at := 0
	for at < r.count && after(block.from, r.all[at].to) {
		at += 1
	}
	new := block
	if at < r.count && touches(r.all[at], new) {
		if whole := joined(r.all[at], new); whole == r.all[at] {
			return false
		}
		for at < r.count && touches(r.all[at], new) {
			new = joined(r.all[at], new)
			range_remove(r, at)
		}
	}
	if r.count == RANGES {
		return false
	}
	range_insert(r, at, new)
	return true
}

// Forgets what is acknowledged now.
sacked_trim :: proc "contextless" (c: ^Connection) {
	r := &c.sacked
	for r.count > 0 && !after(r.all[0].from, c.una) {
		range_remove(r, 0)
	}
}

// All that is missing before this counts as lost: IsLost
lost_before :: proc "contextless" (c: ^Connection) -> u32 {
	bytes := u32(0)
	#reverse for r, i in c.sacked.all[:c.sacked.count] {
		bytes += r.to - r.from
		if c.sacked.count - i >= REPEATS_LOST || bytes > (REPEATS_LOST - 1) * c.mss {
			return r.from
		}
	}
	return c.una
}

// How much is on its way, as far as we know: SetPipe
in_flight :: proc "contextless" (c: ^Connection) -> (bytes: u32) {
	if !c.recovering { // then there is nothing that was sent again
		bytes = c.next - c.una
		for r in c.sacked.all[:c.sacked.count] {
			if !after(r.to, c.next) {
				bytes -= r.to - r.from
			}
		}
		return
	}
	if !c.sacks {
		return c.next - c.una
	}
	edge := lost_before(c)
	from := c.una
	for i in 0 ..= c.sacked.count {
		to := c.sacked.all[i].from if i < c.sacked.count else c.next
		if after(to, edge) {
			bytes += to - (from if after(from, edge) else edge)
		}
		if after(c.resent, from) {
			bytes += (to if after(c.resent, to) else c.resent) - from
		}
		if i < c.sacked.count {
			from = c.sacked.all[i].to
		}
	}
	return
}

// The other side said again what it is waiting for: something behind the hole did arrive.
repeated :: proc "contextless" (c: ^Connection) {
	c.repeats += 1
	if c.recovering {
		if !c.sacks {
			c.congestion = min(c.congestion + c.mss, OUT_BYTES) // https://www.rfc-editor.org/rfc/rfc5681.html#section-3.2, 4
		}
		return
	}
	if c.repeats < REPEATS_LOST && lost_before(c) == c.una {
		return
	}
	// After a timeout all goes out again, and this may only answer that. https://www.rfc-editor.org/rfc/rfc6582.html#section-3.2, 4
	if after(c.recover, c.una) {
		return
	}
	c.recovering, c.first_due, c.rescued, c.timing = true, true, false, false
	c.recover, c.resent = c.high, c.una
	c.slow = max((c.high - c.una) / 2, 2 * c.mss)
	c.congestion = c.slow if c.sacks else c.slow + REPEATS_LOST * c.mss
}

// The hole is filled, or a part of it, by `bytes` that are acknowledged now.
recovery_step :: proc "contextless" (c: ^Connection, bytes: u32) {
	if !after(c.recover, c.una) {
		c.recovering = false
		c.congestion = c.slow
	} else if !c.sacks { // the next hole begins here. RFC 6582, 3.2, 3
		c.first_due = true
		c.congestion = max(c.congestion - min(bytes, c.congestion), c.mss) + c.mss
	}
}

// Sends one segment again, while we recover from a loss. The last resort is for when there is nothing better to send. False
// if there is nothing, or no room on the way: NextSeg
hole_send :: proc "contextless" (c: ^Connection, last_resort: bool) -> bool {
	if !c.recovering {
		return false
	}
	if c.first_due { // whatever else is on its way
		c.first_due = false
		c.resent = c.una + segment_again(c, c.una)
		return true
	}
	if !c.sacks || c.congestion < in_flight(c) + c.mss {
		return false
	}
	at := c.resent if after(c.resent, c.una) else c.una
	for r in c.sacked.all[:c.sacked.count] {
		if !after(r.from, at) && after(r.to, at) {
			at = r.to
		}
	}
	top := c.sacked.all[c.sacked.count - 1] if c.sacked.count > 0 else {c.una, c.una}
	if after(lost_before(c), at) || last_resort && after(top.from, at) {
		c.resent = at + segment_again(c, at)
		return true
	}
	if last_resort && !c.rescued && after(c.high, top.to) { // the end may be lost, which nobody would ever tell us
		c.rescued = true
		segment_again(c, c.high - c.mss if c.high - top.to > c.mss else top.to)
		return true
	}
	return false
}

// Returns how many sequence numbers it has. Never more than went out before: nobody would believe the acknowledgment.
segment_again :: proc "contextless" (c: ^Connection, at: u32) -> u32 {
	offset := at - c.una
	length := min(c.out_count - min(offset, c.out_count), c.mss, c.high - at)
	for r in c.sacked.all[:c.sacked.count] {
		if after(r.from, at) {
			length = min(length, r.from - at)
			break
		}
	}
	is_end := c.finished && offset + length == c.out_count && after(c.high, at + length)
	segment_send(c, at, length, ACK | (FIN if is_end else 0))
	c.due = now() + c.timeout // https://www.rfc-editor.org/rfc/rfc6675.html#section-6
	return length + (1 if is_end else 0)
}
