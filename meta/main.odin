package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

// The one harness: odin run meta -- <command>

SYSTEM_IMAGE :: "build/ragnarok.img"
EFI        :: "build/BOOTX64.EFI"
KERNEL_OBJ :: "build/kernel.obj"
KERNEL_MAP :: "build/kernel.map"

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

// A window, and a sound card without a microphone that plays on the host's default output.
WINDOW :: []string{
	"-display", "sdl,gl=off",
	"-audiodev", "sdl,id=sound,out.frequency=48000", "-device", "intel-hda", "-device", "hda-output,audiodev=sound",
}

// The card is there all the same, so that programs find what they do on other machines.
HEADLESS :: []string{
	"-display", "none", "-serial", "stdio", "-audiodev", "none,id=sound", "-device", "intel-hda", "-device", "hda-output,audiodev=sound",
}

USAGE :: `Commands:
  build [--sign]
             build the kernel and a bootable disk image (the default)
  usb        make build/usb.img, to be written to a USB stick as it is; it has the system and a
             disk for files, and a machine that starts from it leaves its own disks alone
    --wifi-ssid=<name> [--wifi-pass-file=<path>]
                    the wireless network to connect to. With - the passphrase is asked for; --wifi-pass=<passphrase>
                    works too, but stays in the history of the shell
    --no-puppet-key leave out the key that lets this computer drive the machine. Without a network as well there is
                    nothing secret in the image, and both are set up on the screen of the machine
    --firmware=<path>
                    of the wireless card, if it is not at build/firmware/iwlwifi-8265-36.ucode
  app <dir>  build the program in a folder, as build/<name of the folder>.exe
  run        boot in QEMU, full screen (Ctrl+Alt+F toggles)
  debug      boot paused, waiting for a debugger on port 1234
  log        boot headless, tracing interrupts to build/qemu.log
             Behind these three:
    --rpc[=port]    let programs on this computer drive the machine, at 47110 or that port
    --files=<path>  use that disk instead of build/files.img, and make it if there is none
    --sign          sign with build/lms.key, so that 'deploy' can replace the system in that machine
             Behind run only:
    --ephemeral     run what was built last, and forget all that is written to the disks;
                    any number of these can run at once, each with a port of its own
    --forward=<port>
                    let programs on this computer connect to that port of the machine
    --headless      no window and no sound; COM1 is here, where 'halt' powers off
  rpc [--port=<port>] [--host=<ip> [--key=build/puppet.key]] <method> [json]
             send it a request, or, with --host, a machine on the network that has the same key; its port is
             47110 too; - reads the JSON from the input, and 'rpc describe'
             lists all there is
  pair [--key=build/puppet.key] [--show]
             ask for the key that a machine shows in its settings, and keep it for 'rpc' and 'deploy'; or show
             ours, to be typed there
  deploy [--host=<ip> [--key=build/puppet.key]] [--reboot] [--firmware=<path> | --no-firmware]
             build the system and put it on a machine that runs, in place of its own. It starts with it the next
             time, or, with --reboot, at once. The firmware is looked for as with 'usb', and a machine on the
             network gets no system without it unless you say so
  rpc screenshot [f.png [x,y,w,h]]
             save what is on its screen, or a part of it
  mesh <command>
             be part of a mesh of machines that know each other by their keys, with build/mesh/mesh.ini, or
             another folder with --dir=<folder>. A path there begins with a volume, such as 1:/notes
    keygen [--name=<name>]          make the key of this computer, and say what others put into their lists
    hub [--listen=:47111] [--peers=<file>]
                                    be the one that others connect to, and through which they reach each other
    status                          who is there, since when, and how it is reached
    rpc --peer=<name> <method> [json]
    deploy --peer=<name> [--reboot] as the commands of that name do
    ls | get | put | mkdir | rm --peer=<name> <path> [<path>]
                                    list, bring, take there, make a folder, remove
    cpu --peer=<name> [--input] <tool> [arguments]
                                    run a line of tools there; --input gives it what comes in here
             All but the first two take --hub=<host:port> instead of the hub in the list, and those with a
             --peer take --at=<host:port> to reach it without one
  asm [sym]  disassemble the kernel, or symbols matching sym (needs LLVM)
  sym        print the kernel symbol map
  keygen     make the signing key that stays, build/lms.key: for 'usb', 'deploy' and --sign. All else is
             signed with a key for just that build, as this one has only 1024 signatures
  roots <f>  remake the list of trusted authorities from a PEM bundle
  clean      delete all in build/ but the keys, the firmware and files.img
  --reset-files
             delete build/files.img WITH ALL FILES ON IT, and make a new one with the samples
`

main :: proc() {
	context.allocator = context.temp_allocator // short-lived process: never free
	if err := os.set_working_directory(#directory + "/.."); err != nil {
		fail("cannot enter the repository root: %v", err)
	}
	os.make_directory_all("build")
	host_step_aside()

	command := os.args[1] if len(os.args) > 1 else "build"
	argument := os.args[2] if len(os.args) > 2 else ""
	rest := os.args[min(len(os.args), 2):]
	switch command {
	case "build":
		stays := argument == "--sign"
		if argument != "" && !stays {
			fail("unknown option '%s'\n%s", argument, USAGE)
		}
		key := key_open(stays)
		build_kernel()
		build_image(&key, stays)
		if os.exists(FILES_IMAGE) && !host_is_written(FILES_IMAGE) {
			samples_bring(FILES_IMAGE)
		}
	case "--reset-files":
		files_image_reset()
	case "usb":
		usb_image_make(rest)
	case "app":
		app_build(argument)
	case "run":
		o := options_read(rest)
		vm(o, HEADLESS if o.headless else concat(WINDOW, {"-full-screen", "-serial", "none"}))
	case "debug":
		debug(options_read(rest, builds = true))
	case "log":
		vm(options_read(rest, builds = true), {"-d", "int,cpu_reset", "-D", "build/qemu.log", "-no-reboot", "-display", "none", "-serial", "stdio"})
	case "rpc":
		to: Rpc_Target
		to, rest = rpc_target_read(rest)
		if len(rest) > 0 && strings.has_prefix(rest[0], "--") {
			fail("unknown option '%s'\n%s", rest[0], USAGE)
		}
		rpc(to, rest[0] if len(rest) > 0 else "", rest[1] if len(rest) > 1 else "", rest[2] if len(rest) > 2 else "")
	case "pair":
		pair(rest)
	case "mesh":
		mesh_command(rest)
	case "deploy":
		deploy(rest)
	case "asm":
		asm_dump(argument)
	case "sym":
		sym_dump()
	case "keygen":
		key_make()
	case "roots":
		roots_make(argument)
	case "clean":
		clean()
	case "help":
		fmt.print(USAGE)
	case:
		fail("unknown command '%s'\n%s", command, USAGE)
	}
}

fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprint("Error: ")
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

start :: proc(command: []string, environment: []string = nil) -> os.Process {
	p, err := os.process_start({command = command, env = environment, stdin = os.stdin, stdout = os.stdout, stderr = os.stderr})
	if err != nil {
		fail("cannot run '%s': %v", command[0], err)
	}
	return p
}

finish :: proc(p: os.Process) -> bool {
	state, err := os.process_wait(p)
	return err == nil && state.exit_code == 0
}

run :: proc(command: []string) {
	if !finish(start(command)) {
		fail("'%s' failed", command[0])
	}
}

concat :: proc(parts: ..[]string) -> []string {
	all: [dynamic]string
	for p in parts {
		append(&all, ..p)
	}
	return all[:]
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

read_file :: proc(path: string) -> []u8 {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", path, err)
	}
	return data
}

write_file :: proc(path: string, data: []u8) {
	if err := os.write_entire_file(path, data); err != nil {
		fail("cannot write %s: %v", path, err)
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

// Newer versions of QEMU let devices past the IOMMU unless asked not to; older ones do not know the option.
iommu_option :: proc(qemu: string) -> string {
	_, stdout, stderr, _ := os.process_exec({command = {qemu, "-device", "amd-iommu,help"}}, context.allocator)
	known := strings.contains(string(stdout), "dma-remap") || strings.contains(string(stderr), "dma-remap")
	return "amd-iommu,dma-remap=on" if known else "amd-iommu"
}

// What stands behind a command that starts a machine.
Options :: struct {
	rpc:       int, // the port, or 0
	files:     string,
	ephemeral: bool,
	headless:  bool,
	sign:      bool, // with the key that stays
	forward:   int, // a port of the machine that this computer can connect to, or 0
}

options_read :: proc(args: []string, builds := false) -> (o: Options) {
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--rpc":                                         o.rpc = port_read(value) if value != "" else RPC_PORT
		case name == "--files" && value != "":                        o.files = value
		case name == "--forward":                                     o.forward = port_read(value)
		case arg == "--ephemeral" && !builds:                         o.ephemeral = true
		case arg == "--headless" && !builds:                          o.headless = true
		case arg == "--sign":                                         o.sign = true
		case:                                                         fail("unknown option '%s'\n%s", arg, USAGE)
		}
	}
	if o.sign && o.ephemeral {
		fail("--ephemeral runs what was built last, so there is nothing to --sign")
	}
	return
}

option_split :: proc(arg: string) -> (name, value: string) {
	at := strings.index_byte(arg, '=')
	return arg if at < 0 else arg[:at], "" if at < 0 else arg[at + 1:]
}

port_read :: proc(text: string) -> int {
	port, ok := strconv.parse_int(text, 10)
	if !ok || port < 1 || port > 65535 {
		fail("'%s' is not a port", text)
	}
	return port
}

// Builds everything and returns the QEMU command line shared by all VM commands. An ephemeral machine only
// takes what is there.
prepare_vm :: proc(o: Options, debug := false) -> []string {
	qemu, firmware := host_find_qemu()
	files := o.files if o.files != "" else EMPTY_IMAGE if o.ephemeral else FILES_IMAGE
	if o.ephemeral {
		if !os.exists(SYSTEM_IMAGE) {
			fail("there is no %s yet; 'odin run meta' builds it", SYSTEM_IMAGE)
		}
		if o.files != "" && !os.exists(files) {
			fail("there is no %s", files)
		}
	} else {
		if host_is_written(files) {
			fail("another machine writes to %s; add --ephemeral, or --files=<path> for a disk of its own", files)
		}
		key := key_open(o.sign)
		build_kernel(debug)
		build_image(&key, o.sign)
	}
	if files == EMPTY_IMAGE {
		empty_image_make()
	} else if !o.ephemeral { // which only reads it
		files_image_open(files)
	}
	// Its own copy, so that the next build can replace the image while this machine runs.
	system := fmt.tprintf("%s/ragnarok.img", vm_folder())
	if err := os.copy_file(system, SYSTEM_IMAGE); err != nil {
		fail("cannot copy %s: %v", SYSTEM_IMAGE, err)
	}
	rpc: []string
	if o.rpc != 0 {
		rpc = concat({
			"-chardev", fmt.tprintf("socket,id=rpc,host=127.0.0.1,port=%d,server=on,wait=off", o.rpc),
			"-device", "virtio-serial-pci,disable-legacy=on,iommu_platform=on", "-device", "virtconsole,chardev=rpc",
		})
	}
	network := "user,id=net"
	if o.forward != 0 {
		network = fmt.tprintf("%s,hostfwd=tcp:127.0.0.1:%d-:%d", network, o.forward, o.forward)
	}
	return concat({
		qemu, "-M", "q35", "-accel", "tcg", "-cpu", "max", "-m", "512M",
		"-smp", "4",
		"-device", iommu_option(qemu),
		"-nodefaults", "-device", "virtio-vga,disable-legacy=on,iommu_platform=on", "-boot", "menu=off",
		"-drive", fmt.tprintf("if=pflash,format=raw,readonly=on,file=%s", firmware),
		"-drive", fmt.tprintf("if=none,id=disk,format=raw,snapshot=on,file=%s", system),
		"-device", "nvme,serial=RAGNAROK0,drive=disk,bootindex=1,mqes=31",
		"-drive", fmt.tprintf("if=none,id=files,format=raw,snapshot=%s,file=%s", "on" if o.ephemeral else "off", strings.join(strings.split(files, ","), ",,")),
		"-device", "nvme,serial=RAGNAROK1,drive=files,mqes=31",
		"-device", "qemu-xhci,id=xhci",
		"-device", "usb-kbd,bus=xhci.0",
		"-device", "usb-mouse,bus=xhci.0",
		"-netdev", network, "-device", "virtio-net-pci,netdev=net,disable-legacy=on,iommu_platform=on",
	}, rpc)
}

vm :: proc(o: Options, extra: ..[]string) {
	vm_run(concat(prepare_vm(o), concat(..extra)))
}

// What the machine of this process needs only while it runs.
vm_folder :: proc() -> string {
	folder := fmt.tprintf("build/vm-%d", os.get_pid())
	os.make_directory_all(folder)
	return folder
}

// QEMU puts what it is to forget into files, which it leaves behind on Windows. So they go to our folder.
vm_run :: proc(command: []string) {
	folder := vm_folder()
	environment, env_err := os.environ(context.allocator)
	path, path_err := os.get_absolute_path(folder, context.allocator)
	if env_err != nil || path_err != nil {
		fail("cannot prepare %s", folder)
	}
	kept: [dynamic]string
	for variable in environment {
		name, _ := option_split(variable)
		if !strings.equal_fold(name, "TMP") && !strings.equal_fold(name, "TEMP") && !strings.equal_fold(name, "TMPDIR") {
			append(&kept, variable)
		}
	}
	append(&kept, fmt.tprintf("TMP=%s", path), fmt.tprintf("TEMP=%s", path), fmt.tprintf("TMPDIR=%s", path))
	qemu := start(command, kept[:])
	fmt.printfln("QEMU is process %d", qemu.pid)
	good := finish(qemu)
	os.remove_all(folder)
	if !good {
		fail("QEMU failed")
	}
}

debug :: proc(o: Options) {
	command := prepare_vm(o, debug = true)
	fmt.println("QEMU paused at reset vector on gdbserver :1234 (COM1 on stdio).")
	fmt.println("Attach with LLDB:")
	fmt.println("  lldb -o 'target create " + EFI + "' -o 'gdb-remote localhost:1234'")
	fmt.println("  # Note ImageBase from COM1 [INFO] ImageBase=..., then slide PE sections:")
	fmt.println("  #   target modules load --file " + EFI + " --slide <ImageBase - 0x140000000>")
	fmt.println("Or GDB:")
	fmt.println("  gdb -ex 'target remote :1234'")
	vm_run(concat(command, WINDOW, {"-s", "-S", "-no-reboot", "-serial", "stdio"}))
}

asm_dump :: proc(symbol: string) {
	if !os.exists(KERNEL_OBJ) {
		build_kernel()
	}
	// The object files keep the symbol names that the linked image drops
	state, stdout, stderr, exec_err := os.process_exec(
		{command = {"llvm-objdump", "-d", "-M", "intel", KERNEL_OBJ, "build/arch.obj"}},
		context.allocator,
	)
	if exec_err != nil {
		fail("cannot run llvm-objdump (LLVM must be on PATH): %v", exec_err)
	}
	if state.exit_code != 0 {
		fail("%s", string(stderr))
	}
	listing := string(stdout)
	if symbol == "" {
		write_file("build/kernel.asm", stdout)
		fmt.println("Wrote build/kernel.asm")
		return
	}
	printing := false
	for line in strings.split_lines_iterator(&listing) {
		if strings.has_suffix(line, ">:") {
			printing = strings.contains(line, symbol)
		}
		if printing {
			fmt.println(line)
		}
	}
}

sym_dump :: proc() {
	if !os.exists(KERNEL_MAP) {
		build_kernel()
	}
	os.write(os.stdout, read_file(KERNEL_MAP))
}

clean :: proc() {
	files, err := os.read_all_directory_by_path("build", context.allocator)
	for file in files {
		if err == nil && file.name != KEY_NAME && file.name != PUPPET_NAME && file.name != MESH_NAME && file.name != "firmware" && !strings.has_prefix(file.name, "files.img") && !strings.has_prefix(file.name, "meta-") { // this program, perhaps
			err = os.remove_all(file.fullpath)
		}
	}
	if err != nil {
		fail("cannot clean build: %v", err)
	}
}
