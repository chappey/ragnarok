#+private
// The queues: commands and frames to the card, and messages from it. [doc:drivers#16] (16.3)
package iwm

import "base:intrinsics"
import "kernel:arch"
import "kernel:card"
import "kernel:log"
import "kernel:thread"

COMMAND_BYTES_MOST :: PAGE - 8 - 1 // with the header, limited by the 12-bit length of a buffer

entry_fill :: proc "contextless" (e: ^Entry, pieces: ..[]u8) {
	e^ = {count = u8(len(pieces))}
	for p, i in pieces {
		address := u64(uintptr(raw_data(p)))
		e.pieces[i] = {u32(address), u16(address >> 32) & 0xF | u16(len(p)) << 4}
	}
}

// Sets the length of an entry for the scheduler, in 32-bit words, with the checksum and a delimiter.
length_set :: proc "contextless" (queue, index: int, station: u8, bytes: int) {
	value := u16(station) << 12 | u16((bytes + 8 + 3) / 4)
	g.shared.lengths[queue][index] = value
	if index < LENGTHS - ENTRIES {
		g.shared.lengths[queue][ENTRIES + index] = value
	}
}

// -- Commands: one at a time, each with a response --

command :: proc "contextless" (code: int, data: []u8) -> (response: []u8, ok: bool) {
	if g.is_dead || len(data) > COMMAND_BYTES_MOST {
		return
	}
	index := g.command_at
	head := Command_Head{code = u8(code), group = u8(code >> 8), index = u8(index), queue = QUEUE_COMMANDS}
	bytes := &g.shared.command
	at := size_of(Command_Head)
	if head.group == 0 {
		(^Command_Head)(bytes)^ = head
	} else {
		(^Command_Head_Wide)(bytes)^ = {head = head, length = u16(len(data))}
		at = size_of(Command_Head_Wide)
	}
	at += copy(bytes[at:], data)
	entry_fill(&g.shared.commands[index], bytes[:at])
	length_set(QUEUE_COMMANDS, index, 0, 0)
	g.command_at = (index + 1) % ENTRIES
	g.is_waiting, g.has_response, g.has_failed = true, false, false
	arch.mfence()
	write(DOORBELL, QUEUE_COMMANDS << 8 | u32(g.command_at))

	ok = wait(&g.has_response, 1000)
	g.is_waiting = false
	if !ok {
		log.line("WARN", "[iwm] No response to command ", log.Hex(code))
		g.is_dead = true
		return
	}
	return g.response[:g.response_bytes], !g.has_failed
}

// Sends a command and ignores the contents of its response.
command_send :: proc "contextless" (code: int, data: ^$T) -> bool {
	_, ok := command(code, ([^]u8)(data)[:size_of(T)])
	return ok
}

// Sends a command whose response is a status number.
command_status :: proc "contextless" (code: int, data: ^$T) -> (status: u32, ok: bool) {
	response := command(code, ([^]u8)(data)[:size_of(T)]) or_return
	if len(response) < 4 {
		return
	}
	return (^u32)(raw_data(response))^, true
}

// Handles interrupts until the flag is set. False on a timeout, or if the card has failed.
wait :: proc "contextless" (flag: ^bool, ms: u64) -> bool {
	POLL_US :: 50_000 // our choice: poll in case an interrupt is lost
	end := arch.tsc_us() + ms * 1000
	for {
		interrupts_handle()
		now := arch.tsc_us()
		switch {
		case flag^:      return true
		case g.is_dead:  return false
		case now >= end: return false
		}
		thread.wait(g.event, min(end, now + POLL_US))
	}
}

// Handles all pending causes and messages. Interrupts are masked meanwhile, so that a later cause raises a new one when
// they are enabled again.
interrupts_handle :: proc "contextless" () {
	write(INT_MASK, 0)
	cause, dma := read(INT), read(INT_DMA)
	if cause == 0xFFFF_FFFF || cause &~ 0xF == 0xA5A5_A5A0 { // the card is gone, or has no power
		g.is_dead = true
		return
	}
	if cause != 0 {
		write(INT, cause | ~g.interrupts)
	}
	if dma & INT_DMA_RECEIVED != 0 {
		write(INT_DMA, INT_DMA_RECEIVED)
	}
	if cause & INT_LOADED != 0 {
		write(INT_DMA, INT_DMA_LOADED)
		g.is_loaded = true
	}
	if cause & (INT_FIRMWARE_ERROR | INT_HARDWARE_ERROR) != 0 && !g.is_dead {
		log.line("WARN", "[iwm] The firmware" if cause & INT_FIRMWARE_ERROR != 0 else "[iwm] The card", " reports an error")
		g.is_dead = true
	}
	messages_receive()
	write(INT_MASK, g.interrupts)
}

// -- Messages --

messages_receive :: proc "contextless" () {
	end := int(intrinsics.volatile_load(&g.shared.report.closed)) % ENTRIES
	if g.receive_at == end {
		return
	}
	for ; g.receive_at != end; g.receive_at = (g.receive_at + 1) % ENTRIES {
		buffer := &g.shared.received[g.receive_at]
		buffer_parse(buffer[:])
		(^u32)(buffer)^ = MESSAGE_NONE
	}
	arch.mfence()
	write(RECEIVE_WRITE, u32((end + ENTRIES - 1) % ENTRIES) &~ 7) // must be a multiple of 8
}

buffer_parse :: proc "contextless" (b: []u8) {
	for at := 0; at + size_of(Message_Head) < len(b); {
		h := intrinsics.unaligned_load((^Message_Head)(&b[at]))
		size := int(h.size & MESSAGE_SIZE_MASK)
		if h.size == MESSAGE_NONE || h.head == {} || size < size_of(Command_Head) || size > len(b) - at - 4 {
			break
		}
		message_handle(h, b[at + size_of(Message_Head):][:size - size_of(Command_Head)])
		at += (4 + size + MESSAGE_ALIGN - 1) &~ (MESSAGE_ALIGN - 1)
	}
}

message_handle :: proc "contextless" (h: Message_Head, body: []u8) {
	switch int(h.group) << 8 | int(h.code) {
	case PHY_INFO:
		if len(body) >= size_of(Phy_Info) {
			g.phy_info = (^Phy_Info)(raw_data(body))^
		}
	case FRAME_RECEIVED:
		frame_received(body)
	case FRAME_SEND:
		if h.queue == QUEUE_FRAMES && len(body) >= size_of(Frame_Sent) {
			frame_sent((^Frame_Sent)(raw_data(body)))
		}
	case BEACONS_MISSED:
		if len(body) >= size_of(Beacons_Missed) {
			beacons_missed((^Beacons_Missed)(raw_data(body)).count)
		}
	case TIME_EVENT_NOTE:
		if len(body) >= size_of(Time_Event_Note) {
			n := (^Time_Event_Note)(raw_data(body))
			if n.unique == g.time_event && n.action & TIME_EVENT_OVER != 0 {
				g.has_time_event = false
			}
		}
	case THERMAL_CRITICAL:
		COOLDOWN_US :: 30_000_000 // our choice
		log.line("WARN", "[iwm] The card is too hot, restarting it in 30 s")
		g.cooldown_until_us = arch.tsc_us() + COOLDOWN_US
		g.is_dead = true
	case SCAN_ENDED:
		scan_ended()
	case ALIVE:
		if len(body) >= size_of(Alive) {
			a := (^Alive)(raw_data(body))
			g.scheduler_base = a.scheduler_base
			g.is_alive = a.status == ALIVE_OK
		}
	case INIT_COMPLETE:
		g.is_calibrated = true
	case CALIBRATED:
		calibration_store(body)
	case ERROR:
		log.line("WARN", "[iwm] The firmware rejects a command: ", log.Hex((^u32)(raw_data(body))^ if len(body) >= 4 else 0))
	case:
		if g.is_waiting && h.queue == QUEUE_COMMANDS && int(h.index) == (g.command_at + ENTRIES - 1) % ENTRIES {
			g.response_bytes = copy(g.response[:], body)
			g.has_failed = h.group & FAILED != 0
			g.has_response = true
		}
	}
}

// -- Frames --

Slot_List :: struct { // a FIFO with room for all slots
	slots:          [card.SLOTS]u32,
	bytes:          [card.SLOTS]u32,
	pushed, popped: u32,
}

slot_push :: proc "contextless" (l: ^Slot_List, slot: u32, bytes: u32 = 0) {
	l.slots[l.pushed % card.SLOTS], l.bytes[l.pushed % card.SLOTS] = slot, bytes
	l.pushed += 1
}

slot_pop :: proc "contextless" (l: ^Slot_List) -> (slot, bytes: u32, ok: bool) {
	if l.pushed == l.popped {
		return
	}
	slot, bytes = l.slots[l.popped % card.SLOTS], l.bytes[l.popped % card.SLOTS]
	l.popped += 1
	return slot, bytes, true
}

submit :: proc "contextless" (direction: card.Direction, slot: u32, bytes: u32 = 0) {
	switch direction {
	case .Receive: slot_push(&g.empty, slot)
	case .Send:    frame_send(slot, int(bytes))
	}
}

notify :: proc "contextless" (direction: card.Direction) {
	if direction == .Send && g.is_joined && !g.is_dead {
		arch.mfence()
		write(DOORBELL, QUEUE_FRAMES << 8 | u32(g.frame_at))
	}
}

reap :: proc "contextless" (direction: card.Direction) -> (slot: u32, bytes: u32, ok: bool) {
	return slot_pop(&g.filled if direction == .Receive else &g.sent)
}

FRAME_HEAD_BYTES :: 24 // an 802.11 header with three addresses. IEEE 802.11-2020, 9.2.3

// `body` has a length, the frame and its reception status.
frame_received :: proc "contextless" (body: []u8) {
	if len(body) < 4 {
		return
	}
	count := int((^u16)(raw_data(body))^)
	if count < FRAME_HEAD_BYTES || count > card.RADIO_FRAME_BYTES_MOST || count > len(body) - 8 {
		return
	}
	frame := body[4:][:count]
	if intrinsics.unaligned_load((^u32)(&body[4 + count])) & RECEIVED_OK != RECEIVED_OK {
		return
	}
	beacon_update(frame)
	slot, _, ok := slot_pop(&g.empty)
	if !ok {
		return // no free slot: drop the frame
	}
	arch.bytes_copy(g.receive[slot][card.HEADER_BYTES:], frame)
	// Use the strongest signal of all antennas.
	strongest := i8(-128)
	for e in g.phy_info.energy[:3] {
		if e != 0 && e < 128 {
			strongest = max(strongest, -i8(e))
		}
	}
	g.radio.rx_info[slot] = {u8(g.phy_info.channel), strongest}
	slot_push(&g.filled, slot, u32(count))
}

// The header of the frame is copied into the command. The rest is sent directly from the slot.
frame_send :: proc "contextless" (slot: u32, bytes: int) {
	if !g.is_joined || g.is_dead || bytes <= FRAME_HEAD_BYTES || bytes > card.RADIO_FRAME_BYTES_MOST {
		slot_push(&g.sent, slot)
		return
	}
	Head :: struct #packed {
		using head: Command_Head,
		phy_info:      Frame_Command,
		frame:      [FRAME_HEAD_BYTES]u8,
	}
	#assert(size_of(Head) <= HEAD_BYTES)
	FIRST_PIECE :: 16
	frame := g.send[slot][card.HEADER_BYTES:][:bytes]
	index := g.frame_at
	h := (^Head)(&g.shared.heads[index])
	h^ = {head = {code = FRAME_SEND, index = u8(index), queue = QUEUE_FRAMES}}
	arch.bytes_copy(h.frame[:], frame)
	is_data := h.frame[0] & 0xC == 0x8 // 9.2.4.1
	to_group := h.frame[4] & 1 != 0
	tries := u64(uintptr(&h.phy_info.tries))
	h.phy_info = {
		length        = u16(bytes),
		flags         = FRAME_NO_BLUETOOTH | FRAME_NUMBER_IT,
		station       = OUR_STATION,
		life          = 0xFFFF_FFFF,
		tries_low     = u32(tries),
		tries_high    = u8(tries >> 32),
		requests_most = 3,
		tries_most    = 7,
	}
	if !to_group {
		h.phy_info.flags |= FRAME_WANTS_ACK
	}
	if is_data && !to_group {
		h.phy_info.flags |= FRAME_RATE_TABLE
	} else {
		h.phy_info.rate = rate_code(rate_lowest(g.join.rates_basic))
		h.phy_info.tries_most = 3
	}
	if !is_data {
		h.phy_info.kind = FRAME_KIND_NONE
		h.phy_info.timeout = 3 if h.frame[0] == 0 else 2 // longer for an association request
	}
	start := ([^]u8)(h)
	entry_fill(&g.shared.frames[index], start[:FIRST_PIECE], start[FIRST_PIECE:size_of(Head)], frame[FRAME_HEAD_BYTES:])
	length_set(QUEUE_FRAMES, index, OUR_STATION, bytes)
	if g.frame_at == g.frame_done {
		g.sent_us = arch.tsc_us()
	}
	g.frame_slots[index] = u8(slot)
	g.frame_at = (index + 1) % ENTRIES
}

frame_sent :: proc "contextless" (s: ^Frame_Sent) {
	if s.count != 1 {
		return
	}
	is_ok := s.status & 0xFF == 1 || s.status & 0xFF == 2
	rate_update(int(s.failures), is_ok)
	// All entries before `next` are done. Ignore an index outside of the pending entries.
	end := int(s.next & 0xFFF) % ENTRIES
	if (end - g.frame_done + ENTRIES) % ENTRIES > (g.frame_at - g.frame_done + ENTRIES) % ENTRIES {
		return
	}
	for ; g.frame_done != end; g.frame_done = (g.frame_done + 1) % ENTRIES {
		slot_push(&g.sent, u32(g.frame_slots[g.frame_done]))
	}
	g.sent_us = arch.tsc_us()
}

// Returns all pending slots after the card has stopped.
frames_drop :: proc "contextless" () {
	for ; g.frame_done != g.frame_at; g.frame_done = (g.frame_done + 1) % ENTRIES {
		slot_push(&g.sent, u32(g.frame_slots[g.frame_done]))
	}
}
