package meta

import "core:bufio"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

/*
Runs test262, the tests of ECMAScript, in lib:js, and says what got worse since the last time. The suite is not in the
repository, and nothing here downloads it. The tests themselves run in meta/conform_js, a program that links lib:js: a few of
those get one path after the other, and one that crashes or hangs is replaced.

This file is not conform_js.odin, as the compiler takes _js at the end for a target and leaves the file out.
*/

@(private="file")
SUITE    :: "../../thirdparty/test262"
@(private="file")
BASELINE :: "meta/conform_js/baseline.txt"
@(private="file")
WORKER   :: "build/conform-js.exe"
@(private="file")
RESULTS  :: "build/conform-js.txt"

@(private="file")
WORKERS :: 4 // our choice: leaves most computers something for other work
@(private="file")
LIMIT   :: 10 * time.Second // for a file. Most endless loops end before that, for lack of fuel

@(private="file")
Outcome :: enum u8 {
	Pass,
	Fail,
	Timeout,
	Crash,
	Skip,
}

@(private="file", rodata)
OUTCOME_NAMES := [Outcome]string {
	.Pass    = "pass",
	.Fail    = "fail",
	.Timeout = "timeout",
	.Crash   = "crash",
	.Skip    = "skip",
}

@(private="file")
Result :: struct {
	outcome: Outcome,
	detail:  string, // the mode and what went wrong, or the features that are missing
}

@(private="file")
Run :: struct {
	suite:       string,
	paths:       []string,
	results:     []Result,
	next:        int, // atomic: the first path that nobody has taken
	done:        int, // atomic
	start_mutex: sync.Mutex, // see worker_start
}

@(private="file")
Worker :: struct {
	run:     ^Run,
	thread:  ^thread.Thread,
	process: os.Process,
	runs:    bool,
	input:   ^os.File, // of the process
	output:  ^os.File,
	reader:  bufio.Reader,

	mutex:   sync.Mutex, // for what follows, which the watchdog looks at
	busy:    bool, // with a test, so the process can be killed
	killed:  bool,
	began:   time.Tick,
}

conform_js :: proc(args: []string) {
	workers, suite, filter, rewrite := WORKERS, SUITE, "", false
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--jobs":                     workers = jobs_read(value)
		case strings.has_prefix(arg, "-j"):        workers = jobs_read(strings.trim_prefix(arg[2:], "="))
		case name == "--suite" && value != "":     suite = value
		case arg == "--update":                    rewrite = true
		case strings.has_prefix(arg, "-"):         fail("unknown option '%s'\n%s", arg, USAGE)
		case filter == "":
			filter, _ = strings.replace_all(arg, "\\", "/")
			filter = strings.trim_prefix(filter, "test/")
		case:                                      fail("conform js takes one part of a path")
		}
	}
	commit, has_commit := suite_commit(suite)
	pinned := baseline_commit()
	if !has_commit {
		fail(
			"test262 is not in %s. To get it, or give its folder with --suite=<folder>:\n  git clone --config core.autocrlf=false https://github.com/tc39/test262 %s\n  git -C %s checkout %s",
			suite, suite, suite, pinned if pinned != "" else "main",
		)
	}
	if commit != pinned && !(rewrite && filter == "") {
		if pinned == "" {
			fail("there is no %s; 'conform js --update' makes it", BASELINE)
		}
		fail(
			"%s is at commit %s, but the baseline is for another one. To get that:\n  git -C %s fetch origin %s\n  git -C %s checkout %s",
			suite, commit, suite, pinned, suite, pinned,
		)
	}

	began := time.tick_now()
	s: Sources
	job := Job {
		name     = "conform-js",
		commands = one_command(concat({"odin", "build", "meta/conform_js", "-out:" + WORKER, "-o:speed"}, TEST_FLAGS)),
		from     = package_files(&s, "meta/conform_js"),
		outputs  = slice.clone([]string{WORKER}),
	}
	o, _ := build_options_take(nil)
	targets_run(&s, {job}, o, began)

	all: [dynamic]string
	tests_find(fmt.tprintf("%s/test", suite), "", &all)
	slice.sort(all[:])
	before := baseline_read(all[:]) if commit == pinned else make([]bool, len(all))

	chosen: [dynamic]int
	paths: [dynamic]string
	for path, i in all {
		if strings.contains(path, filter) {
			append(&chosen, i)
			append(&paths, path)
		}
	}
	if len(paths) == 0 {
		fail("no test has '%s' in its path", filter)
	}

	began = time.tick_now()
	run := Run{suite = suite, paths = paths[:], results = make([]Result, len(paths))}
	tests_run(&run, min(workers, len(paths)))
	seconds := time.duration_seconds(time.tick_since(began))

	now := slice.clone(before)
	worse: [dynamic]int
	better := 0
	for i, at in chosen {
		now[i] = run.results[at].outcome == .Pass
		if before[i] && !now[i] {
			append(&worse, at)
		}
		better += int(now[i] && !before[i])
	}
	report(&run, seconds)
	if rewrite {
		write_file(BASELINE, transmute([]u8)baseline_text(commit, all[:], now))
		fmt.printfln("%s: %d files more pass, %d fewer", BASELINE, better, len(worse))
		return
	}
	if better > 0 {
		fmt.printfln("%d files pass that did not before; --update keeps that", better)
	}
	if len(worse) > 0 {
		fmt.printfln("Passed before:")
		for at in worse {
			fmt.printfln("  %s", result_text(&run, at))
		}
		fail("%d %s worse", len(worse), "file got" if len(worse) == 1 else "files got")
	}
	fmt.println("Nothing got worse")
}

// Without git, as that is only needed to get the suite.
@(private="file")
suite_commit :: proc(suite: string) -> (commit: string, ok: bool) {
	head := os.read_entire_file(fmt.tprintf("%s/.git/HEAD", suite), context.allocator) or_else nil
	text := strings.trim_space(string(head))
	NAMED :: "ref: "
	if !strings.has_prefix(text, NAMED) {
		return text, text != ""
	}
	name := text[len(NAMED):]
	if loose, err := os.read_entire_file(fmt.tprintf("%s/.git/%s", suite, name), context.allocator); err == nil {
		return strings.trim_space(string(loose)), true
	}
	packed := os.read_entire_file(fmt.tprintf("%s/.git/packed-refs", suite), context.allocator) or_else nil
	lines := string(packed)
	for line in strings.split_lines_iterator(&lines) {
		if strings.has_suffix(line, fmt.tprintf(" %s", name)) {
			return line[:strings.index_byte(line, ' ')], true
		}
	}
	return "", false
}

// The paths of all tests, within the test/ of the suite. A _FIXTURE is only there for others.
@(private="file")
tests_find :: proc(root, folder: string, paths: ^[dynamic]string) {
	files, err := os.read_all_directory_by_path(fmt.tprintf("%s/%s", root, folder), context.allocator)
	if err != nil {
		fail("cannot read %s/%s: %v", root, folder, err)
	}
	for file in files {
		path := strings.concatenate({folder, file.name})
		if file.type == .Directory {
			tests_find(root, strings.concatenate({path, "/"}), paths)
		} else if strings.has_suffix(file.name, ".js") && !strings.contains(file.name, "_FIXTURE") {
			append(paths, path)
		}
	}
}

// -- Workers --

@(private="file")
tests_run :: proc(run: ^Run, count: int) {
	workers := make([]Worker, count)
	for &w in workers {
		w.run = run
		w.thread = thread.create_and_start_with_data(&w, worker_thread)
		if w.thread == nil {
			fail("cannot start a thread")
		}
	}
	WATCH :: 50 * time.Millisecond
	SAY   :: 15 * time.Second
	said := time.tick_now()
	for sync.atomic_load(&run.done) < len(run.paths) {
		time.sleep(WATCH)
		for &w in workers {
			sync.guard(&w.mutex)
			if w.busy && !w.killed && time.tick_since(w.began) > LIMIT {
				w.killed = true
				_ = os.process_kill(w.process)
			}
		}
		if time.tick_since(said) > SAY {
			said = time.tick_now()
			fmt.printfln("  %d of %d", sync.atomic_load(&run.done), len(run.paths))
		}
	}
	for w in workers {
		thread.join(w.thread)
	}
}

@(private="file")
worker_thread :: proc(data: rawptr) {
	w := (^Worker)(data)
	for {
		at := sync.atomic_add(&w.run.next, 1)
		if at >= len(w.run.paths) {
			break
		}
		if !w.runs {
			worker_start(w)
		}
		w.run.results[at] = test_ask(w, w.run.paths[at])
		sync.atomic_add(&w.run.done, 1)
		free_all(context.temp_allocator)
	}
	if w.runs {
		_ = os.process_kill(w.process) // others may have an end of its input, so closing that is not enough
		worker_end(w)
	}
}

/*
On Windows a process gets every handle that can be inherited, so also the pipes for others that start at that moment. One
that had the end where another writes would keep us from seeing that the other one ended. So only one starts at a time, and
these ends are closed here before the next one does.
*/
@(private="file")
worker_start :: proc(w: ^Worker) {
	sync.guard(&w.run.start_mutex)
	their_input, input, input_err := os.pipe()
	output, their_output, output_err := os.pipe()
	if input_err != nil || output_err != nil {
		fail("cannot make a pipe")
	}
	err: os.Error
	w.process, err = os.process_start({command = {program_path(WORKER), w.run.suite}, stdin = their_input, stdout = their_output, stderr = their_output})
	if err != nil {
		fail("cannot run %s: %v", WORKER, err)
	}
	os.close(their_input)
	os.close(their_output)
	w.input, w.output, w.runs, w.killed = input, output, true, false
	bufio.reader_init(&w.reader, os.to_reader(output))
}

@(private="file")
worker_end :: proc(w: ^Worker) -> (exit_code: int) {
	state, _ := os.process_wait(w.process)
	bufio.reader_destroy(&w.reader)
	os.close(w.input)
	os.close(w.output)
	w.runs = false
	return state.exit_code
}

// Gives a test to a worker, and waits for its result. meta/conform_js/worker.odin has the lines.
@(private="file")
test_ask :: proc(w: ^Worker, path: string) -> Result {
	{
		sync.guard(&w.mutex)
		w.busy, w.began = true, time.tick_now()
	}
	os.write_string(w.input, fmt.tprintf("%s\n", path)) // if that fails, there is nothing to read either
	mode, last := "start", ""
	for {
		line, err := bufio.reader_read_string(&w.reader, '\n', context.temp_allocator)
		line = strings.trim_space(line)
		word, _, rest := strings.partition(line, " ")
		if err == nil && word == "run" {
			mode = rest
			continue
		}
		for name, outcome in OUTCOME_NAMES {
			if err == nil && word == name && outcome != .Crash {
				sync.guard(&w.mutex)
				if !w.killed { // or it was a moment too late, and the process is gone
					w.busy = false
					return {outcome, strings.clone(rest)}
				}
			}
		}
		if line != "" {
			last = line // from the runtime of Odin, if that ended it
		}
		if err != nil {
			break
		}
	}
	killed: bool
	{
		sync.guard(&w.mutex)
		w.busy, killed = false, w.killed
	}
	code := worker_end(w)
	if killed {
		return {.Timeout, fmt.aprintf("%s: killed", mode)}
	}
	return {.Crash, fmt.aprintf("%s: exit code 0x%x %s", mode, u32(code), last)}
}

// -- What came out --

@(private="file")
Tally :: struct {
	name:   string,
	counts: [Outcome]int,
}

@(private="file")
result_text :: proc(run: ^Run, at: int) -> string {
	result := run.results[at]
	return strings.trim_right_space(fmt.tprintf("%s %s %s", OUTCOME_NAMES[result.outcome], run.paths[at], result.detail))
}

// The start of a path with so many folders, at most.
@(private="file")
folder_start :: proc(path: string, depth: int) -> string {
	end := 0
	for _ in 0 ..< depth {
		at := strings.index_byte(path[end:], '/')
		if at < 0 {
			break
		}
		end += at + 1
	}
	return path[:end]
}

@(private="file")
tally :: proc(run: ^Run, depth: int) -> []Tally {
	rows: [dynamic]Tally
	index: map[string]int
	for path, at in run.paths {
		name := folder_start(path, depth)
		if name not_in index {
			index[name] = len(rows)
			append(&rows, Tally{name = name})
		}
		rows[index[name]].counts[run.results[at].outcome] += 1
	}
	return rows[:]
}

@(private="file")
table_text :: proc(rows: []Tally) -> string {
	b := strings.builder_make()
	fmt.sbprintfln(&b, "%7s %7s %7s %7s %7s %7s %7s  folder", "files", "pass", "fail", "timeout", "crash", "skip", "% pass")
	for row in rows {
		c := row.counts
		total := c[.Pass] + c[.Fail] + c[.Timeout] + c[.Crash] + c[.Skip]
		fmt.sbprintfln(&b, "%7d %7d %7d %7d %7d %7d %7.1f  %s", total, c[.Pass], c[.Fail], c[.Timeout], c[.Crash], c[.Skip], percent(c[.Pass], total), row.name)
	}
	return strings.to_string(b)
}

// Which features have the tests that were not run, those with the most tests first. `alone` counts tests that need no other.
@(private="file")
features_text :: proc(run: ^Run, most: int) -> string {
	Feature :: struct {
		name:         string,
		total, alone: int,
	}
	found: map[string]Feature
	for result in run.results {
		if result.outcome != .Skip {
			continue
		}
		names := strings.split(result.detail, ",")
		for name in names {
			f := found[name]
			f.name = name
			f.total += 1
			f.alone += int(len(names) == 1)
			found[name] = f
		}
	}
	features, _ := slice.map_values(found)
	slice.sort_by(features, proc(a, b: Feature) -> bool {return a.total > b.total || a.total == b.total && a.name < b.name})
	b := strings.builder_make()
	if len(features) > 0 {
		fmt.sbprintfln(&b, "%7s %7s  missing feature", "skipped", "alone")
	}
	for f in features[:min(len(features), most)] {
		fmt.sbprintfln(&b, "%7d %7d  %s", f.total, f.alone, f.name)
	}
	return strings.to_string(b)
}

@(private="file")
percent :: proc(part, whole: int) -> f64 {
	return 100 * f64(part) / f64(whole) if whole > 0 else 0
}

@(private="file")
report :: proc(run: ^Run, seconds: f64) {
	lines: [dynamic]string
	append(&lines, table_text(tally(run, 2)), "\n", features_text(run, max(int)), "\n")
	for _, at in run.paths {
		append(&lines, result_text(run, at), "\n")
	}
	write_file(RESULTS, transmute([]u8)strings.concatenate(lines[:]))

	depth := 1
	rows := tally(run, depth)
	for len(rows) == 1 && folder_start(run.paths[0], depth + 1) != rows[0].name {
		depth += 1
		rows = tally(run, depth)
	}
	fmt.print(table_text(rows))
	FEW :: 15 // our choice
	fmt.print(features_text(run, FEW))

	total: [Outcome]int
	for result, at in run.results {
		total[result.outcome] += 1
		if result.outcome == .Crash {
			fmt.println(result_text(run, at))
		}
	}
	ran := len(run.paths) - total[.Skip]
	fmt.printfln("%d pass, %d fail, %d time out, %d crash and %d are skipped, in %.0f s", total[.Pass], total[.Fail], total[.Timeout], total[.Crash], total[.Skip], seconds)
	fmt.printfln("%.2f %% of the %d files that were run pass", percent(total[.Pass], ran), ran)
	fmt.printfln("%.2f %% of all %d files pass, which is the number to compare with other engines", percent(total[.Pass], len(run.paths)), len(run.paths))
	fmt.printfln("%s has every result", RESULTS)
}

// -- Baseline --

/*
Which files pass, in as few lines as say it exactly. The paths themselves are in the suite, whose commit is in the first
line. A folder with + or - in front says that all or nothing in it passes, but for the files on the lines below it and for
folders within that have a line of their own. A regression and a fix are a line more or less.
*/
@(private="file")
BASELINE_HEAD :: `# What passes of test262 in lib:js. 'odin run meta -- conform js --update' writes this.
# + folder: all in it passes but for the files below. - folder: nothing does but these. Folders within follow it, unless
# they have a line of their own.
`

@(private="file")
ROOT :: "./"

@(private="file")
Folder :: struct {
	path:    string, // with a / at its end, or "" for all
	files:   []int, // right in it
	inside:  []^Folder,
	lines:   [2]int, // that it takes at least, if what is around it says that nothing passes, or that all does
	heading: [2]Heading, // for that
}

@(private="file")
Heading :: enum u8 {
	None, // it is as what is around it says
	Nothing,
	All,
}

@(private="file")
baseline_commit :: proc() -> string {
	data := os.read_entire_file(BASELINE, context.allocator) or_else nil
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if strings.has_prefix(line, "commit ") {
			return line[len("commit "):]
		}
	}
	return ""
}

// `paths` are all tests of the suite, sorted.
@(private="file")
baseline_read :: proc(paths: []string) -> []bool {
	passes := make([]bool, len(paths))
	text := string(read_file(BASELINE))
	folder, all := "", false
	number := 0
	for line in strings.split_lines_iterator(&text) {
		number += 1
		switch {
		case line == "", line[0] == '#', strings.has_prefix(line, "commit "):
		case strings.has_prefix(line, "+ "), strings.has_prefix(line, "- "):
			folder, all = line[2:] if line[2:] != ROOT else "", line[0] == '+'
			at, _ := slice.binary_search(paths, folder)
			if at == len(paths) || !strings.has_prefix(paths[at], folder) {
				fail("%s:%d: the suite has no such folder", BASELINE, number)
			}
			for at < len(paths) && strings.has_prefix(paths[at], folder) {
				passes[at] = all
				at += 1
			}
		case line[0] == '\t':
			at, found := slice.binary_search(paths, fmt.tprintf("%s%s", folder, line[1:]))
			if !found {
				fail("%s:%d: the suite has no such file", BASELINE, number)
			}
			passes[at] = !all
		case:
			fail("%s:%d: this is neither a folder nor a file", BASELINE, number)
		}
	}
	return passes
}

@(private="file")
baseline_text :: proc(commit: string, paths: []string, passes: []bool) -> string {
	b := strings.builder_make()
	fmt.sbprintf(&b, "%scommit %s\n", BASELINE_HEAD, commit)
	folder_write(&b, folder_make(paths, passes, 0, len(paths), ""), paths, passes, false)
	return strings.to_string(b)
}

// The folder that has the paths from `from` to `to`. Dynamic programming, from the inside out: what a folder takes depends
// on what is around it only through one of two states.
@(private="file")
folder_make :: proc(paths: []string, passes: []bool, from, to: int, path: string) -> ^Folder {
	files: [dynamic]int
	inside: [dynamic]^Folder
	for at := from; at < to; {
		slash := strings.index_byte(paths[at][len(path):], '/')
		if slash < 0 {
			append(&files, at)
			at += 1
			continue
		}
		within := paths[at][:len(path) + slash + 1]
		end := at + 1
		for end < to && strings.has_prefix(paths[end], within) {
			end += 1
		}
		append(&inside, folder_make(paths, passes, at, end, within))
		at = end
	}
	f := new_clone(Folder{path = path, files = files[:], inside = inside[:]})

	others, below: [2]int // files that are not as it says, and lines of the folders inside
	for all in 0 ..< 2 {
		for at in f.files {
			others[all] += int(passes[at] != (all == 1))
		}
		for folder in f.inside {
			below[all] += folder.lines[all]
		}
	}
	for around in 0 ..< 2 {
		f.lines[around] = max(int)
		if others[around] == 0 {
			f.lines[around] = below[around]
		}
		for all in 0 ..< 2 {
			if lines := 1 + others[all] + below[all]; lines < f.lines[around] {
				f.lines[around], f.heading[around] = lines, .All if all == 1 else .Nothing
			}
		}
	}
	return f
}

@(private="file")
folder_write :: proc(b: ^strings.Builder, f: ^Folder, paths: []string, passes: []bool, around: bool) {
	all := around
	if heading := f.heading[int(around)]; heading != .None {
		all = heading == .All
		fmt.sbprintf(b, "%s %s\n", "+" if all else "-", f.path if f.path != "" else ROOT)
		for at in f.files {
			if passes[at] != all {
				fmt.sbprintf(b, "\t%s\n", paths[at][len(f.path):])
			}
		}
	}
	for folder in f.inside {
		folder_write(b, folder, paths, passes, all)
	}
}
