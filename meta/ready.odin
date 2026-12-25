package meta

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:path/slashpath"
import "core:strings"
import "core:time"

// All that a commit needs, in one command: docs/style.md, Correctness and Verification.

JS_SUITE     :: "../../thirdparty/test262" // these two as in conform_test262.odin
JS_RESULTS   :: "meta/conform_js/baseline.txt"
READY_STARTS :: 4 // our choice: several machines at once find what one alone does not

ready :: proc(args: []string) {
	o, rest := build_options_take(args)
	if len(rest) > 0 {
		fail("unknown option '%s'\n%s", rest[0], USAGE)
	}
	began := time.tick_now()
	steps: [dynamic]string
	since := began
	step :: proc(steps: ^[dynamic]string, since: ^time.Tick, name: string) {
		append(steps, fmt.tprintf("%s %.1f s", name, time.duration_seconds(time.tick_since(since^))))
		since^ = time.tick_now()
	}

	// A build has the compiler look at the system with the same flags as `check` does, so only the rest is checked.
	also: [dynamic]Job
	append(&also, ..host_checks())
	s: Sources
	tests := passed_digest(&s, "tests")
	if passed_before("tests", tests) && !o.rebuild {
		fmt.println("tests: passed before with the same files")
	} else {
		append(&also, Job{name = "all tests", commands = one_command(test_command())})
	}
	system_build(o, false, also[:])
	write_file(passed_path("tests"), transmute([]u8)tests) // else it would have ended
	step(&steps, &since, "check, test and build")

	machines := Options{ephemeral = true}
	files := scenarios_named(nil)
	vm_test_all(machines, files, max(READY_STARTS, len(files)))
	step(&steps, &since, "machines")

	// A folder that is not there is no reason to stop, as nobody has to have the suites.
	if digest, is_due := conform_is_due("web", "meta/conform_web", WPT_RESULTS, WPT_SUITE); is_due {
		conform_web(nil)
		write_file(passed_path("conform-web"), transmute([]u8)digest)
		step(&steps, &since, "conform web")
	}
	if digest, is_due := conform_is_due("js", "meta/conform_js", JS_RESULTS, JS_SUITE); is_due {
		conform_js(nil)
		write_file(passed_path("conform-js"), transmute([]u8)digest)
		step(&steps, &since, "conform js")
	}
	fmt.printfln("Ready for a commit after %.1f s: %s", time.duration_seconds(time.tick_since(began)), strings.join(steps[:], ", "))
}

/*
Whether what a suite judges is another one than on master, and has not passed here as it is now. Without git everything
counts as changed.
*/
conform_is_due :: proc(name, folder, results, suite: string) -> (digest: string, is_due: bool) {
	s: Sources
	digest = passed_digest(&s, folder, results)
	if passed_before(fmt.tprintf("conform-%s", name), digest) {
		fmt.printfln("conform %s: passed before with the same files", name)
		return
	}
	changed, known := files_changed()
	is_other := !known || changed[results]
	from := package_files(&s, folder)
	for path in files_behind(&s, from) {
		is_other ||= changed[slashpath.clean(path)]
	}
	if !is_other {
		fmt.printfln("conform %s: nothing that it judges has changed since master", name)
		return
	}
	if !os.is_dir(suite) {
		fmt.printfln("conform %s: NOT RUN, though what it judges has changed: there is no %s", name, suite)
		return
	}
	return digest, true
}

passed_path :: proc(name: string) -> string {
	return fmt.tprintf("build/%s.passed", name)
}

passed_before :: proc(name, digest: string) -> bool {
	there, err := os.read_entire_file(passed_path(name), context.allocator)
	return err == nil && string(there) == digest
}

// Of a package with all that it leads to, of other files, and of the compiler.
passed_digest :: proc(s: ^Sources, folder: string, others: ..string) -> string {
	parts: [dynamic]string
	append(&parts, tools_mark())
	for path in others {
		there := digest_of(read_file(path))
		append(&parts, string(hex.encode(there[:])))
	}
	digest := digest_behind(s, package_files(s, folder), ..parts[:])
	return string(hex.encode(digest[:]))
}

// The files that are not as they were where this branch left master, also those that git does not know yet.
files_changed :: proc() -> (changed: map[string]bool, ok: bool) {
	git :: proc(command: ..string) -> (out: string, ok: bool) {
		state, stdout, _, err := os.process_exec({command = concat({"git"}, command)}, context.allocator)
		return strings.trim_space(string(stdout)), err == nil && state.exit_code == 0
	}
	base := git("merge-base", "HEAD", "master") or_return
	tracked := git("diff", "--name-only", base) or_return
	others := git("ls-files", "--others", "--exclude-standard") or_return
	for list in ([]string{tracked, others}) {
		list := list
		for path in strings.split_lines_iterator(&list) {
			changed[path] = true
		}
	}
	return changed, true
}