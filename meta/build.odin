package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

// Compiles the kernel and the programs, and packs them into a system.

// For the kernel and the programs, with vet_packages
FLAGS :: []string{
	"-collection:kernel=kernel",
	"-collection:lib=userspace/lib",
	"-target:freestanding_amd64_win64",
	"-build-mode:obj",
	"-use-single-module",
	"-no-crt",
	"-no-entry-point",
	"-no-thread-local",
	"-disable-red-zone",
	"-default-to-panic-allocator",
	"-vet",
	"-vet-unused-procedures",
	"-strict-style",
}

// Says which packages -vet looks at: all in kernel/ and userspace/, as their files name them, so that none
// is left out because nobody thought of it.
vet_packages :: proc() -> string {
	names: [dynamic]string
	packages_find("kernel", &names)
	packages_find("userspace", &names)
	slice.sort(names[:])
	return strings.concatenate({"-vet-packages:", strings.join(slice.unique(names[:]), ",")})
}

packages_find :: proc(folder: string, names: ^[dynamic]string) {
	files, err := os.read_all_directory_by_path(folder, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", folder, err)
	}
	for file in files {
		if file.type == .Directory {
			packages_find(file.fullpath, names)
		} else if strings.has_suffix(file.name, ".odin") {
			append(names, package_name(file.fullpath))
		}
	}
}

// The name in the first line that is no comment and no #+ tag.
package_name :: proc(path: string) -> string {
	text := string(read_file(path))
	within := false // a comment of several lines, which has its marks at the start and the end of lines here
	for line in strings.split_lines_iterator(&text) {
		if within || strings.has_prefix(line, "/*") {
			within = !strings.contains(line, "*/")
		} else if strings.has_prefix(line, "package ") {
			return strings.fields(line)[1]
		} else if line != "" && !strings.has_prefix(line, "//") && !strings.has_prefix(line, "#+") {
			break
		}
	}
	fail("%s does not begin with the name of its package", path)
}

// The first two are in the kernel's image, which has nothing else to start from; the others are on the
// disk.
PROGRAMS :: []string{"init", "fat", "exfat", "net", "audio", "wm", "terminal", "edit", "tools", "img", "vid", "rec", "pdf", "find", "http", "ssh", "wasm", "splash", "launcher", "files", "view", "play", "monitor", "settings", "doom", "mines", "tetris", "solitaire", "chess", "calendar", "calc", "clock", "notes", "glyphs", "guide", "compare", "inspect", "maps", "storage", "read", "browse", "paint", "wallpaper", "screenshot", "record", "bridge", "update"}
EMBEDDED :: 2

// Something to compile and then link. What the tools say goes to a file, so that no two speak at once.
Job :: struct {
	name:    string,
	compile: []string,
	link:    []string,
	to:      string, // what comes out
	program: bool,
	after:   int, // so many jobs from the front have to be done first
	stage:   enum {Waits, Compiles, Links, Done, Failed},
	process: os.Process,
	began:   time.Tick,
	said:    string,
}

build_kernel :: proc(debug := false) {
	host_check_build()
	if !os.exists(PUBLIC_FILE) {
		key_open(stays = false)
	}
	run({NASM, "-f", "win64", "kernel/arch/arch.asm", "-o", "build/arch.obj"})
	vet := vet_packages()
	jobs: [dynamic]Job
	for name in PROGRAMS {
		append(&jobs, program_job(name, "userspace/programs", vet))
	}
	append(&jobs, Job{
		name    = "kernel",
		compile = concat({"odin", "build", "kernel", "-out:" + KERNEL_OBJ}, FLAGS, {vet}, {"-debug"} if debug else {"-o:speed"}),
		link    = concat({
			LLD_LINK, "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
			"/debug", "/pdb:build/kernel.pdb", "/map:" + KERNEL_MAP,
			"/out:" + EFI, KERNEL_OBJ, "build/arch.obj",
		}),
		to      = EFI,
		after   = EMBEDDED,
	})
	fmt.printfln("Building %d programs and the kernel", len(PROGRAMS))
	jobs_run(jobs[:])
}

// The address is the first that is not the kernel's, and the stack is all it will ever have.
program_job :: proc(name, folder, vet: string) -> Job {
	object, path := fmt.tprintf("build/%s.obj", name), fmt.tprintf("build/%s.exe", name)
	return {
		name    = name,
		compile = concat({"odin", "build", fmt.tprintf("%s/%s", folder, name), fmt.tprintf("-out:%s", object)}, FLAGS, {vet, "-o:speed"}),
		link    = concat({
			LLD_LINK, "/subsystem:native", "/entry:program_main", "/nodefaultlib", "/fixed",
			"/base:0x400000000000", "/stack:0x40000", fmt.tprintf("/out:%s", path), object,
		}),
		to      = path,
		program = true,
	}
}

// Runs all jobs at once, and says of each when it is done, how long it took and how large it is.
jobs_run :: proc(jobs: []Job) {
	done, failed := 0, 0
	for busy := true; busy; {
		busy = false
		for &j in jobs {
			switch j.stage {
			case .Done, .Failed:
			case .Waits:
				ready := failed == 0 // or it would only add to the errors
				for other in jobs[:j.after] {
					ready &&= other.stage == .Done
				}
				if ready {
					j.stage, j.began = .Compiles, time.tick_now()
					job_start(&j, j.compile)
				}
				busy ||= failed == 0
			case .Compiles, .Links:
				busy = true
				state, err := os.process_wait(j.process, 0)
				if err == .Timeout {
					continue
				}
				said := job_said(j)
				j.said = strings.concatenate({j.said, string(read_file(said))})
				os.remove(said)
				if err != nil || state.exit_code != 0 {
					j.stage = .Failed
					failed += 1
				} else if j.stage == .Compiles {
					j.stage = .Links
					job_start(&j, j.link)
				} else {
					j.stage = .Done
					done += 1
					image := read_file(j.to)
					if j.program { // its name goes where the kernel looks for one. docs/abi.md, 5
						copy(image[0x28:][:16], j.name)
						write_file(j.to, image)
					}
					seconds := time.duration_seconds(time.tick_since(j.began))
					fmt.printfln("  [%2d/%d] %-10s %5.1f s %5d KiB", done, len(jobs), j.name, seconds, (len(image) + 1023) / 1024)
				}
			}
		}
		time.sleep(2 * time.Millisecond)
	}
	names: [dynamic]string
	for j, i in jobs {
		if j.stage == .Failed {
			append(&names, j.name)
		}
		fresh := j.said != ""
		for other in jobs[:i] {
			fresh &&= other.said != j.said // an error in a library comes from all that use it
		}
		if fresh {
			fmt.eprint(j.said)
		}
	}
	if failed > 0 {
		fail("%d of %d did not build: %s", failed, len(jobs), strings.join(names[:], ", "))
	}
}

job_start :: proc(j: ^Job, command: []string) {
	path := job_said(j^)
	said, err := os.open(path, {.Write, .Create, .Trunc, .Inheritable})
	if err != nil {
		fail("cannot write %s: %v", path, err)
	}
	defer os.close(said)
	if j.process, err = os.process_start({command = command, stdin = os.stdin, stdout = said, stderr = said}); err != nil {
		fail("cannot run '%s': %v", command[0], err)
	}
}

job_said :: proc(j: Job) -> string {
	return fmt.tprintf("build/%s.txt", j.name)
}

// A program of its own, to be taken into the system by disk or network. docs/program.md
app_build :: proc(folder: string) {
	path := strings.trim_right(folder, "/\\")
	at := strings.last_index_any(path, "/\\")
	if name := path[at + 1:]; name != "" && os.is_dir(path) {
		host_check_build()
		jobs_run({program_job(name, path[:at] if at > 0 else "/" if at == 0 else ".", vet_packages())})
		fmt.printfln("Built build/%s.exe", name)
	} else {
		fail("app needs the folder of a program")
	}
}

build_image :: proc(key: ^Signing_Key, stays: bool) {
	began := time.tick_now()
	// Under another name first, so that nobody ever finds half of one.
	NEW :: SYSTEM_IMAGE + ".new"
	write_image(NEW, system_tree(key, stays, nil))
	if err := os.rename(NEW, SYSTEM_IMAGE); err != nil {
		fail("cannot replace %s, perhaps because something has it open: %v", SYSTEM_IMAGE, err)
	}
	fmt.printfln("Signed and packed %s in %.1f s", SYSTEM_IMAGE, time.duration_seconds(time.tick_since(began)))
}

// All files of the volume that the machine starts from, with their signed list. `firmware` is for devices that
// have none of their own, or nil.
system_tree :: proc(key: ^Signing_Key, stays: bool, firmware: []Node) -> []Node {
	programs: [dynamic]Node
	names := PROGRAMS
	for name in names[EMBEDDED:] {
		append(&programs, Node{
			name = fmt.tprintf("%s.EXE", strings.to_upper(name)),
			data = read_file(fmt.tprintf("build/%s.exe", name)),
		})
	}
	append(&programs,
		Node{name = "FONT.TTF", data = read_file("userspace/lib/font/JetBrainsMono-Regular.ttf")},
		Node{name = "SANS.TTF", data = read_file("userspace/lib/font/LiberationSans-Regular.ttf")},
		Node{name = "SERIF.TTF", data = read_file("userspace/lib/font/LiberationSerif-Regular.ttf")},
		Node{name = "SANSBOLD.TTF", data = read_file("userspace/lib/font/LiberationSans-Bold.ttf")},
		Node{name = "SERIFBLD.TTF", data = read_file("userspace/lib/font/LiberationSerif-Bold.ttf")},
	)
	wallpapers := []Node{
		{name = "VALKNUT.SVG", data = read_file("meta/samples/valknut.svg")},
		{name = "DEFAULT.PNG", data = wallpaper_png()},
		{name = "AURORA.PNG", data = read_file("meta/samples/aurora.png")},
	}
	music := []Node{
		{name = "VALKYRIES.FLAC", data = read_file("meta/samples/valkyries.flac")},
		{name = "GOTTERDAMMERUNG.FLAC", data = read_file("meta/samples/gotterdammerung.flac")},
		{name = "HORN.WAV", data = read_file("meta/samples/horn.wav")},
		{name = "WAGNER.M3U", data = read_file("meta/samples/wagner.m3u")},
	}
	videos := []Node{
		{name = "GOTTERDAMMERUNG.MKV", data = read_file("meta/samples/gotterdammerung.mkv")},
	}
	tree: [dynamic]Node
	append(&tree,
		Node{name = "PROGRAMS", children = programs[:]},
		Node{name = "WALLPAPERS", children = slice.clone(wallpapers)},
		Node{name = "MUSIC", children = slice.clone(music)},
		Node{name = "VIDEOS", children = slice.clone(videos)},
	)
	if firmware != nil {
		append(&tree, Node{name = "FIRMWARE", children = firmware})
	}
	boot := slice.clone([]Node{{name = "BOOTX64.EFI", data = read_file(EFI)}})
	append(&tree, Node{name = "EFI", children = slice.clone([]Node{{name = "BOOT", children = boot}})})
	append(&programs, Node{name = "MANIFEST", data = manifest_make(key, stays, tree[:])})
	tree[0].children = programs[:]
	return tree[:]
}
