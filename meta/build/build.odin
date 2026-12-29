package build

import "core:fmt"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "../host"

// Compiles the kernel and the programs, and packs them into a system. Only what has changed, see deps.odin.

PROGRAMS_DIR :: host.BUILD_DIR + "/programs"
SYSTEM_IMAGE :: host.BUILD_DIR + "/ragnarok.img"
EFI          :: host.CACHE_DIR + "/BOOTX64.EFI"
KERNEL_OBJ   :: host.CACHE_DIR + "/kernel.obj"
KERNEL_MAP   :: host.CACHE_DIR + "/kernel.map"

// For the kernel and the programs, with vet_packages
FLAGS :: []string{
	"-collection:kernel=kernel",
	"-collection:lib=userspace/lib",
	"-target:freestanding_amd64_win64",
	"-no-entry-point",
	"-no-thread-local",
	"-default-to-panic-allocator",
	"-vet",
	"-vet-unused-procedures",
	"-strict-style",
}

// Of this program itself
META_FLAGS :: []string{"-vet", "-strict-style"}

// The same, where code is made
CODE_FLAGS :: []string{
	"-build-mode:obj",
	"-use-single-module",
	"-no-crt",
	"-disable-red-zone",
}

KERNEL :: "kernel"
// The first two are in the kernel's image, which has nothing else to start from; the others are on the
// disk.
PROGRAMS :: []string{"init", "fat", "exfat", "net", "audio", "gpu", "wm", "terminal", "edit", "tools", "img", "vid", "rec", "pdf", "find", "backup", "doc", "crash", "git", "http", "ssh", "wasm", "splash", "launcher", "files", "view", "play", "synth", "tracker", "monitor", "settings", "doom", "mines", "tetris", "solitaire", "chess", "calendar", "calc", "clock", "remind", "notes", "glyphs", "guide", "compare", "inspect", "maps", "storage", "read", "browse", "paint", "sheet", "wallpaper", "screenshot", "record", "scene", "bridge", "update"}
EMBEDDED :: 2
// Programs that are put away, each with its name moved here from PROGRAMS: 'check' still looks at them, so that they do
// not rot, but no system has them, and what is in lib:system/registry about them counts for nothing. --all builds them all the same.
AWAY :: []string{}

RECIPE :: "2" // our choice: another one when what is done to a target changes in another way than its commands

Profile :: enum u8 {
	Release, // fast programs
	Fast, // a fast build, with DWARF line info
	Debug, // for a debugger
}

@(rodata)
PROFILE_FLAGS := [Profile][]string {
	.Release = {"-o:speed"},
	.Fast    = {"-o:minimal"}, // as quick to build as -o:none, and takes less stack
	.Debug   = {"-debug"},
}

@(rodata)
KERNEL_FLAGS := [Profile][]string {
	.Release = {"-o:speed"}, // -debug would make other and larger code
	.Fast    = {"-o:minimal", "-debug"},
	.Debug   = {"-debug"},
}

// Programs name their sources from the repository on, so nobody can tell from one where that was or who built it, and all
// worktrees make the same. A debugger has to find the sources, so a build for it says where they are.
path_flags :: proc(profile: Profile) -> []string {
	if profile == .Debug {
		return nil
	}
	return slice.clone([]string{"-path-prefix-map:.=.", fmt.tprintf("-path-prefix-map:%s=odin", slashpath.dir(base_folder()))})
}

Options :: struct {
	jobs:    int, // that run at once
	profile: Profile,
	rebuild: bool, // also what is up to date
	all:     bool, // also what is put away
	given:   bool, // one of these was said
	counted: bool, // and this one was the number of jobs
}

// Takes the options of a build out of a list, wherever they stand, and leaves the rest.
options_take :: proc(args: []string, profile := Profile.Release) -> (o: Options, rest: []string) {
	left: [dynamic]string
	o = {jobs = clamp(os.get_processor_core_count() - 1, 2, 8), profile = profile} // each takes up to 1 GiB or so
	for arg in args {
		name, value := host.option_split(arg)
		switch {
		case arg == "--release":                    o.profile = .Release
		case arg == "--fast":                       o.profile = .Fast
		case arg == "--debug":                      o.profile = .Debug
		case arg == "--rebuild", arg == "--force":  o.rebuild = true
		case arg == "--all":                       o.all = true
		case name == "--jobs":                      o.jobs, o.counted = jobs_read(value), true
		case strings.has_prefix(arg, "-j"):         o.jobs, o.counted = jobs_read(strings.trim_prefix(arg[2:], "=")), true
		case:
			append(&left, arg)
			continue
		}
		o.given = true
	}
	return o, left[:]
}

jobs_read :: proc(text: string) -> int {
	count, ok := strconv.parse_int(text, 10)
	if !ok || count < 1 || count > 256 {
		host.fail("invalid job count '%s': 1 to 256, as in -j4", text)
	}
	return count
}

// Something to make with some commands, one after the other. What they say goes to a file, so that no two speak at once.
Job :: struct {
	name:     string,
	commands: [][]string,
	from:     []string, // the files that it begins with
	outputs:  []string, // what comes out, first what counts. Nothing: it has no stamp, and always runs
	program:  bool,
	after:    int, // so many jobs from the front have to be done first
	stage:    enum {Waits, Runs, Done, Failed},
	was_there: bool, // up to date, so nothing was done
	was_shared: bool, // and that was in another worktree
	at:       int, // of the commands
	inputs:   Digest,
	weight:   f64, // seconds that depend on it, as far as we know
	process:  os.Process,
	began:    time.Tick,
	seconds:  f64,
	said:     string,
}

// Builds these targets, or all of them if there is no name.
targets_build :: proc(o: Options, only: []string = nil) {
	began := time.tick_now()
	host.tools_check()
	if !os.exists(PUBLIC_FILE) {
		key_open(BUILD_KEY_FILE)
	}
	names := programs_of(o)
	for name in only {
		if name != KERNEL && !slice.contains(names, name) {
			host.fail("there is no target '%s'. They are kernel, %s", name, strings.join(names, ", "))
		}
	}
	has_kernel := only == nil || slice.contains(only, KERNEL)
	s: Sources
	vet := vet_packages(&s)
	jobs: [dynamic]Job
	for name, i in names {
		if only == nil || slice.contains(only, name) || has_kernel && i < EMBEDDED {
			append(&jobs, program_job(&s, name, program_folder(name), vet, o))
		}
	}
	if has_kernel {
		append(&jobs, kernel_job(&s, vet, o.profile))
	}
	targets_run(&s, jobs[:], o, began)
}

// Where the folder of a program is.
PROGRAM_FOLDERS :: []string{"userspace/services", "userspace/utilities", "userspace/apps", "userspace/apps/games"}

program_folder :: proc(name: string) -> string {
	for folder in PROGRAM_FOLDERS {
		if os.is_dir(fmt.tprintf("%s/%s", folder, name)) {
			return folder
		}
	}
	host.fail("there is no folder for the program '%s' in %s", name, strings.join(PROGRAM_FOLDERS, ", "))
}

programs_of :: proc(o: Options) -> []string {
	return host.concat(PROGRAMS, AWAY if o.all else nil)
}

// Tells lib:system/registry what is put away. Only a program that has that library wants to know, and the compiler takes a name
// that nobody asks for as a mistake.
away_flags :: proc(s: ^Sources, folder: string, o: Options) -> []string {
	if o.all || len(AWAY) == 0 {
		return nil
	}
	for path in files_behind(s, package_files(s, folder)) {
		if strings.has_prefix(path, "userspace/lib/system/registry/") {
			return slice.clone([]string{fmt.tprintf("-define:AWAY=%s", strings.join(AWAY, ","))})
		}
	}
	return nil
}

kernel_job :: proc(s: ^Sources, vet: string, profile: Profile) -> Job {
	from: [dynamic]string
	append(&from, ..package_files(s, "kernel"))
	append(&from, "kernel/arch/arch.asm")
	return {
		name     = KERNEL,
		commands = slice.clone([][]string{
			slice.clone([]string{host.NASM, "-f", "win64", "kernel/arch/arch.asm", "-o", host.CACHE_DIR + "/arch.obj"}),
			host.concat({"odin", "build", "kernel", "-out:" + KERNEL_OBJ}, FLAGS, CODE_FLAGS, {vet}, KERNEL_FLAGS[profile], path_flags(profile)),
			host.concat(
				{host.LLD_LINK, "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib", "/noimplib"},
				// The compiler only makes DWARF for this target, so a .pdb has nothing but names.
				{"/debug", "/pdb:" + host.CACHE_DIR + "/kernel.pdb", "/pdbaltpath:kernel.pdb"} if profile == .Release else {"/debug:dwarf", "/ignore:longsections"},
				{"/map:" + KERNEL_MAP, "/out:" + EFI, KERNEL_OBJ, host.CACHE_DIR + "/arch.obj"},
			),
		}),
		from     = from[:],
		outputs  = slice.clone([]string{EFI, KERNEL_OBJ, KERNEL_MAP, symbols_path(KERNEL)}),
		after    = EMBEDDED,
	}
}

// All that a program will ever have, in bytes
STACK :: 256 << 10
/*
The layout of a page calls itself for each box in a box, up to lib:web/layout's DEPTH_MOST. The deepest pages that we could
make took 213 KiB for that, and 355 KiB with --fast. A script of the page can ask for a layout while it has used all of
its own part, which is lib:web/js's STACK_BYTES and 72 KiB for natives, as some put together two addresses of 12 KiB each.
*/
STACK_SCRIPT :: 200 << 10
STACK_BROWSE :: 496 << 10 + STACK_SCRIPT

stack_of :: proc(program: string) -> int {
	return STACK_BROWSE if program == "browse" else STACK
}

program_exe :: proc(name: string) -> string {
	return fmt.tprintf("%s/%s.exe", PROGRAMS_DIR, name)
}

// The address is the first that is not the kernel's.
program_job :: proc(s: ^Sources, name, folder, vet: string, o: Options) -> Job {
	object, path := fmt.tprintf("%s/%s.obj", host.CACHE_DIR, name), program_exe(name)
	source := fmt.tprintf("%s/%s", folder, name)
	link := host.concat({
		host.LLD_LINK, "/subsystem:native", "/entry:program_main", "/nodefaultlib", "/noimplib", "/fixed",
		"/base:0x400000000000", fmt.tprintf("/stack:%d", stack_of(name)),
	})
	commands: [dynamic][]string
	outputs: [dynamic]string
	append(&commands,
		host.concat({"odin", "build", source, fmt.tprintf("-out:%s", object)}, FLAGS, CODE_FLAGS, {vet}, PROFILE_FLAGS[o.profile], path_flags(o.profile), away_flags(s, source, o)),
		host.concat(link, {fmt.tprintf("/out:%s", path), object}),
	)
	append(&outputs, path, symbols_path(name))
	if o.profile == .Debug { // beside it, as the machine would map and check all of that
		symbols := fmt.tprintf("%s/%s.sym", PROGRAMS_DIR, name)
		append(&commands, host.concat(link, {"/debug:dwarf", "/ignore:longsections", fmt.tprintf("/out:%s", symbols), object}))
		append(&outputs, symbols)
	}
	return {
		name     = name,
		commands = commands[:],
		from     = package_files(s, source),
		outputs  = outputs[:],
		program  = true,
	}
}

// Runs jobs that have a stamp, and says what was done.
targets_run :: proc(s: ^Sources, jobs: []Job, o: Options, began: time.Tick) {
	weights_set(s, jobs, o.profile)
	tools := tools_mark()
	good := jobs_run(s, jobs, o, tools)

	// A file that changed after we looked at it is in there or not, and nobody knows. So that one gets no stamp.
	now: Sources
	built: [dynamic]string
	targets, shared := 0, 0
	for &j in jobs {
		if len(j.outputs) == 0 {
			continue
		}
		targets += 1
		shared += int(j.was_shared)
		if j.stage != .Done || j.was_there {
			continue
		}
		append(&built, j.name)
		if job_digest(&now, j, tools) == j.inputs {
			stamp_write(stamp_path(j.name), j.inputs, j.outputs)
			shared_give(j)
		} else {
			fmt.printfln("%s changed while it was built, so it will be built again", j.name)
		}
	}
	times_write(jobs, o.profile)
	if len(built) > 0 {
		shared_trim()
	}
	if !good {
		jobs_fail(jobs)
	}
	FEW :: 6 // our choice
	which := fmt.tprintf(" (%s)", strings.join(built[:], ", ")) if len(built) > 0 && len(built) <= FEW else ""
	seconds, cached := time.duration_seconds(time.tick_since(began)), targets - len(built)
	switch {
	case len(built) > 0 && cached > 0: fmt.printfln("  build   %d built%s, %d cached  [%.1fs]", len(built), which, cached, seconds)
	case len(built) > 0:               fmt.printfln("  build   %d built%s  [%.1fs]", len(built), which, seconds)
	case shared > 0:                   fmt.printfln("  build   %d cached  [%.1fs]", cached, seconds)
	case:                              fmt.printfln("  build   up to date (%d %s)  [%.1fs]", targets, "target" if targets == 1 else "targets", seconds)
	}
}

job_digest :: proc(s: ^Sources, j: Job, tools: string) -> Digest {
	more: [dynamic]string
	append(&more, RECIPE, tools)
	for command in j.commands {
		append(&more, strings.join(command, "\n"))
	}
	return digest_behind(s, j.from, ..more[:])
}

stamp_path :: proc(name: string) -> string {
	return fmt.tprintf("%s/%s.stamp", host.CACHE_DIR, name)
}

/*
Runs jobs, a few at once: each is a compiler that wants a processor and a lot of memory. Of those that can begin, the one
goes first that takes the longest with all that waits for it, so that no long one is left alone at the end: longest
processing time first. False if one failed, and then no other begins.
*/
jobs_run :: proc(s: ^Sources, jobs: []Job, o: Options, tools := "") -> bool {
	total, done, failed, running := len(jobs), 0, 0, 0
	for {
		for running < o.jobs && failed == 0 {
			next: ^Job
			for &j in jobs {
				ready := j.stage == .Waits
				for other in jobs[:j.after] {
					ready &&= other.stage == .Done
				}
				if ready && (next == nil || j.weight > next.weight) {
					next = &j
				}
			}
			if next == nil {
				break
			}
			next.began = time.tick_now()
			if len(next.outputs) > 0 {
				next.inputs = job_digest(s, next^, tools)
				if !o.rebuild && stamp_fits(stamp_path(next.name), next.inputs, next.outputs) {
					next.stage, next.was_there = .Done, true
					total -= 1
					continue
				}
				if !o.rebuild && shared_take(next^) {
					stamp_write(stamp_path(next.name), next.inputs, next.outputs)
					next.stage, next.was_there, next.was_shared = .Done, true, true
					total -= 1
					continue
				}
				os.remove(stamp_path(next.name)) // it is wrong from here on, whatever happens
			}
			next.stage = .Runs
			running += 1
			job_start(next)
		}
		if running == 0 {
			return failed == 0
		}
		for &j in jobs {
			if j.stage != .Runs {
				continue
			}
			state, err := os.process_wait(j.process, 0)
			if err == .Timeout {
				continue
			}
			said := job_said(j)
			j.said = strings.concatenate({j.said, string(host.read_file(said))})
			os.remove(said)
			j.at += 1
			good := err == nil && state.exit_code == 0
			if good && j.at < len(j.commands) {
				job_start(&j)
				continue
			}
			running -= 1
			if !good {
				j.stage = .Failed
				failed += 1
				continue
			}
			j.stage = .Done
			j.seconds = time.duration_seconds(time.tick_since(j.began))
			done += 1
			if len(j.outputs) == 0 {
				fmt.eprint(j.said)
				continue
			}
			image := host.read_file(j.outputs[0])
			if j.program { // its name goes where the kernel looks for one. ABI 5
				copy(image[0x28:][:16], j.name)
				host.write_file(j.outputs[0], image)
			}
			symbols_write(j)
			fmt.printfln("  [%2d/%d] %-10s %5.1fs %5d KiB", done, total, j.name, j.seconds, (len(image) + 1023) / 1024)
			if !strings.contains(j.said, GDB_SCRIPTS) {
				fmt.eprint(j.said) // a warning
			}
		}
		time.sleep(2 * time.Millisecond)
	}
}

// With -debug the compiler asks LLVM for a section that only ELF has, and goes on without it.
GDB_SCRIPTS :: ".debug_gdb_scripts"

// Shows what went wrong, and ends.
jobs_fail :: proc(jobs: []Job) -> ! {
	names: [dynamic]string
	for j, i in jobs {
		if j.stage != .Failed {
			continue
		}
		append(&names, j.name)
		fresh := true
		for other in jobs[:i] {
			fresh &&= other.said != j.said // an error in a library comes from all that use it
		}
		if fresh {
			fmt.eprint(j.said)
		}
	}
	host.fail("%d of %d failed: %s", len(names), len(jobs), strings.join(names[:], ", "))
}

job_start :: proc(j: ^Job) {
	path := job_said(j^)
	said, err := os.open(path, {.Write, .Create, .Trunc, .Inheritable})
	if err != nil {
		host.fail("cannot write %s: %v", path, err)
	}
	defer os.close(said)
	command := j.commands[j.at]
	if j.process, err = os.process_start({command = command, stdin = os.stdin, stdout = said, stderr = said}); err != nil {
		host.fail("cannot run '%s': %v", command[0], err)
	}
}

job_said :: proc(j: Job) -> string {
	return fmt.tprintf("%s/%s.txt", host.CACHE_DIR, j.name)
}

// -- How long each took the last time --

TIMES_FILE :: host.CACHE_DIR + "/.timings"

times_read :: proc() -> (times: map[string]f64) {
	data, err := os.read_entire_file(TIMES_FILE, context.allocator)
	text := string(data) if err == nil else ""
	for line in strings.split_lines_iterator(&text) {
		name, _, seconds := strings.partition(line, " ")
		if value, ok := strconv.parse_f64(seconds); ok {
			times[name] = value
		}
	}
	return
}

times_write :: proc(jobs: []Job, profile: Profile) {
	times := times_read()
	for j in jobs {
		if j.stage == .Done && !j.was_there {
			times[time_name(j.name, profile)] = j.seconds
		}
	}
	names, _ := slice.map_keys(times)
	slice.sort(names)
	lines: [dynamic]string
	for name in names {
		append(&lines, fmt.tprintf("%s %.2f\n", name, times[name]))
	}
	host.write_file(TIMES_FILE, transmute([]u8)strings.concatenate(lines[:]))
}

time_name :: proc(name: string, profile: Profile) -> string {
	return fmt.tprintf("%s.%v", name, profile)
}

// Of what was never built here, the size of the sources says something too.
weights_set :: proc(s: ^Sources, jobs: []Job, profile: Profile) {
	SECONDS_PER_FILE :: 0.05 // our choice, after what browse takes
	times := times_read()
	for &j in jobs {
		known: bool
		if j.weight, known = times[time_name(j.name, profile)]; !known {
			j.weight = SECONDS_PER_FILE * f64(len(files_behind(s, j.from)))
		}
	}
	for j in jobs {
		for &other in jobs[:j.after] {
			other.weight += j.weight
		}
	}
}

// A program of its own, to be taken into the system by disk or network. docs/program.md
app_build :: proc(args: []string) {
	began := time.tick_now()
	o, rest := options_take(args)
	if len(rest) != 1 {
		host.fail("app needs the folder of a program")
	}
	folder, _ := strings.replace_all(strings.trim_right(rest[0], "/\\"), "\\", "/")
	at := strings.last_index_byte(folder, '/')
	name := folder[at + 1:]
	if name == "" || !os.is_dir(folder) {
		host.fail("app needs the folder of a program, and '%s' is none", rest[0])
	}
	host.tools_check()
	s: Sources
	job := program_job(&s, name, folder[:at] if at > 0 else "/" if at == 0 else ".", vet_packages(&s), o)
	targets_run(&s, {job}, o, began)
	fmt.printfln("Built %s", program_exe(name))
}
