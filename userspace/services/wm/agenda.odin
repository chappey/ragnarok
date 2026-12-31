package wm

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"
import "lib:system/settings"

/*
What `remind` has to tell: the events and alarms of the user when it is time, and which days have events, for the month
below the clock. We open it as soon as there is a volume of the user, and never read the calendar.
[doc:services/91-reminders#91]
*/

AGENDA_AGAIN_US :: u64(60_000_000) // our choice: one that has failed is not opened before
AGENDA_FAILS    :: 3 // our choice: after so many in a row it is not opened until the settings are read again
AGENDA_GOOD_US  :: u64(3_600_000_000) // our choice: one that ran for so long begins a new row

g_agenda: struct {
	shared:  ^ipc.Agenda, // nil: it is not there
	id:      u32,
	region:  sys.Handle,
	peer:    sys.Handle,
	version: u64, // of `now`
	now:     ipc.Agenda_State, // our copy
	notes:   u32, // of these we know
	rings:   bool,
	next_us: u64, // it is not opened before
	since_us: u64, // when it came
	run:     u32, // the number of its run. 0: not known
	found:   bool, // it was there before us, so we do not know the number
	fails:   int, // in a row
}

agenda_coming :: proc "contextless" (m: ^ipc.Message) {
	a := &g_agenda
	shared := ipc.connect(ipc.Agenda, m) if a.shared == nil else nil
	if shared == nil {
		ipc.connection_drop(m)
		return
	}
	a^ = {shared = shared, id = m.id, region = m.region, peer = m.peer, notes = shared.notes, version = max(u64), since_us = ipc.now_us(), next_us = a.next_us, run = a.run, found = bool(m.restored), fails = a.fails}
}

agenda_left :: proc "contextless" (id: u32) {
	a := &g_agenda
	if a.shared != nil && a.id == id {
		ipc.connection_close(a.shared, size_of(ipc.Agenda) / sys.PAGE_BYTES, a.region, a.peer)
		a^ = {next_us = a.next_us, run = a.run, fails = a.fails + int(a.found)} // its end is told as that of any other
		month_news()
	}
}

// It could not be opened, or ended by a fault. True if the user has to be told, which is once for a row of them.
agenda_failed :: proc "contextless" () -> bool {
	g_agenda.fails += 1
	return g_agenda.fails == 1
}

// The same for the end of any program.
agenda_ended :: proc "contextless" (m: ^ipc.Message) -> (tells: bool) {
	if g_agenda.run == 0 || m.id != g_agenda.run {
		return true
	}
	g_agenda.run = 0
	return agenda_failed()
}

agenda_look :: proc "contextless" (now: u64) {
	a := &g_agenda
	if a.shared == nil {
		if g_settings_file.channel != nil && g_settings_there && a.fails < AGENDA_FAILS && now >= a.next_us {
			a.next_us = now + AGENDA_AGAIN_US
			app_open(.Remind)
		}
		return
	}
	if now - a.since_us > AGENDA_GOOD_US {
		a.fails = 0
	}
	s, wanted, wakes := a.shared, settings.preferences(&g_settings), false
	if s.preferences != wanted || !s.known {
		s.preferences = wanted
		wakes = true
	}
	year, month := month_wanted()
	if s.year != year || s.month != month || bool(s.quiet) != g_quiet {
		s.year, s.month, s.quiet = year, month, b32(g_quiet)
		wakes = true
	}
	if wakes {
		intrinsics.atomic_store(&s.known, true)
		sys.event_raise(a.peer)
	}
	if intrinsics.atomic_load(&s.version) != a.version {
		if version, ok := ipc.agenda_read(s, &a.now); ok {
			a.version = version
			agenda_check(&a.now)
			month_news()
		}
	}
	notes := intrinsics.atomic_load(&s.notes)
	for left := min(notes - a.notes, ipc.NOTES); left > 0; left -= 1 {
		n := intrinsics.volatile_load(&s.note[(notes - left) % ipc.NOTES])
		kind := Told_Kind.Rings if n.kind == .Rings else .Day
		tell("clock" if kind == .Rings else "calendar", string(n.note.text[:min(n.note.count, len(n.note.text))]), false, kind = kind)
	}
	a.notes = notes
	if rings := bool(intrinsics.volatile_load(&s.rings)); rings != a.rings {
		a.rings = rings
		lock_rings()
	}
}

// Nothing in it is taken as it comes: it was made from a file.
@(private = "file")
agenda_check :: proc "contextless" (s: ^ipc.Agenda_State) {
	s.line_count = min(s.line_count, ipc.AGENDA_LINES)
	for &line in s.lines[:s.line_count] {
		line.count = min(line.count, len(line.text))
		line.begin = clamp(line.begin, -1, 24 * 60 - 1)
		ascii_keep(line.text[:line.count])
	}
}

// The user has heard enough.
agenda_hush :: proc "contextless" () {
	if a := &g_agenda; a.shared != nil && a.rings {
		intrinsics.atomic_add(&a.shared.hushes, 1)
		sys.event_raise(a.peer)
	}
}