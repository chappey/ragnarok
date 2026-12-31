#+vet !unused-procedures
package app

import "lib:ipc"

/*
Files that the user is asked for. The program says what it wants when a key or a button tells it to, and goes on. The
user looks for the file in a window of the system, and then a Chosen event comes:

	case keys.CONTROL | 'o': app.choose_open(".txt .md")
	...
	case .Chosen:
		if file, ok := app.chosen_take(); ok {
			...
			ipc.files_leave(&file.files) // once it is not needed any more
		}

What comes is the one file and nothing beside it: its path in the connection is "", and `root` says where it is, for the
title. To save, it need not be there yet. A folder of choose_folder has more in it, and its paths go on from there.

Without an answer from the user, or if the program asks at another moment, the event comes as well, and there is nothing to
take. There is one wish at a time: until its event has come, all others return false and change nothing. So what a program
notes about its wish, it notes only if that was taken. docs/program.md 4.6, Security 3.32
*/
// [doc:program#4] [doc:security#3]

g_chosen: [ipc.DROPS_MOST]Folder
g_chosen_count: int
g_choosing: ipc.Choice_Kind // what the program asked for last, and so what a Chosen is about
@(private)
g_choice_is_out: bool // the Chosen for it has not come yet
@(private)
g_choice_number: i16

// Asks for a file to read, with `writes` to change it as well, and with `many` for up to 8 of them.
choose_open :: proc "contextless" (endings := "", writes := false, many := false) -> bool {
	return choice_begin(.Open_Many if many else .Open, endings, "", writes)
}

// Asks where to save. If the user takes a file that is there, they know, so just write it. A name without any of the
// endings gets the first one.
choose_save :: proc "contextless" (name := "", endings := "") -> bool {
	return choice_begin(.Save, endings, name, false)
}

// Asks for a folder, with all that is below it, now or later. It comes as a file does, and what is in it has a path from
// there. With `writes` it can be changed, unless its volume can only be read, which `files.writable` says.
choose_folder :: proc "contextless" (writes := false) -> bool {
	return choice_begin(.Folder, "", "", writes)
}

// Whether the user is still to choose what was asked for, so that nothing else can be.
is_choosing :: proc "contextless" () -> bool {
	return g_choice_is_out
}

@(private = "file")
choice_begin :: proc "contextless" (kind: ipc.Choice_Kind, endings, name: string, writes: bool) -> bool {
	if g_choice_is_out {
		return false
	}
	chosen_forget()
	g_choosing, g_choice_is_out = kind, true
	g_choice_number += 1 // and round
	ipc.choice_ask(kind, g_choice_number, endings, name, writes)
	return true
}

// Whether a Chosen is for what was asked last. Others are answers that have come before, see ipc.choice_ask. `next` looks
// itself, and whoever takes events without it has to ask this about each Chosen, or nothing can be asked for any more.
chosen_counts :: proc "contextless" (e: ipc.Event) -> bool {
	messages_read() // it is there by now
	if !g_choice_is_out || e.x != g_choice_number {
		return false
	}
	g_choice_is_out = false
	return true
}

// The next file that was chosen, which is the caller's from then on.
chosen_take :: proc "contextless" () -> (file: Folder, ok: bool) {
	if g_chosen_count == 0 {
		return
	}
	file = g_chosen[0]
	g_chosen_count -= 1
	copy(g_chosen[:], g_chosen[1:])
	return file, true
}

// Lets what was chosen count as dropped, for programs that take both alike. False if there is nothing.
chosen_drop :: proc "contextless" () -> bool {
	if g_chosen_count == 0 {
		return false
	}
	dropped_forget()
	g_dropped_count = copy(g_dropped[:], g_chosen[:g_chosen_count])
	g_chosen_count = 0
	return true
}

// Gives back what was not taken.
chosen_forget :: proc "contextless" () {
	for &f in g_chosen[:g_chosen_count] {
		ipc.files_leave(&f)
	}
	g_chosen_count = 0
}