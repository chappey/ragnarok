package wm

import "base:intrinsics"
import "lib:ipc"

/*
A program asks the user for a file or folder. That opens `files` above its window, to choose one, and init then connects the program
to what was chosen and to nothing else. So the pick is the permission, and all here is about one thing: that it was the
user, and that they knew for whom. [doc:services/05-wm#5] (5.30), [doc:security#3] (3.32)
*/

CHOICE_US       :: u64(2_000_000) // our choice: after a key or a button, a program that is busy still can ask
CHOOSER_COLUMNS :: 116 // our choice, as is the next
CHOOSER_ROWS    :: 40

g_choice: struct {
	step:    enum {
		None,
		Asked, // init opens the chooser
		Open,
		Given, // init connects the program
	},
	asker:   u32, // a window, as is
	chooser: u32,
	wish:    ipc.Choice, // our copy, so that it cannot change while the user looks
	number:  i16, // of it
	coming:  bool, // init has not answered yet. A chooser that still comes is for the wish before, which may be over
}

// Takes a new wish of a window, and what was chosen in the chooser.
choice_look :: proc "contextless" (w: ^Window, i: int) {
	c := &g_choice
	if choices := intrinsics.atomic_load(&w.shared.choices); choices != w.choices {
		w.choices = choices
		if is_known := intrinsics.volatile_load(&w.shared.choice.kind) == .Asked; is_known && c.step != .None && c.asker == w.id {
			// The user is at it
		} else if !is_known && c.step == .None && !c.coming && w.touched && ipc.now_us() - w.touched_us <= CHOICE_US && choice_is_above(w.id) {
			w.touched = false
			c.step, c.asker, c.chooser, c.coming = .Asked, w.id, 0, true
			c.wish, c.number = intrinsics.volatile_load(&w.shared.choice), w.shared.choice_number
			request_add({op = .App, id = u32(ipc.App.Chooser)})
		} else {
			choice_tell(w)
		}
	}
	if picks := intrinsics.atomic_load(&w.shared.picks); picks != w.picks && !g_drop.is_out {
		w.picks = picks
		if c.step == .Open && w.id == c.chooser && i == g_overlay {
			c.step = .Given
			files_send(w.id, c.asker, &w.shared.drag, c.wish.kind != .Save && !c.wish.writes, .Chosen)
		}
	}
}

// Says that there is no file for what a window has asked last.
choice_tell :: proc "contextless" (w: ^Window) {
	choice_send(w, w.shared.choice_number, 0)
}

// It is waited for, so it comes even if the program has not read its events for so long that there is no room now.
choice_send :: proc "contextless" (w: ^Window, number: i16, count: u32) {
	send_to(w, {kind = .Chosen, code = u8(count), x = number})
}

// Whether the window with that number has the keys, and the user is at nothing else.
choice_is_above :: proc "contextless" (id: u32) -> bool {
	i := key_window()
	return i >= 0 && i != g_overlay && g_windows[i].id == id && g_menu == .None && g_snip == .Off && !g_lock.on &&
	       g_carry.from == 0 && g_drag.window < 0 && g_leave.op == .None
}

// The words for the chooser. Who asks is the name that init has told, and not a title.
choice_ask :: proc "contextless" () {
	c := &g_choice
	asker := ""
	for &w in g_windows {
		if w.shared != nil && w.id == c.asker {
			asker = ipc.name_text(&w.name)
		}
	}
	text_keep :: proc "contextless" (text: []u8) -> string { // it is one word of several, which end with a 0
		for &byte in text {
			byte = ' ' if byte < ' ' else byte
		}
		return string(text)
	}
	ipc.run_add("choose")
	ipc.run_add("save" if c.wish.kind == .Save else "many" if c.wish.kind == .Open_Many else "folder" if c.wish.kind == .Folder else "open")
	if c.wish.writes {
		ipc.run_add("writes")
	}
	ipc.run_add("for=", asker)
	ipc.run_add("endings=", text_keep(c.wish.endings[:min(c.wish.endings_count, len(c.wish.endings))]))
	ipc.run_add("name=", text_keep(c.wish.name[:min(c.wish.name_count, len(c.wish.name))]))
}

// The chooser is there. False if it comes too late, as the user has gone on to something else.
chooser_take :: proc "contextless" (w: ^Window) -> bool {
	c := &g_choice
	if c.step != .Asked || !choice_is_above(c.asker) {
		choice_end(0)
		return false
	}
	c.step, c.chooser = .Open, w.id
	return true
}

// init has answered. It tells of the window before that, so the chooser is there now or never comes.
chooser_know :: proc "contextless" () {
	messages_read()
	g_choice.coming = false
	if g_choice.step == .Asked {
		choice_end(0)
	}
}

is_chooser :: proc "contextless" (w: ^Window) -> bool {
	return ipc.name_text(&w.name) == ipc.app_names[.Chooser]
}

// Ends it when one of the two windows is gone.
choice_follow :: proc "contextless" () {
	c := &g_choice
	if c.step == .None {
		return
	}
	asks := false
	for w in g_windows {
		asks ||= w.shared != nil && w.id == c.asker
	}
	if !asks || c.step == .Open && (g_overlay < 0 || g_windows[g_overlay].id != c.chooser) {
		choice_end(0)
	}
}

// Tells the program how many files it got, and closes the chooser.
choice_end :: proc "contextless" (count: u32) {
	c := &g_choice
	if c.step == .None {
		return
	}
	for &w in g_windows {
		if w.shared != nil && w.id == c.asker {
			w.touched = false // what the user did since was for the chooser
			choice_send(&w, c.number, count)
		}
	}
	if g_overlay >= 0 && c.chooser != 0 && g_windows[g_overlay].id == c.chooser {
		send(g_overlay, {kind = .Close})
	}
	c.step, c.asker, c.chooser = .None, 0, 0
}