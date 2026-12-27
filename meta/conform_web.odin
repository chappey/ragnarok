package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

/*
Has web-platform-tests judge the pages that lib:html, lib:css, lib:layout and lib:page make. The tests are not ours and not in
the repository; meta/conform_web runs them, and meta/conform_web/results.txt has what came out the last time. The files
are strange on purpose, so programs of their own read them: one can end, or never end, and only that test has failed.
*/

WPT_SUITE   :: "../../thirdparty/wpt" // beside the repository, if --suite does not say
WPT_COMMIT  :: "2d7e1d078dab95c452c049b9b2277480fc099c6c" // of December 2026
WPT_RESULTS :: "meta/conform_web/results.txt"
WPT_FOLDER  :: "build/conform-web"
WPT_PROGRAM :: CACHE_DIR + "/conform-web.exe"
WPT_LIMIT   :: 10 * time.Second // our choice: a page takes some milliseconds
WPT_JOBS    :: 4 // our choice: the computer is still there for other things

// What is tested, and what these need beside them
@(rodata)
WPT_TESTED := []string{"css/CSS2", "css/css-flexbox", "css/css-grid", "css/css-shadow", "html/syntax/parsing"}
// The same for `conform dom` (meta/conform_dom.odin)
@(rodata)
WPT_SCRIPTED := []string{
	"IndexedDB", "css/cssom", "custom-elements", "dom", "domparsing", "html/dom", "html/semantics/scripting-1/the-template-element", "html/webappapis/microtask-queuing",
	"html/webappapis/timers", "shadow-dom", "streams", "WebCryptoAPI/derive_bits_keys", "WebCryptoAPI/digest", "WebCryptoAPI/encrypt_decrypt",
	"WebCryptoAPI/generateKey", "WebCryptoAPI/import_export", "WebCryptoAPI/sign_verify", "web-animations/interfaces", "web-animations/timing-model",
}
WPT_NEEDED :: "IndexedDB css/CSS2 css/css-flexbox css/css-grid css/css-shadow css/cssom css/reference css/support common fonts html/syntax/parsing resources custom-elements dom domparsing " +
	"html/dom/elements/global-attributes html/resources html/semantics/scripting-1/the-template-element html/webappapis/microtask-queuing html/webappapis/timers shadow-dom streams web-animations WebCryptoAPI"

Wpt_Status :: enum {
	None, // no test
	Pass,
	Fail,
	Blank, // nothing is on the page, nor on its reference, so it says nothing
	Crash,
	Hang,
	Skip,
}

Wpt_Result :: struct {
	name, note: string,
	status:     Wpt_Status,
}

Wpt_Worker :: struct {
	list:     string, // the file with the names of its files
	out, err: string, // the files with what it said
	mode:     string, // an option for the program, or ""
	process:  os.Process,
	runs:     bool,
	size:     i64, // of `out`
	since:    time.Tick, // when that was seen first
}

conform_web :: proc(args: []string) {
	suite, part := WPT_SUITE, ""
	updates, shows, tells := false, false, false
	o := Build_Options{jobs = WPT_JOBS}
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--suite" && value != "": suite = value
		case arg == "--update":                updates = true
		case arg == "--show":                  shows = true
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
	wpt_suite_check(suite, WPT_TESTED)
	wpt_build()
	os.make_directory_all(WPT_FOLDER)
	files := wpt_files(suite, part, WPT_TESTED, {".html", ".htm", ".xht", ".xhtml", ".dat"})
	if len(files) == 0 {
		fail("no file of the tests has '%s' in its path", part)
	}
	if shows {
		if len(files) > 1 {
			fail("--show draws one test, and %d files have '%s' in their path", len(files), part)
		}
		if !finish(start({program_path(WPT_PROGRAM), suite, "--show", files[0], WPT_FOLDER})) {
			fail("%s cannot be drawn", files[0])
		}
		fmt.printfln("Drawn into %s", WPT_FOLDER)
		return
	}

	began := time.tick_now()
	results := wpt_run(suite, files, min(o.jobs, len(files)))
	wpt_table(results)
	fmt.printfln("[%.1fs]", time.duration_seconds(time.tick_since(began)))
	bad := 0
	for r in results {
		if r.status == .Crash || r.status == .Hang {
			if bad == 0 {
				fmt.println("\nFailures:")
			}
			bad += 1
			fmt.printfln("  %v %s: %s", r.status, r.name, r.note)
		} else if tells && (r.status == .Fail || r.status == .Blank) {
			fmt.printfln("  %v %s: %s", r.status, r.name, r.note)
		}
	}
	if updates {
		wpt_results_write(results)
		fmt.printfln("Wrote %s", WPT_RESULTS)
		return
	}
	worse := wpt_compare(results)
	if worse > 0 {
		fail("%d regressions against %s", worse, WPT_RESULTS)
	}
}

wpt_suite_check :: proc(suite: string, folders: []string) {
	get := fmt.tprintf(`Get it once, some 80 MiB, with:
  git clone --filter=blob:none --no-checkout --depth 1 --sparse https://github.com/web-platform-tests/wpt %s
  cd %s
  git config core.autocrlf false
  git sparse-checkout set %s
  git fetch --filter=blob:none --depth 1 origin %s
  git checkout %s`, suite, suite, WPT_NEEDED, WPT_COMMIT, WPT_COMMIT)
	if !os.is_dir(suite) {
		fail("web-platform-tests are not in %s, and --suite=<folder> does not say where they are. %s", suite, get)
	}
	commit, ok := git("-C", suite, "rev-parse", "HEAD")
	if !ok {
		fail("%s is not a checkout of web-platform-tests. %s", suite, get)
	}
	if commit != WPT_COMMIT {
		fail("%s is at %s, and the results are for %s. %s", suite, commit, WPT_COMMIT, get)
	}
	for folder in folders {
		if !os.is_dir(fmt.tprintf("%s/%s", suite, folder)) {
			fail("%s has no %s. Get it with:\n  git -C %s sparse-checkout add %s", suite, folder, suite, WPT_NEEDED)
		}
	}
}

wpt_build :: proc() {
	s: Sources
	job := Job {
		name     = "conform-web",
		commands = one_command(concat(
			{"odin", "build", "meta/conform_web", "-out:" + WPT_PROGRAM, "-o:speed"},
			// What browse has for a page while a script waits, so that what does not fit there does not fit here
			{fmt.tprintf("-extra-linker-flags:/stack:%d", STACK_BROWSE - STACK_SCRIPT)} when ODIN_OS == .Windows else {},
			TEST_FLAGS,
		)),
		from     = package_files(&s, "meta/conform_web"),
		outputs  = slice.clone([]string{WPT_PROGRAM}),
	}
	targets_run(&s, {job}, {jobs = 1, profile = .Release}, time.tick_now())
}

// All files that can be tests, sorted
wpt_files :: proc(suite, part: string, folders, endings: []string) -> []string {
	files: [dynamic]string
	add :: proc(suite, folder, part: string, endings: []string, files: ^[dynamic]string) {
		found, err := os.read_all_directory_by_path(fmt.tprintf("%s/%s", suite, folder), context.allocator)
		if err != nil {
			fail("cannot read %s/%s: %v", suite, folder, err)
		}
		for file in found {
			path := fmt.tprintf("%s/%s", folder, file.name)
			if file.type == .Directory {
				switch file.name {
				case "support", "reference", "references", "tools": // what belongs to tests
				case: add(suite, path, part, endings, files)
				}
				continue
			}
			for ending in endings {
				if strings.has_suffix(path, ending) && strings.contains(path, part) {
					append(files, path)
				}
			}
		}
	}
	for folder in folders {
		add(suite, folder, part, endings, &files)
	}
	slice.sort(files[:])
	return files[:]
}

// Shares the files out to some programs, and starts one again behind the test that ended it.
wpt_run :: proc(suite: string, files: []string, count: int, mode := "") -> []Wpt_Result {
	workers := make([]Wpt_Worker, count)
	results: [dynamic]Wpt_Result
	for &w, i in workers {
		w.mode = mode
		w.list = fmt.tprintf("%s/list%d.txt", WPT_FOLDER, i)
		w.out, w.err = fmt.tprintf("%s/out%d.txt", WPT_FOLDER, i), fmt.tprintf("%s/err%d.txt", WPT_FOLDER, i)
		names := strings.builder_make()
		for at := i; at < len(files); at += count { // folders take different times
			fmt.sbprintln(&names, files[at])
		}
		write_file(w.list, names.buf[:])
		wpt_start(&w, suite, "")
	}
	for running := count; running > 0; {
		time.sleep(20 * time.Millisecond)
		for &w in workers {
			if !w.runs {
				continue
			}
			state, err := os.process_wait(w.process, 0)
			status := Wpt_Status.Crash
			if err == .Timeout {
				if info, stat_err := os.stat(w.out, context.allocator); stat_err == nil && info.size != w.size {
					w.size, w.since = info.size, time.tick_now()
				}
				if time.tick_since(w.since) < WPT_LIMIT {
					continue
				}
				_ = os.process_kill(w.process)
				_, _ = os.process_wait(w.process)
				status = .Hang
			}
			w.runs = false
			last := wpt_read(string(read_file(w.out)), &results)
			if status == .Crash && err == nil && state.exit_code == 0 {
				running -= 1
				continue
			}
			said := string(read_file(w.err))
			if last == "" {
				fail("%s ended with %d: %s", WPT_PROGRAM, state.exit_code, said)
			}
			note, _, _ := strings.partition(strings.trim_space(said), "\n")
			if note == "" {
				note = fmt.tprintf("exit code 0x%x", u32(state.exit_code)) if status == .Crash else "takes too long"
			}
			append(&results, Wpt_Result{last, strings.trim_space(note), status})
			wpt_start(&w, suite, last)
		}
	}
	slice.sort_by(results[:], proc(a, b: Wpt_Result) -> bool {return a.name < b.name})
	return results[:]
}

wpt_start :: proc(w: ^Wpt_Worker, suite, behind: string) {
	out, out_err := os.open(w.out, {.Write, .Create, .Trunc, .Inheritable})
	err, err_err := os.open(w.err, {.Write, .Create, .Trunc, .Inheritable})
	if out_err != nil || err_err != nil {
		fail("cannot write to %s", WPT_FOLDER)
	}
	defer os.close(out)
	defer os.close(err)
	command := concat({program_path(WPT_PROGRAM), suite}, {w.mode} if w.mode != "" else {}, {w.list}, {behind} if behind != "" else {})
	start_err: os.Error
	if w.process, start_err = os.process_start({command = command, stdout = out, stderr = err}); start_err != nil {
		fail("cannot run %s: %v", WPT_PROGRAM, start_err)
	}
	w.runs, w.size, w.since = true, 0, time.tick_now()
}

// Takes the results out of what a program said, and returns the test that it was at, if it did not finish that.
wpt_read :: proc(said: string, results: ^[dynamic]Wpt_Result) -> (last: string) {
	said := said
	for line in strings.split_lines_iterator(&said) {
		if strings.has_prefix(line, "> ") {
			last = line[2:]
			continue
		}
		fields := strings.split_n(line, "\t", 3)
		if len(fields) < 3 || fields[1] != last {
			continue // only the end of a program that crashed
		}
		status := Wpt_Status.None
		for s in Wpt_Status {
			if fmt.tprint(s) == fields[0] {
				status = s
			}
		}
		if status != .None {
			append(results, Wpt_Result{last, fields[2], status})
		}
		last = ""
	}
	return
}

// -- What came out --

Wpt_Counts :: [Wpt_Status]int

wpt_table :: proc(results: []Wpt_Result) {
	folders: map[string]Wpt_Counts
	reasons: map[string]int
	all: Wpt_Counts
	for r in results {
		counts := folders[wpt_group(r.name)]
		counts[r.status] += 1
		all[r.status] += 1
		folders[wpt_group(r.name)] = counts
		if r.status == .Skip {
			reasons[r.note] += 1
		}
	}
	fmt.printfln("%-42s %6s %6s %6s  %6s %6s  %5s %5s %5s %5s", "", "run", "pass", "", "of all", "", "fail", "blank", "crash", "skip")
	line :: proc(name: string, c: Wpt_Counts) {
		run := c[.Pass] + c[.Fail] + c[.Blank] + c[.Crash] + c[.Hang]
		whole := run + c[.Skip]
		fmt.printfln("%-42s %6d %6d %5.1f%%  %6d %5.1f%%  %5d %5d %5d %5d", name, run, c[.Pass], wpt_percent(c[.Pass], run), whole,
			wpt_percent(c[.Pass], whole), c[.Fail], c[.Blank], c[.Crash] + c[.Hang], c[.Skip])
	}
	names, _ := slice.map_keys(folders)
	slice.sort(names)
	for name in names {
		line(name, folders[name])
	}
	line("all", all)
	texts, _ := slice.map_keys(reasons)
	slice.sort(texts)
	for text in texts {
		fmt.printfln("  skipped: %5d %s", reasons[text], text)
	}
}

wpt_percent :: proc(part, whole: int) -> f64 {
	return 100 * f64(part) / f64(max(whole, 1))
}

wpt_group :: proc(name: string) -> string {
	count := 0
	for c, i in name {
		if c == '/' {
			count += 1
			if count == 3 {
				return name[:i]
			}
		}
	}
	return name[:strings.last_index_byte(name, '/')]
}

/*
Only what does not pass is written, by folder, as that is the shorter list, and gets shorter with each thing that is made
right. So a test that is neither there nor passes is worse than before.
*/
wpt_results_write :: proc(results: []Wpt_Result) {
	b := strings.builder_make()
	all: Wpt_Counts
	for r in results {
		all[r.status] += 1
	}
	fmt.sbprintf(&b, "# What does not pass of web-platform-tests, written by `odin run meta -- conform web --update`\ncommit %s\n", WPT_COMMIT)
	for status in Wpt_Status.Pass ..= Wpt_Status.Skip {
		fmt.sbprintfln(&b, "%s %d", wpt_word(status), all[status])
	}
	folder := ""
	for r in results {
		if r.status == .Pass || r.status == .Skip {
			continue
		}
		at := strings.last_index_byte(r.name, '/')
		if r.name[:at] != folder {
			folder = r.name[:at]
			fmt.sbprintf(&b, "\n%s/\n", folder)
		}
		fmt.sbprintf(&b, "%s %s\n", wpt_word(r.status), r.name[at + 1:])
	}
	write_file(WPT_RESULTS, b.buf[:])
}

wpt_word :: proc(s: Wpt_Status) -> string {
	return strings.to_lower(fmt.tprint(s))
}

// Says which tests changed, and counts those that are worse: they passed, or did not crash.
wpt_compare :: proc(results: []Wpt_Result) -> (worse: int) {
	before: map[string]string
	folder := ""
	text := string(read_file(WPT_RESULTS))
	for line in strings.split_lines_iterator(&text) {
		if strings.has_suffix(line, "/") {
			folder = line
		} else if word, _, name := strings.partition(line, " "); folder != "" && name != "" {
			before[fmt.tprintf("%s%s", folder, name)] = word
		}
	}
	better := 0
	for r in results {
		was := before[r.name] or_else "pass"
		now := wpt_word(r.status)
		if r.status == .Skip || was == now {
			continue
		}
		if r.status == .Pass {
			better += 1
		} else if was == "pass" || r.status == .Crash || r.status == .Hang {
			if worse == 0 {
				fmt.println("\nRegressions:")
			}
			worse += 1
			fmt.printfln("  %s, was %s: %s %s", now, was, r.name, r.note)
		}
	}
	if better > 0 {
		fmt.printfln("%d tests pass that did not before; --update writes that down", better)
	}
	return
}
