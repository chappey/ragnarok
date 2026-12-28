#+vet !unused-procedures
package song

import "lib:media/synth"

/*
XM files, which FastTracker 2 began with. "The Unofficial XM File Format Specification" by Vladimir Kameñar, and
https://wiki.multimedia.cx/index.php/Fast_Tracker_2_Extended_Module for what is wrong in many files. Numbers have their low
byte first.
*/

@(private="file")
SAMPLE_HEAD_BYTES :: 40 // whatever the file says, as the second one advises

@(private)
xm_is :: proc "contextless" (m: ^Module) -> bool {
	text: [17]u8
	return len(m.bytes) >= 80 && name_at(m, 0, text[:]) == "Extended Module: "
}

@(private)
xm_read :: proc "contextless" (m: ^Module) -> Module_Error {
	if u16_at(m, 58) < 0x0104 {
		return .Old_Version
	}
	m.is_xm = true
	m.order_count, m.restart = u16_at(m, 64), u16_at(m, 66)
	m.channels, m.pattern_count = u16_at(m, 68), u16_at(m, 70)
	instruments := min(u16_at(m, 72), len(m.instruments))
	m.is_linear = u16_at(m, 74) & 1 != 0
	if m.order_count < 1 || m.order_count > 256 || m.channels < 1 || m.channels > 64 || m.pattern_count > 256 {
		return .Damaged
	}
	m.speed, m.tempo = clamp(u16_at(m, 76), 1, SPEED_MOST), clamp(u16_at(m, 78), TEMPO_LEAST, TEMPO_MOST)
	for i in 0 ..< m.order_count {
		m.order[i] = byte_at(m, 80 + i)
	}

	at := 60 + u32_at(m, 60)
	for &p in m.patterns[:m.pattern_count] {
		from := at + u32_at(m, at)
		p.rows, p.at, p.end = clamp(u16_at(m, at + 5), 1, 256), from, from + u16_at(m, at + 7)
		if at + 9 > len(m.bytes) {
			m.lost += {.Patterns}
			p = {rows = 64}
			continue
		}
		at = max(p.end, at + 9)
	}
	for &i, number in m.instruments[:instruments] {
		if at + 29 > len(m.bytes) {
			m.lost += {.Sounds}
			break
		}
		at = instrument_read(m, &i, number, at)
	}
	return .None
}

@(private="file")
instrument_read :: proc "contextless" (m: ^Module, i: ^Source_Instrument, number, at: int) -> (next: int) {
	text: [22]u8
	i.patch = synth.patch_default()
	synth.patch_name_set(&i.patch, name_at(m, at + 4, text[:]))
	count := u16_at(m, at + 27)
	next = at + max(u32_at(m, at), 29)
	if count == 0 {
		return
	}
	i.first, i.count, i.map_at = m.sample_count, min(count, SOURCES_MOST - m.sample_count), at + 33
	if i.count < count {
		m.lost += {.Sounds}
	}
	patch_make(m, &i.patch, at)
	sound_at := next + count * SAMPLE_HEAD_BYTES
	for n in 0 ..< count {
		from := next + n * SAMPLE_HEAD_BYTES
		if from + SAMPLE_HEAD_BYTES > len(m.bytes) {
			break
		}
		bytes := u32_at(m, from)
		if n < i.count {
			s := &m.samples[m.sample_count]
			m.sample_count += 1
			kind := byte_at(m, from + 14)
			s.is_wide, s.is_delta, s.is_unknown = kind & 0x10 != 0, true, byte_at(m, from + 17) == 0xAD
			width := 2 if s.is_wide else 1
			s.at, s.bytes = sound_at, bytes
			if kind & 0x20 != 0 { // two sides, one behind the other: the left one
				s.bytes /= 2
			}
			if kind & 3 == 1 || kind & 3 == 2 {
				s.loop_at, s.loop_count, s.turns = u32_at(m, from + 4) / width, u32_at(m, from + 8) / width, kind & 3 == 2
			}
			s.volume = min(int(byte_at(m, from + 12)), VOLUME_MOST)
			s.relative = f32(i8(byte_at(m, from + 16))) + f32(i8(byte_at(m, from + 13))) / 128
			s.instrument = u8(number)
			name_at(m, from + 18, s.name[:])
		}
		sound_at += bytes
	}
	i.count = m.sample_count - i.first // the others were cut off
	return sound_at
}

/*
An envelope of up to 12 points becomes one of ours: up to its loudest point, down to where it is held or ends, and away as fast
as the fadeout says. A point has a tick, of 20 ms here, and a volume up to 64.
*/
@(private="file")
patch_make :: proc "contextless" (m: ^Module, p: ^synth.Patch, at: int) {
	TICK_MS :: 20 // at 125 beats a minute
	synth.param_set(p, .Attack, 1)
	synth.param_set(p, .Sustain, 100)
	synth.param_set(p, .Release, 5)
	synth.param_set(p, .Volume, 100)
	points, kind := min(int(byte_at(m, at + 225)), 12), byte_at(m, at + 233)
	if kind & 1 == 0 || points < 2 {
		return
	}
	point :: proc "contextless" (m: ^Module, at, number: int) -> (tick, volume: int) {
		return u16_at(m, at + 129 + number * 4), min(u16_at(m, at + 131 + number * 4), 64)
	}
	held := points - 1
	if kind & 2 != 0 {
		held = min(int(byte_at(m, at + 227)), held)
	}
	top, top_tick, top_volume := 0, 0, 0
	for i in 0 ..= held {
		if tick, volume := point(m, at, i); volume > top_volume {
			top, top_tick, top_volume = i, tick, volume
		}
	}
	if top_volume == 0 {
		synth.param_set(p, .Volume, 0)
		return
	}
	_, first := point(m, at, 0)
	held_tick, held_volume := point(m, at, held)
	synth.param_set(p, .Attack, i32(max(top_tick * TICK_MS * (top_volume - first) / top_volume, 1)))
	if held > top {
		synth.param_set(p, .Decay, i32(max((held_tick - top_tick) * TICK_MS, 5)))
	}
	synth.param_set(p, .Sustain, i32(held_volume * 100 / top_volume))
	fadeout := u16_at(m, at + 239)
	synth.param_set(p, .Release, i32(65536 / fadeout * TICK_MS) if fadeout > 0 else 8000)
}

@(private)
xm_row :: proc "contextless" (m: ^Module, p: ^Source_Pattern, at: int, row: []Raw_Cell) -> (next: int) {
	next = at
	for &cell in row {
		cell = {}
		if next >= p.end || next >= len(m.bytes) {
			continue
		}
		mask := byte_at(m, next)
		if mask & 0x80 == 0 {
			mask = 0x1F // all of it is there, and the first is the note itself
		} else {
			next += 1
		}
		for part in ([5]^u8{&cell.note, &cell.instrument, &cell.volume, &cell.effect, &cell.value}) {
			if mask & 1 != 0 {
				part^ = byte_at(m, next)
				next += 1
			}
			mask >>= 1
		}
	}
	return
}
