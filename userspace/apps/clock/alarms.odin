package clock

import "lib:draw"
import "lib:ipc"
import "lib:system/alarms"
import "lib:time"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

/*
The alarms, which `remind` lets ring, so that they need no window. The file has them, and the timers while no window
does: we take those out when we open, and put them back when we go. So there is always one of us who rings.
[doc:services/91-reminders#91]
*/

g_file: ^ipc.Files // nil: we were started without it
g_file_seen: u64
g_kept: alarms.All // what is in the file
g_alarm_list: ui.List

alarms_open :: proc "contextless" () {
	g_file = app.file_find(ipc.ALARMS_FILE)
	if g_file == nil {
		return
	}
	g_file_seen = ipc.fs_watch(g_file)
	there, error := alarms.load(g_file)
	if error == .None && there.timer_count > 0 {
		@(static) taken: alarms.All // they are ours once they are not in the file any more
		there, error = alarms.change(g_file, proc "contextless" (all: ^alarms.All, data: rawptr) {
			taken := (^alarms.All)(data)
			taken.timers, taken.timer_count = all.timers, all.timer_count
			all.timer_count = 0
		}, &taken)
		if error == .None {
			timers_take(&taken)
		}
	}
	if error != .None {
		g_message = ipc.fs_error_text(error)
		return
	}
	alarms_set(&there)
}

@(private = "file")
alarms_set :: proc "contextless" (there: ^alarms.All) {
	g_kept = there^
	g_alarm_list.count = g_kept.alarm_count
	g_alarm_list.picked = clamp(g_alarm_list.picked, 0, max(g_alarm_list.count - 1, 0))
}

// Another window may have changed them. True if so.
alarms_look :: proc "contextless" () -> bool {
	if g_file == nil || !ipc.fs_changed(g_file, &g_file_seen) || g_typing == .Change_Alarm {
		return false
	}
	there, error := alarms.load(g_file)
	if error != .None || there == g_kept {
		return false
	}
	alarms_set(&there)
	return true
}

@(private = "file")
timers_take :: proc "contextless" (from: ^alarms.All) {
	now, unix := ipc.now_us(), ipc.now_unix()
	for &kept, i in from.timers[:from.timer_count] {
		t := &g_timers[i]
		t^ = {total_us = u64(kept.total_s) * SECOND, pomodoro = kept.round > 0, is_break = kept.is_break, round = kept.round}
		t.name, t.name_count = kept.name.bytes, kept.name.count
		switch kept.state {
		case .Ready:
		case .Rests: t.state, t.rest_us = .Paused, u64(kept.rest_s) * SECOND
		case .Runs:
			if kept.end_unix > unix {
				t.state, t.end_us = .Running, now + min(u64(kept.end_unix - unix) * SECOND, TIMER_MOST)
			} else { // `remind` has said so
				t.state, t.end_us, g_rung_unix[i] = .Over, now, kept.end_unix
			}
		}
	}
	g_timer_list.count = from.timer_count
	g_tab = .Timer
}
#assert(alarms.TIMERS_MOST == TIMERS_MOST && alarms.NAME_BYTES == NAME_BYTES)

// Whether a timer is worth keeping: the one that is there from the start is not, before it is used.
@(private = "file")
timer_is_used :: proc "contextless" (t: ^Timer) -> bool {
	return t.state == .Running || t.state == .Paused || t.name_count > 0
}

// The end of the program. The timers go on without it.
leave :: proc "contextless" () -> ! {
	runs, any := false, false
	for &t in timers_now() {
		runs |= t.state == .Running
		any |= timer_is_used(&t)
	}
	if any && g_file != nil {
		_, error := alarms.change(g_file, proc "contextless" (all: ^alarms.All, data: rawptr) {
			now, unix := ipc.now_us(), ipc.now_unix()
			for &t in timers_now() {
				if all.timer_count == len(all.timers) { // of another window
					break
				}
				if !timer_is_used(&t) {
					continue
				}
				kept := alarms.Timer{total_s = int(t.total_us / SECOND), round = min(t.round, alarms.ROUNDS_MOST) if t.pomodoro else 0, is_break = t.is_break, name = {t.name, t.name_count}}
				left := seconds_left(timer_rest(&t, now))
				#partial switch t.state {
				case .Running: kept.state, kept.end_unix = .Runs, unix + i64(left)
				case .Paused:  kept.state, kept.rest_s = .Rests, int(left)
				}
				all.timers[all.timer_count] = kept
				all.timer_count += 1
			}
		}, nil)
		if error != .None && runs {
			ipc.exit("The timers end with the window: ", ipc.fs_error_text(error))
		}
	}
	ipc.exit()
}

// -- Changes --

@(private = "file")
Edit :: struct {
	old, new: alarms.Alarm,
	what:     enum {
		Add,
		Change,
		Delete,
	},
	is_full:  bool,
	place:    int,
}

@(private = "file")
alarm_edit :: proc "contextless" (e: ^Edit) {
	there, error := alarms.change(g_file, proc "contextless" (all: ^alarms.All, data: rawptr) {
		e := (^Edit)(data)
		at := all.alarm_count
		if e.what != .Add {
			for a, i in all.alarms[:all.alarm_count] {
				at = i if a == e.old else at
			}
			if at == all.alarm_count { // it is gone
				return
			}
		}
		if e.what == .Delete {
			copy(all.alarms[at:], all.alarms[at + 1:all.alarm_count])
			all.alarm_count -= 1
			return
		}
		if at == len(all.alarms) {
			e.is_full = true
			return
		}
		all.alarms[at], e.place = e.new, at
		all.alarm_count = max(all.alarm_count, at + 1)
	}, e)
	switch {
	case error != .None: g_message = ipc.fs_error_text(error)
	case:
		alarms_set(&there)
		g_message = "16 alarms at most: d deletes one" if e.is_full else ""
	}
	ipc.fs_changed(g_file, &g_file_seen) // that was us
}

// The day since 1970 and the minute of it, by the clock of the user
@(private = "file")
now_here :: proc "contextless" () -> (day: i64, minute: int) {
	local := max(ipc.now_unix() + i64(ipc.window_preferences().utc_offset_min) * 60, 0)
	return local / time.DAY, int(local % time.DAY / 60)
}

// One without days rings the next time that it is so late.
@(private = "file")
alarm_date :: proc "contextless" (a: ^alarms.Alarm) {
	if a.days == {} {
		day, minute := now_here()
		a.date = day if a.minute > minute else day + 1
	}
}

@(private = "file")
alarm_picked :: proc "contextless" () -> ^alarms.Alarm {
	return &g_kept.alarms[g_alarm_list.picked] if g_alarm_list.picked < g_kept.alarm_count else nil
}

alarm_toggle :: proc "contextless" () {
	a := alarm_picked()
	if a == nil || g_file == nil {
		return
	}
	e := Edit{old = a^, new = a^, what = .Change}
	day, minute := now_here()
	if _, comes := alarms.alarm_next(a, day, minute); comes {
		e.new.off = true
	} else { // it is off, or was once and is over
		e.new.off = false
		if a.days == {} && a.date * 24 * 60 + i64(a.minute) <= day * 24 * 60 + i64(minute) {
			alarm_date(&e.new)
		}
	}
	alarm_edit(&e)
}

alarm_delete :: proc "contextless" () {
	if a := alarm_picked(); a != nil && g_file != nil {
		alarm_edit(&Edit{old = a^, what = .Delete})
	}
}

alarm_begin :: proc "contextless" (typing: Typing) {
	a := alarm_picked()
	if g_file == nil || typing == .Change_Alarm && a == nil {
		return
	}
	g_typed, g_typing = {}, typing
	if typing == .Change_Alarm {
		text: [ui.FIELD_BYTES]u8
		plain := a^
		plain.off = false
		ui.field_set(&g_typed, alarms.alarm_text(text[:], &plain))
	}
}

alarm_save :: proc "contextless" () {
	new, ok := alarms.alarm_parse(ui.field_text(&g_typed))
	if !ok {
		g_message = "A time, maybe days, and a name: 7:00 weekdays Wake up"
		return
	}
	day, minute := now_here()
	if new.date == 0 {
		alarm_date(&new)
	} else if _, comes := alarms.alarm_next(&new, day, minute); !comes && !new.off {
		g_message = "That is over already"
		return
	}
	e := Edit{new = new, what = .Add}
	if g_typing == .Change_Alarm {
		e.old, e.what = alarm_picked()^, .Change
	}
	alarm_edit(&e)
	if g_message == "" {
		g_alarm_list.picked = e.place
	}
	g_typing = .None
}

// -- Drawing --

alarm_draw :: proc "contextless" (c: ^ui.Context, area, foot: draw.Rect) -> (action: Action) {
	area, line := area, ui.line_height(c)
	if g_file == nil {
		ui.label(c, ui.panel(c, area), "Open the clock from the launcher to set alarms", theme.MUTED_HI, .Center)
		hints_draw(c, foot, "Tab next view", "q quit")
		return
	}
	if g_typing != .None {
		ui.text_input(c, foot, "New alarm: " if g_typing == .New_Alarm else "Alarm: ", &g_typed)
	} else if g_message != "" {
		ui.label(c, foot, g_message, theme.ERR)
	} else {
		hints_draw(c, foot, "Space on or off", "n new", "e change", "d delete", "Tab next view", "q quit")
	}
	if area.h >= 7 * line {
		action = buttons_draw(c, &area, {{"New", "n", .New, false}, {"Change", "e", .Change, false}, {"Delete", "d", .Delete, false}})
	}
	area = ui.panel(c, area)
	if g_typing != .None {
		examples := [?]string{"7:00 weekdays Wake up", "7:30pm mon,thu Gym", "20:00 daily", "9:15 Call Ann"}
		if g_message != "" {
			ui.label(c, ui.line_take(c, &area), g_message, theme.ERR)
		}
		for example in examples {
			ui.label(c, ui.line_take(c, &area), example, theme.MUTED_HI)
		}
		draw.split_top(&area, theme.GAP_OUT)
	} else if g_kept.alarm_count == 0 {
		ui.label(c, area, "No alarms yet: n makes one", theme.MUTED, .Center)
		return
	}
	day, minute := now_here()
	hour_24 := bool(ipc.window_preferences().hour_24)
	rows, click := ui.list(c, area, &g_alarm_list)
	for place, i in ui.list_row(&rows) {
		r, a := place, &g_kept.alarms[i]
		left, comes := alarms.alarm_next(a, day, minute)
		color := theme.FG_HI if comes else theme.MUTED
		box := draw.split_left(&r, c.text.height)
		box_draw(c, box, comes)
		if click != .None && i == g_alarm_list.picked && draw.contains(box, c.pointer) {
			action = .Toggle
		} else if click == .Again && action == .None {
			action = .Change
		}
		draw.split_left(&r, theme.GAP_IN)
		text: [time.TEXT_BYTES]u8
		at := time.clock_text(text[:], {3 = u32(a.minute / 60), 4 = u32(a.minute % 60)}, hour_24, aligned = true)
		ui.label(c, draw.split_left(&r, ui.columns(c, 9)), at, color)
		if r.w >= ui.columns(c, 40) { // how long until then
			next: ui.Phrase
			if comes {
				left_add(&next, left, minute)
			} else {
				ui.phrase_add(&next, "off" if a.off else "over")
			}
			ui.label(c, draw.split_right(&r, ui.columns(c, 14)), ui.phrase_text(&next), theme.MUTED_HI, .Right)
		}
		days: [32]u8
		when_ := alarms.days_text(days[:], a)
		if a.days == {} && a.date - day >= 0 && a.date - day <= 1 {
			when_ = "today" if a.date == day else "tomorrow"
		}
		ui.label_next(c, &r, when_, theme.MUTED_HI if comes else theme.MUTED)
		draw.split_left(&r, ui.columns(c, 2))
		ui.label(c, r, alarms.name_text(&a.name), color)
	}
	return
}

// "in 8 h 3 min", "in 3 days": those are counted by their midnights
@(private = "file")
left_add :: proc "contextless" (p: ^ui.Phrase, minutes, minute: int) {
	ui.phrase_add(p, "in ")
	if minutes >= 2 * 24 * 60 {
		ui.phrase_number(p, u64((minute + minutes) / (24 * 60)))
		ui.phrase_add(p, " days")
		return
	}
	if minutes >= 60 {
		ui.phrase_number(p, u64(minutes / 60))
		ui.phrase_add(p, " h ")
	}
	ui.phrase_number(p, u64(minutes % 60))
	ui.phrase_add(p, " min")
}
