package calendar

import "lib:events"
import "lib:ipc"
import "lib:time"
import "lib:ui"

// Reminds of the events of today while the program runs: of all when it starts and when a day begins, and of each
// when it does. Services 41

g_reminded_day: events.Date // of which the user knows
g_reminded_until: int // minutes of that day
g_reminder_events: [events.EVENTS_MOST]events.Event

// Returns when to look again, in seconds from now.
reminders_look :: proc "contextless" () -> (seconds: i64) {
	now := local_now()
	second := now % time.DAY
	minute := int(second / 60)
	seconds = time.DAY - second
	day := today()
	count := events.day_find(events_now(), day, g_reminder_events[:])
	if day != g_reminded_day {
		g_reminded_day, g_reminded_until = day, minute
		left, first := 0, -1
		for e, i in g_reminder_events[:count] {
			if e.begin == events.ALL_DAY || int(e.begin) >= minute {
				left += 1
				first = i if first < 0 else first
			}
		}
		if left > 0 {
			remind("Today: ", g_reminder_events[first], left - 1)
		}
	}
	for e in g_reminder_events[:count] {
		if e.begin == events.ALL_DAY {
			continue
		}
		if int(e.begin) > g_reminded_until && int(e.begin) <= minute {
			remind("Now: ", e, 0)
		} else if int(e.begin) > minute {
			seconds = min(seconds, i64(e.begin) * 60 - second)
		}
	}
	g_reminded_until = max(minute, g_reminded_until)
	return max(seconds, 1)
}

@(private = "file")
remind :: proc "contextless" (when_: string, e: events.Event, more: int) {
	about: ui.Phrase
	if e.begin != events.ALL_DAY {
		time_add(&about, int(e.begin))
		ui.phrase_add(&about, " ")
	}
	rest: ui.Phrase
	if more > 0 {
		ui.phrase_add(&rest, ", and ")
		ui.phrase_number(&rest, u64(more))
		ui.phrase_add(&rest, " more")
	}
	ipc.window_note(when_, ui.phrase_text(&about), events.title_text(text_now(), e), ui.phrase_text(&rest))
}
