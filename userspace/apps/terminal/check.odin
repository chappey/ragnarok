package terminal

import "lib:ipc"

// `check` has the service of a volume look over all of it, and tells what it found. `repair` also says what can be done
// about it, and does that if it is told to. [doc:services/03-file-systems#3] (3.11, 3.12)

CHECK_TRIES :: 5 // our choice: how often it begins again if somebody writes there meanwhile
CHECK_BUSY_US :: 5_000_000 // our choice: how long it waits for a file that is being written there
CHECK_TOLD_US :: 2_000_000 // our choice: between two lines that say how far it is

command_check :: proc "contextless" (args: []string) {
	volume_look(args[0] if len(args) > 0 else "/", .Check)
}

command_repair :: proc "contextless" (args: []string) {
	how, path := Look.Plan, ""
	for arg in args {
		if arg == "--yes" {
			how = .Repair
		} else {
			path = arg
		}
	}
	volume_look(path, how)
}

Look :: enum {
	Check,
	Plan, // the same, and say what a repair would do
	Repair,
}

volume_look :: proc "contextless" (path: string, how: Look) {
	@(static) top: Path
	if !path_find(&top, path) {
		return
	}
	if top.count > 0 {
		error_write("Only a whole volume can be checked, such as 1:/\n")
		return
	}
	f, _ := files_of(&top)
	if f == nil {
		return
	}
	began := ipc.now_us()
	told := began
	for tries := 1; !line_over(); {
		r: ^ipc.Fs_Check
		error: ipc.Fs_Error
		if how == .Repair {
			r, error = ipc.fs_repair(f)
		} else {
			r, error = ipc.fs_check(f)
		}
		switch {
		case error == .Refused:
			error_write("Only an exFAT volume can be checked, and only by who has all of it" if how != .Repair else "Nothing can be written to that volume, or not to all of it", "\n")
			return
		case error == .Busy && ipc.now_us() < began + CHECK_BUSY_US:
			wait(ipc.now_us() + 100_000)
		case error != .None:
			check_status(error)
			return
		case r.state == .Changed:
			if tries += 1; tries > CHECK_TRIES {
				error_write("Something writes to this volume all the time, so nothing is known\n")
				return
			}
		case r.state != .Going:
			check_tell(r, top.volume, how)
			return
		case !g_headless && ipc.now_us() > told + CHECK_TOLD_US:
			told = ipc.now_us()
			out_u64(r.done * 100 / max(r.all, 1), 5)
			out_puts(" % looked at\n")
			wait(told + 1) // shows that
		}
	}
	ipc.fs_check(f, stop = true)
}

check_tell :: proc "contextless" (r: ^ipc.Fs_Check, volume: u32, how: Look) {
	r := r^ // whatever is written goes on using the connection
	for &p in r.removed[:min(r.removed_count, len(r.removed))] {
		out_puts("Took away ")
		place_tell(&p, 1, volume)
		out_puts(", which was the same file as ")
		place_tell(&p, 0, volume)
		out_putc('\n')
	}
	if r.made > 0 {
		out_puts("Put lost clusters into files: ")
		out_u64(u64(r.made))
		out_puts(" in ")
		found_tell(volume)
		out_u64(u64(r.made_in))
		out_putc('\n')
	}
	if r.is_cleared {
		out_puts("Took away the mark that a change was cut short\n")
	}
	out_u64(u64(volume))
	out_puts(":/ has ")
	out_u64(r.files)
	out_puts(" file" if r.files == 1 else " files", " and ")
	out_u64(r.folders)
	out_puts(" folder\n" if r.folders == 1 else " folders\n")
	if r.is_marked {
		out_puts("A change to it did not come to its end, as when the power goes\n")
	}
	clusters_tell("Marked as bad, and not used", r.bad, r.unit)
	if r.tails > 0 {
		out_puts("Files whose chain goes on behind their end, which harms nothing: ")
		out_u64(r.tails)
		out_putc('\n')
	}
	if r.state == .Sound {
		out_puts("All of it is as it should be\n")
		plan_tell(&r, volume, how)
		return
	}
	if r.state == .Lost {
		clusters_tell("Taken, but part of nothing", r.lost, r.unit)
		error_write("All files are whole, but that room is lost\n")
		plan_tell(&r, volume, how)
		return
	}
	if r.pairs > 0 {
		error_write("A file has two names, as when the power goes while it is moved. Remove neither before a repair\n")
	} else {
		error_write("It is damaged. Copy what matters to another volume, and write nothing to this one\n")
	}
	for &p in r.places[:min(int(r.place_count), len(r.places))] {
		@(static, rodata) texts := [ipc.Fs_Place_Kind]string {
			.Entry  = "a folder with an entry that makes no sense",
			.Chain  = "not all of its contents can be found",
			.Deep   = "too far down to look into",
			.Free   = "its contents are marked as free, so a new file can take their place",
			.Shared = "has the same contents as",
			.Twice  = "is the same file as",
		}
		if p.kind > max(ipc.Fs_Place_Kind) {
			continue
		}
		out_puts("  ")
		place_tell(&p, 0, volume)
		out_puts(": ", texts[p.kind])
		if p.kind == .Shared || p.kind == .Twice {
			out_putc(' ')
			place_tell(&p, 1, volume)
		}
		out_putc('\n')
	}
	if r.place_count == len(r.places) {
		out_puts("  and maybe more\n")
	}
	clusters_tell("Marked as free, but in use", r.free, r.unit)
	clusters_tell("Part of more than one", r.shared, r.unit)
	clusters_tell("Taken, but found nowhere", r.lost, r.unit)
	plan_tell(&r, volume, how)
}

// What a repair would do, or why it did not.
plan_tell :: proc "contextless" (r: ^ipc.Fs_Check, volume: u32, how: Look) {
	if how == .Check {
		return
	}
	if r.state == .Lost && r.problem != .None {
		@(static, rodata) texts := [ipc.Fs_Problem]string {
			.None      = "",
			.No_Room   = "there is no room for a folder with them",
			.Too_Many  = "they would be too many files, or there are too many folders of found ones",
			.No_Memory = "there is not enough memory",
		}
		error_write("The lost clusters stay as they are: ", texts[r.problem] if r.problem <= max(ipc.Fs_Problem) else "", "\n")
		return
	}
	if r.state == .Damaged && r.pairs == 0 {
		error_write("Nothing of that can be put right without a risk for the files\n")
		return
	}
	if how == .Repair {
		return
	}
	if r.state == .Sound && !r.is_marked && r.tails == 0 {
		return
	}
	out_puts("A repair would, one after another:\n")
	for &p in r.places[:min(r.pairs, r.place_count, len(r.places))] {
		out_puts("  take away the name ")
		place_tell(&p, 1, volume)
		out_puts(", and leave ")
		place_tell(&p, 0, volume)
		out_putc('\n')
	}
	if r.tails > 0 {
		out_puts("  end those chains where their files end\n")
	}
	if r.state == .Lost {
		out_puts("  put the lost clusters into files: ")
		out_u64(u64(r.pieces))
		out_puts(" in a new folder ")
		found_tell(volume)
		out_puts("<number>\n")
	}
	out_puts("  look over all again, and take away the mark if nothing is wrong then\n")
	out_puts("It frees nothing, and nobody else can write there meanwhile. To do it: repair --yes ")
	out_u64(u64(volume))
	out_puts(":/\n")
}

found_tell :: proc "contextless" (volume: u32) {
	out_u64(u64(volume))
	out_puts(":/found-")
}

clusters_tell :: proc "contextless" (title: string, count, unit: u64) {
	if count > 0 {
		out_puts(title, ": ")
		out_u64(count)
		out_puts(" cluster, " if count == 1 else " clusters, ")
		out_u64((count * unit + 1023) / 1024)
		out_puts(" KiB\n")
	}
}

place_tell :: proc "contextless" (p: ^ipc.Fs_Place, which: int, volume: u32) {
	path := p.path[which][:min(p.count[which], ipc.CHECK_PATH_BYTES)]
	if len(path) == 0 || path[0] != '(' {
		out_u64(u64(volume))
		out_puts(":/")
	}
	out_text(path)
}