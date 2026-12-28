package build

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "../host"

// Compiles every package with all vet flags, for both hosts, without building an image, and checks document citations, licenses, and
// the rules for libraries.

check :: proc(args: []string) {
	o, rest := options_take(args)
	if len(rest) > 0 {
		host.fail("unknown option '%s'. 'help' lists them", rest[0])
	}
	began := time.tick_now()
	// The compiler wants to see the files that others load. No stamp fits these, so a build makes the real ones.
	if !os.exists(PUBLIC_FILE) {
		key_open(BUILD_KEY_FILE)
	}
	faults := docs_check()
	misshapen := pages_check()
	scattered := library_check()
	unlicensed := licenses_check("kernel") + licenses_check("userspace")
	names := host.concat(PROGRAMS, AWAY)
	for name in names[:EMBEDDED] {
		if path := program_exe(name); !os.exists(path) {
			host.write_file(path, nil)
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
	append(&jobs, ..checks())
	if !jobs_run(&s, jobs[:], o) {
		jobs_fail(jobs[:])
	}
	docs_fail(faults)
	if misshapen > 0 {
		host.fail("%d faults in the pages of man", misshapen)
	}
	if scattered > 0 {
		host.fail("%d faults against docs/library-design.md", scattered)
	}
	if unlicensed > 0 {
		host.fail("%d folders have material from others and no LICENSE", unlicensed)
	}
	fmt.printfln("  check   %d targets  [%.1fs]", len(jobs), time.duration_seconds(time.tick_since(began)))
}

// Fonts and data tables come from others, so a LICENSE has to be in the same folder. Returns how many folders have none.
licenses_check :: proc(folder: string) -> (faults: int) {
	infos, err := os.read_all_directory_by_path(folder, context.allocator)
	if err != nil {
		host.fail("cannot read %s: %v", folder, err)
	}
	material: string
	licensed := false
	for info in infos {
		switch {
		case info.type == .Directory:
			faults += licenses_check(fmt.tprintf("%s/%s", folder, info.name))
		case is_license(info.name):
			licensed = true
		case strings.has_suffix(info.name, ".bin"), strings.has_suffix(info.name, ".ttf"):
			material = info.name
		}
	}
	if material != "" && !licensed {
		fmt.eprintfln("%s: %s has no LICENSE beside it", folder, material)
		faults += 1
	}
	return
}

// What a build of the system does not look at.
checks :: proc() -> []Job {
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
	return {name = name, commands = one_command(host.concat({"odin", "check"}, host.concat(..flags)))}
}

one_command :: proc(command: []string) -> [][]string {
	commands := make([][]string, 1)
	commands[0] = command
	return commands
}
