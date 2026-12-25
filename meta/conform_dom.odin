package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

/*
Has web-platform-tests judge the scripts of a page: lib:dom, with lib:js in it. These are the files that judge themselves
with testharness.js. Each has many tests, and those are what is counted; meta/conform_web/scripts.txt has how many were right
the last time. All else is as in conform_web.odin.
*/

DOM_RESULTS :: "meta/conform_web/scripts.txt"

Dom_File :: struct {
	name, note:   string,
	right, whole: int,
	status:       Wpt_Status,
}

conform_dom :: proc(args: []string) {
	suite, part := WPT_SUITE, ""
	updates, tells := false, false
	o := Build_Options{jobs = WPT_JOBS}
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--suite" && value != "": suite = value
		case arg == "--update":                updates = true
		case arg == "--failures":              tells = true
		case strings.has_prefix(arg, "-j"):    o.jobs = jobs_read(arg[2:])
		case strings.has_prefix(arg, "-") || part != "":
			fail("unknown option '%s'\n%s", arg, USAGE)
		case:
			part, _ = strings.replace_all(arg, "\\", "/")
		}
	}
	if updates && part != "" {
		fail("--update writes the results of all tests, so it takes no part of a path")
	}
	wpt_suite_check(suite, WPT_SCRIPTED)
	wpt_build()
	os.make_directory_all(WPT_FOLDER)
	files := wpt_files(suite, part, WPT_SCRIPTED, {".html", ".htm", ".window.js", ".any.js"})
	if len(files) == 0 {
		fail("no file of the tests has '%s' in its path", part)
	}
	began := time.tick_now()
	results := make([dynamic]Dom_File)
	for r in wpt_run(suite, files, min(o.jobs, len(files)), "--scripts") {
		f := Dom_File{name = r.name, status = r.status, note = r.note}
		if r.status == .Pass || r.status == .Fail {
			right, _, rest := strings.partition(r.note, " ")
			whole, _, note := strings.partition(rest, " ")
			f.right, _ = strconv.parse_int(right)
			f.whole, _ = strconv.parse_int(whole)
			f.note = note // all that failed, of which only the first is told if there are several files
			if len(files) == 1 && tells {
				for one in strings.split(note, "\x01") {
					fmt.printfln("  %s", one)
				}
			}
			f.note, _, _ = strings.partition(note, "\x01")
		}
		append(&results, f)
	}
	dom_table(results[:])
	fmt.printfln("Took %.1f s", time.duration_seconds(time.tick_since(began)))
	bad := 0
	for f in results {
		if f.status == .Crash || f.status == .Hang {
			if bad == 0 {
				fmt.println("\nMistakes that a page could use:")
			}
			bad += 1
			fmt.printfln("  %v %s: %s", f.status, f.name, f.note)
		} else if tells && f.status == .Fail {
			fmt.printfln("  %d of %d %s: %s", f.right, f.whole, f.name, f.note)
		}
	}
	if updates {
		dom_results_write(results[:])
		fmt.printfln("Wrote %s", DOM_RESULTS)
		return
	}
	worse := dom_compare(results[:])
	if worse > 0 {
		fail("%d files are worse than in %s", worse, DOM_RESULTS)
	}
}

Dom_Counts :: struct {
	files, whole_files, right, whole, silent, skipped: int, // silent: a file that never came to a result
}

dom_table :: proc(results: []Dom_File) {
	folders: map[string]Dom_Counts
	reasons: map[string]int
	all, others: Dom_Counts
	count :: proc(c: ^Dom_Counts, f: Dom_File) {
		if f.status == .Skip {
			c.skipped += 1
			return
		}
		c.files += 1
		c.whole_files += int(f.status == .Pass)
		c.right += f.right
		c.whole += f.whole
		c.silent += int(f.whole == 0)
	}
	for f in results {
		parts := strings.split(f.name, "/")
		group := strings.join(parts[:min(2, len(parts) - 1)], "/")
		counts := folders[group]
		count(&counts, f)
		count(&all, f)
		if group != "html/dom" {
			count(&others, f)
		}
		folders[group] = counts
		if f.status == .Skip {
			reasons[f.note] += 1
		}
	}
	fmt.printfln("%-24s %7s %7s %6s  %6s %6s %6s  %6s %5s", "", "tests", "right", "", "files", "whole", "", "silent", "skip")
	line :: proc(name: string, c: Dom_Counts) {
		fmt.printfln("%-24s %7d %7d %5.1f%%  %6d %6d %5.1f%%  %6d %5d", name, c.whole, c.right, wpt_percent(c.right, c.whole), c.files, c.whole_files,
			wpt_percent(c.whole_files, c.files), c.silent, c.skipped)
	}
	names, _ := slice.map_keys(folders)
	slice.sort(names)
	for name in names {
		line(name, folders[name])
	}
	line("all", all)
	line("all but html/dom", others) // which has five times as many as the rest, made by a loop over all attributes
	texts, _ := slice.map_keys(reasons)
	slice.sort(texts)
	for text in texts {
		fmt.printfln("  left out: %5d %s", reasons[text], text)
	}
}

// All files, as also one that is all right can lose a test
dom_results_write :: proc(results: []Dom_File) {
	b := strings.builder_make()
	fmt.sbprintf(&b, "# How many tests in each file of web-platform-tests are right, written by `odin run meta -- conform dom --update`\ncommit %s\n", WPT_COMMIT)
	folder := ""
	for f in results {
		if f.status == .Skip {
			continue
		}
		at := strings.last_index_byte(f.name, '/')
		if f.name[:at] != folder {
			folder = f.name[:at]
			fmt.sbprintf(&b, "\n%s/\n", folder)
		}
		fmt.sbprintf(&b, "%s%d/%d %s\n", "" if f.status == .Pass || f.status == .Fail else fmt.tprintf("%s ", wpt_word(f.status)), f.right, f.whole, f.name[at + 1:])
	}
	write_file(DOM_RESULTS, b.buf[:])
}

// Says which files have fewer tests that are right, and counts them.
dom_compare :: proc(results: []Dom_File) -> (worse: int) {
	before: map[string]int
	folder := ""
	text := string(read_file(DOM_RESULTS)) if os.exists(DOM_RESULTS) else ""
	for line in strings.split_lines_iterator(&text) {
		line := line
		if strings.has_suffix(line, "/") {
			folder = line
			continue
		}
		for word in ([]string{"crash ", "hang "}) {
			line = strings.trim_prefix(line, word)
		}
		counts, _, name := strings.partition(line, " ")
		right, _, _ := strings.partition(counts, "/")
		if folder != "" && name != "" {
			before[fmt.tprintf("%s%s", folder, name)], _ = strconv.parse_int(right)
		}
	}
	better := 0
	for f in results {
		was, is_known := before[f.name]
		is_bad := f.status == .Crash || f.status == .Hang
		switch {
		case f.right < was || is_bad:
			if worse == 0 {
				fmt.println("\nWorse than before:")
			}
			worse += 1
			fmt.printfln("  %d of %d, was %d: %s %s", f.right, f.whole, was, f.name, f.note)
		case f.right > was || !is_known && f.status != .Skip:
			better += 1
		}
	}
	if better > 0 {
		fmt.printfln("%d files are better than before; --update writes that down", better)
	}
	return
}