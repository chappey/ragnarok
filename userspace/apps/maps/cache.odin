package maps

/*
Which tile is in which slot of the memory for them. It knows nothing of pixels. The least recently used one goes
first, but never one of the current round, which has all that is in sight. So a window that needs more than there
are slots does without the rest, and does not load the same tiles again and again.
*/

State :: enum u8 {
	None, // the slot is empty
	Ready,
	Awaited, // it is not in the folder, and the server is or will be asked
	Missing, // there is no such file. This and the following are remembered too, so that nobody looks again
	Damaged,
	Wrong_Size, // not 256x256
	Unreadable, // too large a file, or the disk failed
}

Slot :: struct {
	tile:  Tile,
	state: State,
	is_old: bool, // Ready, and the server has to be asked whether it is still right
	used:  u64, // the last round that it was seen in
}

Cache :: struct {
	slots: []Slot,
	round: u64,
}

// -1 if it is not there.
cache_find :: proc "contextless" (c: ^Cache, tile: Tile) -> int {
	for slot, i in c.slots {
		if slot.state != .None && slot.tile == tile {
			return i
		}
	}
	return -1
}

// The same, and it is used in this round.
cache_use :: proc "contextless" (c: ^Cache, tile: Tile) -> int {
	i := cache_find(c, tile)
	if i >= 0 {
		c.slots[i].used = c.round
	}
	return i
}

// Empties the slot that was used longest ago for another tile, whose state the caller sets. -1 if all are in use.
cache_take :: proc "contextless" (c: ^Cache, tile: Tile) -> int {
	oldest := -1
	for slot, i in c.slots {
		if slot.state == .None {
			oldest = i
			break
		}
		if slot.used < c.round && (oldest < 0 || slot.used < c.slots[oldest].used) {
			oldest = i
		}
	}
	if oldest >= 0 {
		c.slots[oldest] = {tile = tile, used = c.round}
	}
	return oldest
}
