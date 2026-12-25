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
title. To save, it need not be there yet. Without an answer from the user, or if the program asks at another moment, the
event comes as well, and there is nothing to take. docs/program.md 4.6, Security 3.32
*/

g_chosen: [ipc.DROPS_MOST]Folder
g_chosen_count: int
g_choosing: ipc.Choice_Kind // what the program asked for last, and so what a Chosen is about

// Asks for a file to read, with `writes` to change it as well, and with `many` for up to 8 of them.
choose_open :: proc "contextless" (endings := "", writes := false, many := false) {
	chosen_forget()
	g_choosing = .Open_Many if many else .Open
	ipc.choice_ask(g_choosing, endings, writes = writes)
}

// Asks where to save. If the user takes a file that is there, they know, so just write it. A name without any of the
// endings gets the first one.
choose_save :: proc "contextless" (name := "", endings := "") {
	chosen_forget()
	g_choosing = .Save
	ipc.choice_ask(.Save, endings, name)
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