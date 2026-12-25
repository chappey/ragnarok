/*
Runs web-platform-tests against lib:html and lib:page, for `odin run meta -- conform web` (meta/conform_web.odin), which
gives it the names of files, and starts it again behind the one that ended it. The files are data that nobody here has
read: all of them are only parsed, and none is opened outside of the suite.
*/
package conform_web

import "core:fmt"
import "core:os"
import "core:strings"

Status :: enum {
	None, // no test: a reference, or a page that only a person can judge
	Pass,
	Fail,
	Blank, // both pages are of one color, so they say nothing
	Skip, // for the reason in the note
}

Outcome :: struct {
	status: Status,
	note:   string,
}

g_root: string // of the suite

/*
conform-web <suite> <list> [<name>]   Tests each file that the list names in a line, or only what is behind that test.
                                      Puts out `> name` before each, and `status<tab>name<tab>note` behind it.
conform-web <suite> --scripts <list> [<name>]
                                      The same for files that judge themselves, with testharness.js. The note begins with
                                      how many of their tests are right, and of how many.
conform-web <suite> --show <name> <folder>
                                      Draws a reftest into PNG files.
*/
main :: proc() {
	if len(os.args) < 3 {
		fmt.eprintln("This is for `odin run meta -- conform web`")
		os.exit(2)
	}
	g_root, g_context = os.args[1], context
	g_pictures = make(map[string]Picture) // from here, as lib:page asks for them with an allocator that forgets
	if os.args[2] == "--show" {
		show(os.args[3], os.args[4])
		return
	}
	args := os.args[2:]
	has_scripts := args[0] == "--scripts"
	if has_scripts {
		args = args[1:]
	}
	list, err := os.read_entire_file(args[0], context.allocator)
	if err != nil {
		fmt.eprintln("cannot read", args[0])
		os.exit(2)
	}
	behind := args[1] if len(args) > 1 else ""
	behind_file, _, _ := strings.partition(behind, "#")
	text := string(list)
	for name in strings.split_lines_iterator(&text) {
		if name == "" || behind != "" && name != behind_file {
			continue
		}
		if strings.has_suffix(name, ".dat") {
			trees_test(name, behind)
		} else if behind == "" {
			begin(name)
			end(name, script_test(name) if has_scripts else page_test(name))
		}
		behind = ""
		free_all(context.temp_allocator)
	}
}

// Written at once, so that it is there if this is the last test.
begin :: proc(name: string) {
	fmt.fprintf(os.stdout, "> %s\n", name)
}

end :: proc(name: string, o: Outcome) {
	fmt.fprintf(os.stdout, "%v\t%s\t%s\n", o.status, name, o.note)
}

// A file of the suite, by its path from there, which begins without a slash.
file_read :: proc(path: string, allocator := context.temp_allocator) -> (data: []u8, ok: bool) {
	if path == "" || strings.contains(path, "..") || strings.contains_any(path, "\\:") || path[0] == '/' {
		return
	}
	err: os.Error
	data, err = os.read_entire_file(fmt.tprintf("%s/%s", g_root, path), allocator)
	return data, err == nil
}
