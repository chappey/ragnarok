package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:time"

// Compiles every package with all vet flags, for both hosts, without building an image, and checks document citations.

check :: proc(args: []string) {
	o, rest := build_options_take(args)
	if len(rest) > 0 {
		fail("unknown option '%s'\n%s", rest[0], USAGE)
	}
	began := time.tick_now()
	// The compiler wants to see the files that others load. No stamp fits these, so a build makes the real ones.
	if !os.exists(PUBLIC_FILE) {
		key_open(BUILD_KEY_FILE)
	}
	faults := docs_check()
	names := concat(PROGRAMS, AWAY)
	for name in names[:EMBEDDED] {
		if path := program_exe(name); !os.exists(path) {
			write_file(path, nil)
		}
	}
	s: Sources
	vet := vet_packages(&s)
	jobs: [dynamic]Job
	for name in names {
		folder := fmt.tprintf("%s/%s", program_folder(name), name)
		append(&jobs, check_job(name, {folder}, FLAGS, {vet}, away_flags(&s, folder, o)))
	}
	append(&jobs, check_job(KERNEL, {"kernel"}, FLAGS, {vet}))
	append(&jobs, ..host_checks())
	if !jobs_run(&s, jobs[:], o) {
		jobs_fail(jobs[:])
	}
	docs_fail(faults)
	fmt.printfln("  check   %d targets  [%.1fs]", len(jobs), time.duration_seconds(time.tick_since(began)))
}

// What a build of the system does not look at.
host_checks :: proc() -> []Job {
	return slice.clone([]Job{
		check_job("meta on Windows", {"meta", "-target:windows_amd64"}, META_FLAGS),
		check_job("meta on Linux", {"meta", "-target:linux_amd64"}, META_FLAGS),
		check_job("meta-gen on Windows", {"meta/gen", "-target:windows_amd64"}, META_FLAGS),
		check_job("meta-gen on Linux", {"meta/gen", "-target:linux_amd64"}, META_FLAGS),
		check_job("meta-ota on Windows", {"meta/ota", "-target:windows_amd64"}, META_FLAGS),
		check_job("meta-ota on Linux", {"meta/ota", "-target:linux_amd64"}, META_FLAGS),
	})
}

check_job :: proc(name: string, flags: ..[]string) -> Job {
	return {name = name, commands = one_command(concat({"odin", "check"}, concat(..flags)))}
}

one_command :: proc(command: []string) -> [][]string {
	commands := make([][]string, 1)
	commands[0] = command
	return commands
}
