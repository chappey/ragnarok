/*
Tells the user of the events of their calendar and lets their alarms and timers ring, whatever is open. It has no window:
the window manager shows what it has to say. [doc:services/91-reminders#91]
*/
package remind

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:strings"
import "lib:sys"
import "lib:system/alarms"
import "lib:system/calendar"
import "lib:time"

SETTLE_US :: u64(200_000) // our choice: a file has to be quiet for so long before it is read
AGAIN_US  :: u64(2_000_000) // our choice: one that could not be read
LOOK_US   :: u64(60_000_000) // our choice: the longest sleep, as the clock can be set meanwhile
DAY_MOST  :: 64 // our choice: events of one day

// A file, and when to read it
Watched :: struct {
	files:   ipc.Files,
	seen:    u64,
	look_us: u64, // 0: nothing is new
}

g_calendar: Watched // the folder with the events
g_alarm_file: Watched
g_agenda: ^ipc.Agenda
g_peer: sys.Handle
g_sound: ^ipc.Audio_Stream // nil: there is no sound card
g_sound_peer: sys.Handle

g_text: [calendar.TEXT_BYTES_MOST]u8 // the events
g_text_count: int
g_alarms: alarms.All
g_today: [DAY_MOST]calendar.Event
g_today_count: int

g_day: i64 // since 1970, of which the user knows. 0: none
g_minute: int // of that day
g_told: alarms.Told
g_rings_until: u64 // 0: nothing rings
g_hushes: u32
g_state: ipc.Agenda_State // as told last

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	ipc.g_window_id = ipc.AGENDA_SOUND
	messages_read()
	if g_agenda == nil {
		ipc.exit("Only the desktop starts this program")
	}
	for !intrinsics.atomic_load(&g_agenda.known) {
		ipc.wake_wait()
		messages_read()
	}
	for {
		messages_read()
		now := ipc.now_us()
		if watched_look(&g_calendar, now) {
			calendar_read(now)
			g_state.year = 0 // all of it anew
		}
		if watched_look(&g_alarm_file, now) {
			error: ipc.Fs_Error
			if g_alarms, error = alarms.load(&g_alarm_file.files); error != .None {
				g_alarm_file.look_us = now + AGAIN_US
			}
		}
		next := now + LOOK_US
		clock_look(now, &next)
		agenda_tell()
		sound_look(now, &next)
		for w in ([2]^Watched{&g_calendar, &g_alarm_file}) {
			if w.look_us != 0 {
				next = min(next, w.look_us)
			}
		}
		ipc.wake_wait(next)
	}
}

messages_read :: proc "contextless" () {
	for m in ipc.message_pop() {
		#partial switch m.kind {
		case .Connect:
			#partial switch m.service {
			case .Agenda: g_agenda, g_peer = ipc.connect(ipc.Agenda, m), m.peer
			case .Audio:  g_sound, g_sound_peer = ipc.connect(ipc.Audio_Stream, m), m.peer
			case .Files:
				w := &g_alarm_file if string(m.text[:min(m.text_count, len(m.text))]) == ipc.ALARMS_FILE else &g_calendar
				if w.files.channel != nil {
					ipc.connection_drop(m)
					continue
				}
				w.files = ipc.files_open(m)
				w.seen = ipc.fs_watch(&w.files)
				w.look_us = 1 // now
			case: ipc.connection_drop(m)
			}
		case .Disconnect: // the volume is gone, and all that was planned stays
			for w in ([2]^Watched{&g_calendar, &g_alarm_file}) {
				if w.files.channel != nil && w.files.id == m.id {
					ipc.files_close(&w.files)
					w^ = {}
				}
			}
		}
	}
}

// Whether it is time to read it.
watched_look :: proc "contextless" (w: ^Watched, now: u64) -> bool {
	if ipc.fs_changed(&w.files, &w.seen) {
		w.look_us = now + SETTLE_US
	}
	if w.look_us == 0 || now < w.look_us {
		return false
	}
	w.look_us = 0
	return true
}

calendar_read :: proc "contextless" (now: u64) {
	f := &g_calendar.files
	error := ipc.fs_call(f, .Open, calendar.FILE)
	if error == .Not_Found || error == .None && (f.channel.is_directory || f.channel.size > calendar.TEXT_BYTES_MOST) { // as calendar does
		g_text_count = 0
		return
	}
	if error == .None {
		g_text_count, error = ipc.fs_load(f, g_text[:])
	}
	if error != .None {
		g_text_count = 0
		g_calendar.look_us = now + AGAIN_US
	}
}

date_of :: proc "contextless" (day: i64) -> calendar.Date {
	d := time.date(day * time.DAY)
	return {int(d[0]), int(d[1]), int(d[2])}
}

text_now :: proc "contextless" () -> string {
	return string(g_text[:g_text_count])
}

// -- What is due --

clock_look :: proc "contextless" (now: u64, next: ^u64) {
	unix := ipc.now_unix()
	p := intrinsics.volatile_load(&g_agenda.preferences)
	offset, city := int(p.utc_offset_min), int(p.city)
	if city > 0 && city <= len(time.CITIES) { // not a moment later than the window manager
		offset = time.city_offset(time.CITIES[city - 1], unix)
	}
	from, to, since := alarms.told_next(&g_told, unix, i64(now / 1_000_000), offset, city)
	day, minute := to / alarms.DAY_MIN, int(to % alarms.DAY_MIN)
	second := i64(minute) * 60 + unix % 60
	after := int(from - day * alarms.DAY_MIN)
	if after < 0 && from / alarms.DAY_MIN == g_day { // what was in the last minutes of yesterday
		events_due(int(from % alarms.DAY_MIN), alarms.DAY_MIN - 1)
	}
	if day != g_day || g_state.year == 0 {
		today_find(date_of(day))
	}
	if day != g_day {
		g_day = day
		today_tell(minute)
	}
	g_minute = minute
	events_due(after, minute)
	for &a in g_alarms.alarms[:g_alarms.alarm_count] {
		if alarms.alarm_is_due(&a, from, to) {
			text: [time.TEXT_BYTES]u8
			ring(clock_text(text[:], a.minute), " " if a.name.count > 0 else "", alarms.name_text(&a.name))
		}
	}
	left := time.DAY - second // to midnight
	for e in g_today[:g_today_count] {
		if int(e.begin) > minute {
			left = min(left, i64(e.begin) * 60 - second)
		}
	}
	for &a in g_alarms.alarms[:g_alarms.alarm_count] {
		if a.minute > minute && alarms.alarm_is_on(&a, day) {
			left = min(left, i64(a.minute) * 60 - second)
		}
	}
	for &t in g_alarms.timers[:g_alarms.timer_count] {
		if t.state != .Runs {
			continue
		}
		if t.end_unix > since && t.end_unix <= unix {
			switch {
			case t.round > 0 && t.is_break: ring("The break is over")
			case t.round > 0:               ring("Time for a break")
			case t.name.count > 0:          ring(alarms.name_text(&t.name), ": the time is up")
			case:                           ring("The time is up")
			}
		} else if t.end_unix > unix {
			left = min(left, t.end_unix - unix)
		}
	}
	next^ = min(next^, now + u64(max(left, 1)) * 1_000_000)
}

// Tells of all that begins after one minute of the day, up to another.
events_due :: proc "contextless" (after, upto: int) {
	for e in g_today[:g_today_count] {
		if e.begin == calendar.ALL_DAY || int(e.begin) <= after || int(e.begin) > upto {
			continue
		}
		event_tell("Now: ", e, 0)
		if !intrinsics.volatile_load(&g_agenda.quiet) && g_rings_until == 0 {
			alarms.chime_start(g_sound, g_sound_peer, once = true)
		}
	}
}

clock_text :: proc "contextless" (into: []u8, minute: int) -> string {
	return time.clock_text(into, {3 = u32(minute / 60), 4 = u32(minute % 60)}, bool(intrinsics.volatile_load(&g_agenda.preferences.hour_24)))
}

// What is left of a day that begins, or when we do.
today_tell :: proc "contextless" (minute: int) {
	left, first := 0, -1
	for e, i in g_today[:g_today_count] {
		if e.begin == calendar.ALL_DAY || int(e.begin) >= minute {
			left += 1
			first = i if first < 0 else first
		}
	}
	if left > 0 {
		event_tell("Today: ", g_today[first], left - 1)
	}
}

event_tell :: proc "contextless" (when_: string, e: calendar.Event, more: int) {
	clock: [time.TEXT_BYTES]u8
	at := clock_text(clock[:], int(e.begin)) if e.begin != calendar.ALL_DAY else ""
	rest: [32]u8
	and_more := fmt.bprintf(rest[:], ", and %i more", more) if more > 0 else ""
	ipc.agenda_note(g_agenda, g_peer, .Event, when_, at, " " if at != "" else "", calendar.title_text(text_now(), e), and_more)
}

// -- Sound --

ring :: proc "contextless" (parts: ..string) {
	ipc.agenda_note(g_agenda, g_peer, .Rings, ..parts)
	alarms.chime_start(g_sound, g_sound_peer, g_rings_until != 0)
	g_rings_until = ipc.now_us() + alarms.RING_US
	g_agenda.rings = true
}

sound_look :: proc "contextless" (now: u64, next: ^u64) {
	hushes := intrinsics.atomic_load(&g_agenda.hushes)
	if g_rings_until != 0 && (hushes != g_hushes || now >= g_rings_until) {
		alarms.chime_stop(g_sound)
		g_rings_until = 0
		g_agenda.rings = false
		sys.event_raise(g_peer)
	}
	g_hushes = hushes
	if g_rings_until != 0 {
		next^ = min(next^, g_rings_until)
	}
	alarms.chime_feed(g_sound, g_sound_peer)
}

// -- For the month below the clock --

// The events of a day, those for all of it first.
today_find :: proc "contextless" (date: calendar.Date) {
	@(static) found: [DAY_MOST]calendar.Event
	number, days := calendar.day_number(date), calendar.days_in(date)
	count := 0
	for at := 0; at < g_text_count && count < len(found); {
		line, end := strings.line_at(text_now(), at)
		if e, error := calendar.line_parse(line); error == .None && calendar.falls_on(e, date, number, days) {
			e.line = i32(at)
			found[count] = e
			count += 1
		}
		at = end
	}
	g_today_count = calendar.day_find(found[:count], date, g_today[:])
}

agenda_tell :: proc "contextless" () {
	year, month := intrinsics.volatile_load(&g_agenda.year), intrinsics.volatile_load(&g_agenda.month)
	@(static) told_day: i64
	@(static) told_minute: int
	if year == g_state.year && month == g_state.month && told_day == g_day && told_minute == g_minute {
		return
	}
	new := ipc.Agenda_State{year = year, month = month, days = g_state.days}
	if (year != g_state.year || month != g_state.month) && year >= 1 && year <= calendar.YEAR_MOST && month >= 1 && month <= 12 {
		new.days = month_find(int(year), int(month))
	}
	told_day, told_minute = g_day, g_minute
	for e in g_today[:g_today_count] {
		if e.begin != calendar.ALL_DAY && int(e.begin) + int(e.minutes) < g_minute {
			continue // over
		}
		new.count += 1
		if new.line_count < ipc.AGENDA_LINES {
			ipc.agenda_line_set(&new.lines[new.line_count], int(e.begin), calendar.title_short(calendar.title_text(text_now(), e)))
			new.line_count += 1
		}
	}
	if new != g_state {
		g_state = new
		ipc.agenda_write(g_agenda, g_peer, &g_state)
	}
}

month_find :: proc "contextless" (year, month: int) -> (found: u32) {
	first := calendar.Date{year, month, 1}
	number, days := calendar.day_number(first), calendar.days_in(first)
	for at := 0; at < g_text_count; {
		line, end := strings.line_at(text_now(), at)
		if e, error := calendar.line_parse(line); error == .None && e.first < number + i32(days) && e.last >= number {
			for day in 0 ..< days {
				if calendar.falls_on(e, {year, month, day + 1}, number + i32(day), days) {
					found |= 1 << u32(day)
				}
			}
		}
		at = end
	}
	return
}