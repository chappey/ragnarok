package read

import "lib:ipc"
import "lib:text/pattern"
import "lib:ui"

/*
Counts all matches of the search, from the start of the document on, a slice at a time once nothing else is to be done.
So the bar can say which of them the window is at, long before it knows how many there are.
*/

SLICE_US    :: u64(8_000) // our choice: until the keys are looked at again
SHOW_US     :: u64(120_000) // our choice: between two pictures that only have another count
TALLY_US    :: u64(60_000_000) // our choice: of work, and then the count stays open
TALLY_MOST  :: 1 << 16 // our choice: matches in a text. There are no more pages in a PDF either
PIECE_BYTES :: 64 * 1024 // our choice: of a paragraph that is looked through in one go
PIECE_OVER  :: 1024 // what of it is looked at again with the next one, for a match on both sides

g_tally: struct {
	state:   enum u8 {Off, Counting, Whole, Open}, // Open: there may be more, but nobody counts them
	at:      int, // the page or block that is next
	from:    int, // a byte of that block
	count:   int,
	is_short: bool, // a page had more than it has room for
	spent:   u64,
	show_us: u64, // when to show the next count
	// For a page how many there are in front of it, and in a text where each begins
	places:  [TALLY_MOST]u32,
}

tally_begin :: proc "contextless" () {
	t := &g_tally
	t.state, t.at, t.from, t.count, t.is_short, t.spent, t.show_us = .Counting, 0, 0, 0, false, 0, 0
}

// Counts for a moment. Shows: the bar has something new to say.
tally_step :: proc "contextless" () -> (worked, shows: bool) {
	t, d := &g_tally, document()
	if !g_marking || t.state != .Counting || d.form == .None {
		return
	}
	began := ipc.now_us()
	until := began + SLICE_US
	for t.state == .Counting && !g_letters_stopped && ipc.now_us() < until {
		if d.form == .Pages {
			page_count(d)
		} else {
			block_count(&d.flow, until)
		}
	}
	now := ipc.now_us()
	t.spent += now - began
	if t.state == .Counting && t.spent > TALLY_US {
		t.state = .Open
	}
	if t.state == .Counting && now < t.show_us {
		return true, false
	}
	t.show_us = now + SHOW_US
	return true, true
}

@(private = "file")
page_count :: proc "contextless" (d: ^Document) {
	t := &g_tally
	if t.at >= min(d.paged.count, TALLY_MOST) {
		t.state = .Open if t.is_short else .Whole
		return
	}
	t.places[t.at] = u32(t.count)
	matches, ok := page_matches(d, t.at)
	if !ok {
		return
	}
	t.count += len(matches)
	t.is_short ||= len(matches) == MATCHES_MOST
	t.at += 1
}

// Goes through one piece of a block, or a part of that.
@(private = "file")
block_count :: proc "contextless" (b: ^Flow, until: u64) {
	t := &g_tally
	if t.at >= b.block_count {
		t.state = .Whole
		return
	}
	block := &b.blocks[t.at]
	text := b.text[block.first:block.end]
	end := letter_begin(text, min(t.from + PIECE_BYTES, len(text)))
	is_last := end == len(text)
	limit := end if is_last else letter_begin(text, end - PIECE_OVER) // no match begins there or behind it
	next := t.from
	for {
		match, ok := pattern.find(&g_pattern, &g_machine, text[:end], next)
		if !ok || !is_last && int(match[0]) >= limit {
			break
		}
		if !is_last && int(match[1]) == end { // it may go on
			match, ok = pattern.find(&g_pattern, &g_machine, text, int(match[0]))
			if !ok {
				break
			}
		}
		next = pattern.after(text, match)
		if match[1] > match[0] {
			if t.count == TALLY_MOST {
				t.state = .Open
				return
			}
			t.places[t.count] = block.first + u32(match[0])
			t.count += 1
		}
		if next > limit || next >= len(text) {
			t.from = next
			break
		}
		if ipc.now_us() >= until {
			t.from = next
			return
		}
	}
	if is_last {
		t.at, t.from = t.at + 1, 0
	} else {
		t.from = max(t.from, limit)
	}
}

// The first byte of the letter that a byte belongs to
@(private = "file")
letter_begin :: proc "contextless" (text: []u8, at: int) -> int {
	at := at
	for at > 0 && at < len(text) && text[at] & 0xC0 == 0x80 {
		at -= 1
	}
	return at
}

// Which of the matches the window is at, from 1 on, or 0 if that is not known yet.
@(private = "file")
tally_index :: proc "contextless" () -> int {
	t := &g_tally
	if g_found.unit < 0 {
		return 0
	}
	if document().form == .Pages {
		return int(t.places[g_found.unit]) + g_found_index + 1 if g_found.unit < t.at else 0
	}
	low, high := 0, t.count // the first one behind it
	for low < high {
		middle := (low + high) / 2
		if int(t.places[middle]) <= g_found.at {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low if low < t.count || t.state == .Whole else 0
}

// Such as "3 / 14", or "3 / 14+ 45%" as long as it still counts.
tally_say :: proc "contextless" (text: ^ui.Phrase) {
	t, d := &g_tally, document()
	if !g_marking || t.state == .Off {
		return
	}
	if index := tally_index(); index > 0 {
		ui.phrase_number(text, u64(index))
	} else {
		ui.phrase_add(text, "-" if t.state == .Whole else "?")
	}
	ui.phrase_add(text, " / ")
	ui.phrase_number(text, u64(t.count))
	if t.state != .Whole {
		ui.phrase_add(text, "+")
	}
	if t.state == .Counting {
		all := d.paged.count if d.form == .Pages else d.flow.block_count
		ui.phrase_add(text, " counting ")
		ui.phrase_number(text, u64(t.at * 100 / max(all, 1)))
		ui.phrase_add(text, "%")
	}
}