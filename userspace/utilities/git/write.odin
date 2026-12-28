package git_tool

import "lib:fmt"
import "lib:git"
import "lib:ipc"
import "lib:system/settings"
import "lib:system/utility"

g_save: ipc.Save
g_adding: git.Adding

@(rodata)
g_writer := git.Writer{folder_make, write_begin, write_put, write_keep, write_forget}

init_put :: proc "contextless" () {
	g_store.host, g_store.writer = {find, load, list, take, give}, g_writer
	made, error := git.init(&g_store)
	check(error, ".git")
	put("Created an empty repository on branch main\n" if made else "This is already a repository. Nothing was changed\n")
}

add_put :: proc "contextless" () {
	g_store.writer = g_writer
	error := git.add(&g_adding, &g_store, g_paths[:g_path_count], ipc.now_unix())
	changes_check(error)
	for u in g_adding.status.untracked[:g_adding.status.untracked_count] {
		if u.is_folder {
			put("Skipped, because it is a separate repository: ")
			path_put("", u.path)
			put("\n")
		}
	}
}

unstage_put :: proc "contextless" () {
	g_store.writer = g_writer
	tree: git.Id
	head, error := git.revision_read(&g_store, "HEAD")
	if error != .Missing {
		check(error, "HEAD")
		tree, _, error = git.peel(&g_store, head, .Tree)
		check(error, "HEAD")
	}
	changes_check(git.unstage(&g_adding, &g_store, &g_tree_diff, &tree if head != {} else nil, g_paths[:g_path_count], ipc.now_unix()))
}

// Records the index. Who does it is only read from 1:/.gitconfig: a repository could say anything.
commit_make :: proc "contextless" () {
	text, message: [16 << 10]u8 // a line of words is shorter
	count, at := 0, 0
	for word in utility.option_next("m", &at) {
		count += copy(text[count:], "\n\n" if count > 0 else "")
		count += copy(text[count:], word.text)
	}
	c := git.Committing{time = ipc.now_unix(), message = git.message_clean(string(text[:count]), message[:])}
	if c.message == "" {
		utility.fail("the commit message is empty")
	}

	config: [16 << 10]u8
	who: [600]u8
	known := false
	if file := utility.g_looked[0]; file != nil && ipc.fs_call(file, .Open) == .None && file.channel.size <= u64(len(config)) {
		if bytes, error := ipc.fs_read(file, 0, len(config)); error == .None {
			c.who, known = git.person_write(string(config[:copy(config[:], bytes)]), who[:])
		}
	}
	if !known {
		utility.fail("no author is set. Add this to 1:/.gitconfig:\n\n[user]\n\tname = Your Name\n\temail = you@example.com")
	}
	if file := utility.g_looked[1]; file != nil {
		if s, error := settings.load(file); error == .None {
			c.offset_min = settings.offset_at(&s, c.time)
		}
	}

	g_store.writer = g_writer
	error := git.commit(&g_store, &c)
	if error == .Nothing {
		utility.fail("nothing to commit. Use git add for changed files first")
	}
	if error == .Unfinished {
		utility.fail(git.error_text(error), ". Finish it with another git")
	}
	check(error, c.path if c.path != "" else c.branch if c.branch != "" else "HEAD")
	put("[")
	text_put(name_short(c.branch))
	put(" ")
	short_put(c.id)
	put("] ")
	subject_put(c.message)
	put("\nby ")
	text_put(c.who)
	put("\n")
}

changes_check :: proc "contextless" (error: git.Error) {
	a := &g_adding
	about := a.path if a.path != "" else "the index"
	#partial switch error {
	case .None:
	case .Too_Large:
		if a.size == 0 {
			break
		}
		size, most: [32]u8
		buffer: [512]u8
		utility.fail(git.text_clean(about, buffer[:]), " has ", fmt.size_text(size[:], a.size), ", and one file can have ", fmt.size_text(most[:], git.OBJECT_BYTES_MOST), " here. Nothing was changed")
	case .Refused:
		if a.why != "" {
			buffer: [512]u8
			utility.fail(git.text_clean(about, buffer[:]), ": ", a.why, ". Nothing was changed")
		}
	case .Locked:
		utility.fail("the index is locked by another git, or one that was interrupted. If none is running, remove ", git.INDEX_LOCK)
	}
	check(error, about)
}

// -- Files, for lib:git --

write_error :: proc "contextless" (error: ipc.Fs_Error) -> git.Error {
	#partial switch error {
	case .None:      return .None
	case .Not_Found: return .Missing
	case .Refused:   return .Refused
	case .Busy:      return .Busy
	case .Full:      return .Full
	}
	return .Disk
}

folder_make :: proc "contextless" (path: string) -> git.Error {
	g_open_count = -1
	error := ipc.fs_call(g_near, .Make_Directory, path)
	return .None if error == .Exists else write_error(error)
}

write_begin :: proc "contextless" (path: string) -> git.Error {
	g_open_count = -1
	return write_error(ipc.save_begin(&g_save, g_near, path))
}

write_put :: proc "contextless" (bytes: []u8) -> git.Error {
	ipc.save_put(&g_save, bytes)
	return write_error(g_save.error)
}

write_keep :: proc "contextless" () -> git.Error {
	g_open_count = -1 // it can have been that file
	return write_error(ipc.save_keep(&g_save))
}

write_forget :: proc "contextless" () {
	ipc.save_forget(&g_save)
}
