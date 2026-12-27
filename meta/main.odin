package meta

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

// The one harness: odin run meta -- <command>

BUILD_DIR    :: "build"
PROGRAMS_DIR :: BUILD_DIR + "/programs"
CACHE_DIR    :: BUILD_DIR + "/cache"

SYSTEM_IMAGE :: BUILD_DIR + "/ragnarok.img"
EFI          :: CACHE_DIR + "/BOOTX64.EFI"
KERNEL_OBJ   :: CACHE_DIR + "/kernel.obj"
KERNEL_MAP   :: CACHE_DIR + "/kernel.map"

// A window, and a sound card without a microphone that plays on the host's default output. QEMU empties the card's buffer
// every millisecond and not every 10, or it throws much of the sound away. Drivers 9.5
WINDOW :: []string{
	"-audiodev", "sdl,id=sound,out.frequency=48000,timer-period=1000", "-device", "intel-hda", "-device", "hda-output,audiodev=sound",
}

// The card is there all the same, so that programs find what they do on other machines.
HEADLESS :: []string{
	"-serial", "stdio", "-audiodev", "none,id=sound", "-device", "intel-hda", "-device", "hda-output,audiodev=sound",
}

// A card that draws in 3D needs a display that has OpenGL, also when nobody sees it.
window :: proc(o: Options, more: []string) -> []string {
	return concat({"-display", "sdl,gl=on" if o.machine.gpu else "sdl,gl=off"}, WINDOW, more)
}

headless :: proc(o: Options) -> []string {
	return concat({"-display", "egl-headless" if o.machine.gpu else "none"}, HEADLESS)
}

USAGE :: `Commands:
  build [<target>...] [--sign]
             build the kernel and a bootable disk image (the default), but only what has changed; or only some
             programs, or 'kernel', and no image
             All commands that build also take:
    --fast          compile without much optimizing: the whole system in a few seconds. It runs slower
    --release       optimize for speed, which is what they do if nothing is said, but for 'debug'
    --debug         for a debugger: lines in the kernel, and a build/programs/<name>.sym with them for each program
    -j<n>           compile so many at once, or --jobs=<n>; if not: one less than there are processors, up to 8.
                    With 'ready' and 'test --vm' also so many machines
    --rebuild       build all of it anew, or --force
    --all           also the programs that are put away
  check      have the compiler look at everything, also at this program for Windows and Linux, without building
  test [<part of a name>]
             run the tests of the libraries in tests/ on this computer, or only some
  test --vm [<scenario>...] [--times=<n>] [--rpc=<port>] [--ephemeral]
             build the system, or with --ephemeral take what was built last, and start a machine without a window for
             each file in tests/vm/, all at once. Each does what its file says, and turns itself off. A scenario is the
             path of such a file, wherever it is, or a part of the name of one of ours; meta/scenario.odin says what
             can stand in one. --times starts that many machines, which share the scenarios out. --rpc is the port of
             the first, and the others have those behind it
  ready      all that a commit needs: check, test, build, start four machines at once with the scenarios, and run the
             suites of conform whose subject is another one than on master, if they are there
  conform web [<part of a path>] [--failures] [--update]
             run web-platform-tests, which are not in the repository, against the pages of 'browse', and say what got
             worse; with a part of a path only those. --failures lists all that do not pass, and --update keeps what
             came out. --suite=<folder> says where they are, and -j<n> how many programs run them, or 4
    --show          draw the one test that is named, and its reference, into build/conform-web
  conform dom [<part of a path>] [--failures] [--update]
             the same for the scripts of a page: the tests that judge themselves with testharness.js, in lib:dom.
             They have a table and a list of their own, and --failures lists all tests of a file that is alone
  conform js [<part of a path>] [-j<n>] [--suite=<folder>] [--update]
             run test262, the tests of ECMAScript, in lib:js, or only some of them, and say what got worse since
             meta/conform_js/baseline.txt; --update writes that anew. The suite has to be in
             ../../thirdparty/test262 or that folder, and 4 run at once if nothing is said
  sites [<part of a name>...] [--no-scripts]
             open the real sites of meta/sites.txt in 'browse', each in a machine of its own, and say which show what they
             should, after how long, and with how many errors in their scripts. It needs the internet, and is no test:
             it shows what to do next. build/sites has pictures and reports
  addr <hex> [--base=<hex> | --program=<name>]
             say which line of the kernel is at an address: the RIP or OFF of a panic, with its BASE for a RIP; or
             which procedure of that program, from the RIP or the callers in the log
  doctor     look whether this computer has all that the other commands need
  usb        make build/usb.img, to be written to a USB stick as it is; it has the system and a
             disk for files, and a machine that starts from it leaves its own disks alone
    --wifi-ssid=<name> [--wifi-pass-file=<path>]
                    the wireless network to connect to. With - the passphrase is asked for; --wifi-pass=<passphrase>
                    works too, but stays in the history of the shell
    --no-puppet-key leave out the key that lets this computer drive the machine. Without a network as well there is
                    nothing secret in the image, and both are set up on the screen of the machine
    --firmware=<path>
                    of the wireless card, if it is not at build/firmware/iwlwifi-8265-36.ucode
  usb --list show the disks on USB, and how to write the image to one; it never writes to any itself
  app <dir>  build the program in a folder, as build/programs/<name of the folder>.exe
  run        boot in QEMU, full screen (Ctrl+Alt+F toggles)
  debug      boot paused, waiting for a debugger on port 1234
  log        boot headless, tracing interrupts to build/qemu.log
             Behind these three:
    --rpc[=port]    let programs on this computer drive the machine, at 47110 or that port; auto finds a free one
    --files=<path>  use that disk instead of build/files.img, and make it if there is none
    --sign          sign with build/lms.key, so that 'deploy' can replace the system in that machine
             And, also with test --vm and at the top of a scenario:
    --memory=<size> such as 256M or 4G. If not said, run has 2G and tests have 512M
    --cores=<n>     if not 4
    --screens=<n>   monitors, or their sizes, such as 1920x1080+1024x768
    --no-net        no network card
    --gpu           a graphics card that draws in 3D, on the one of this computer
    --clock=<time>  what its clock says at the start, in UTC, such as 2026-03-29T00:59:30. With a network card it may
                    soon be set right again
    --disk=<name>[,size=64M][,volumes=ours+exfat+fat][,table=mbr][,free=<size>][,rate=<size>][,nvme][,warns=<n>]
                    one more disk on USB, up to 4, made for this machine only: with these volumes side by side, of
                    which only ours can be written to; with a file on those that leaves only so much free; and no
                    faster than so many bytes a second. One with warns= is on NVMe and says that it is ill: 1 no spare
                    blocks, 2 too hot, 4 failing, 8 takes no writes, 16 a cache without power
    --disk=<path>[,rate=<size>][,nvme]
                    a disk that is there. It is written to, or copied first with --ephemeral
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
  deploy [--host=<ip> [--key=build/puppet.key]] [--reboot] [--full] [--firmware=<path> | --no-firmware]
             build the system and put it on a machine that runs, in place of its own. It starts with it the next
             time, or, with --reboot, at once. The firmware is looked for as with 'usb', and a machine on the
             network gets no system without it unless you say so. Only what has changed is sent, but with --full all
  rpc screenshot [f.png [x,y,w,h]]
             save what is on its screen, or a part of it
  rpc get <path there> <path here>
  rpc put <path here> <path there>
             bring a file of any size here, or take one there, where a path is such as 1:/notes/a.txt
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
  unicode <folder>
             remake what lib:unicode knows of characters from files of the Unicode Character Database
  zones <folder>
             remake the time zones of lib:time from the source of the tz database
  names <folder>
             remake what lib:url needs for names of sites in all languages; meta/names.odin says from which files
  clean      delete all in build/ but the keys, the firmware and files.img
  --reset-files
             delete build/files.img WITH ALL FILES ON IT, and make a new one with the samples
`

g_own_path: string // of this program, to start it once more

main :: proc() {
	context.allocator = context.temp_allocator // short-lived process: never free
	if err := os.set_working_directory(#directory + "/.."); err != nil {
		fail("cannot enter the repository root: %v", err)
	}
	os.make_directory_all(CACHE_DIR)
	os.make_directory_all(PROGRAMS_DIR)
	g_own_path = host_step_aside()

	command := os.args[1] if len(os.args) > 1 else "build"
	argument := os.args[2] if len(os.args) > 2 else ""
	rest := os.args[min(len(os.args), 2):]
	switch command {
	case "build":
		build(rest)
	case "--reset-files":
		files_image_reset()
	case "usb":
		usb_image_make(rest)
	case "app":
		app_build(rest)
	case "run":
		o := options_read(rest)
		vm(o, headless(o) if o.headless else window(o, {"-full-screen", "-serial", "none"}))
	case "debug":
		debug(options_read(rest, builds = true, profile = .Debug))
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
	case "check":
		check(rest)
	case "test":
		test(rest)
	case "ready":
		ready(rest)
	case "sites":
		sites(rest)
	case "conform":
		switch argument {
		case "web": conform_web(rest[1:])
		case "dom": conform_dom(rest[1:])
		case "js":  conform_js(rest[1:])
		case:       fail("there is no conform '%s'\n%s", argument, USAGE)
		}
	case "doctor":
		doctor()
	case "addr":
		addr(rest)
	case "asm":
		asm_dump(argument)
	case "sym":
		sym_dump()
	case "keygen":
		key_make()
	case "roots":
		roots_make(argument)
	case "unicode":
		unicode_make(argument)
	case "zones":
		zones_make(argument)
	case "names":
		names_make(argument)
	case "clean":
		clean()
	case "help":
		fmt.print(USAGE)
	case:
		fail("unknown command '%s'\n%s", command, USAGE)
	}
}

build :: proc(args: []string) {
	o, rest := build_options_take(args)
	signs := false
	targets: [dynamic]string
	for arg in rest {
		switch {
		case arg == "--sign":               signs = true
		case strings.has_prefix(arg, "-"):  fail("unknown option '%s'\n%s", arg, USAGE)
		case:                               append(&targets, arg)
		}
	}
	if len(targets) > 0 {
		if signs {
			fail("--sign is for the image, which has all targets in it")
		}
		build_targets(o, targets[:])
		fmt.printfln("%s is as it was; 'build' without names packs it", SYSTEM_IMAGE)
		return
	}
	system_build(o, signs)
	if os.exists(FILES_IMAGE) && !host_is_written(FILES_IMAGE) {
		samples_bring(FILES_IMAGE)
	}
}

fail :: proc(format: string, args: ..any) -> ! {
	if g_vm.pid != 0 { // nobody would ever end it
		_ = os.process_kill(g_vm)
		_, _ = os.process_wait(g_vm)
	}
	os.remove_all(fmt.tprintf("%s/vm-%d", CACHE_DIR, os.get_pid())) // if there is one
	fmt.eprint("Error: ")
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

start :: proc(command: []string) -> os.Process {
	p, err := os.process_start({command = command, stdin = os.stdin, stdout = os.stdout, stderr = os.stderr})
	if err != nil {
		fail("cannot run '%s': %v", command[0], err)
	}
	return p
}

// How to start a program that lies in our folder. By a relative path Windows may only look beside this program, which can be
// a copy in build/cache/: NoDefaultCurrentDirectoryInExePath in the environment does that.
program_path :: proc(path: string) -> string {
	absolute, err := os.get_absolute_path(path, context.allocator)
	return absolute if err == nil else path
}

finish :: proc(p: os.Process) -> bool {
	state, err := os.process_wait(p)
	return err == nil && state.exit_code == 0
}

concat :: proc(parts: ..[]string) -> []string {
	all: [dynamic]string
	for p in parts {
		append(&all, ..p)
	}
	return all[:]
}

// An image of a disk. What is zero is not written, as that is most of it: 100 of 128 MiB, for each machine that starts.
// `passing`: it is gone soon, so the system need not hurry to bring it to the disk.
image_write :: proc(path: string, image: []u8, passing := false) {
	CHUNK :: 64 << 10 // our choice, and what NTFS gives at once
	file, err := os.open(path, {.Write, .Create, .Trunc})
	if err == nil {
		host_file_thin(file, path, passing)
		err = os.truncate(file, i64(len(image)))
	}
	for at := 0; at < len(image) && err == nil; at += CHUNK {
		chunk := image[at:min(at + CHUNK, len(image))]
		if !mem.check_zero(chunk) {
			_, err = os.write_at(file, chunk, i64(at))
		}
	}
	os.close(file)
	if err != nil {
		fail("cannot write %s: %v", path, err)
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

// Newer versions of QEMU let devices past the IOMMU unless asked not to; older ones do not know the option. Each QEMU is
// asked once.
iommu_option :: proc(qemu: string) -> string {
	FILE   :: CACHE_DIR + "/.qemu-iommu"
	OPTION :: "amd-iommu,dma-remap=on"
	mark := file_mark(qemu) or_else ""
	there, err := os.read_entire_file(FILE, context.allocator)
	if err == nil && mark != "" {
		for option in ([]string{OPTION, "amd-iommu"}) {
			if string(there) == fmt.tprintf("%s\n%s", mark, option) {
				return option
			}
		}
	}
	state, stdout, stderr, exec_err := os.process_exec({command = {qemu, "-device", "amd-iommu,help"}}, context.allocator)
	known := strings.contains(string(stdout), "dma-remap") || strings.contains(string(stderr), "dma-remap")
	option := OPTION if known else "amd-iommu"
	if exec_err == nil && state.exit_code == 0 { // or this is no answer to keep
		write_file(FILE, transmute([]u8)fmt.tprintf("%s\n%s", mark, option))
	}
	return option
}

// What stands behind a command that starts a machine.
Options :: struct {
	rpc:       int, // the port, or 0
	files:     string,
	ephemeral: bool,
	headless:  bool,
	sign:      bool, // with the key that stays
	forward:   int, // a port of the machine that this computer can connect to, or 0
	machine:   Machine_Options,
	build:     Build_Options,
}

options_read :: proc(args: []string, builds := false, profile := Profile.Release) -> (o: Options) {
	rest: []string
	o.build, rest = build_options_take(args, profile)
	for arg in rest {
		name, value := option_split(arg)
		switch {
		case arg == "--rpc=auto":
			o.rpc = port_free()
			fmt.printfln("The machine is at port %d: 'rpc --port=%d'", o.rpc, o.rpc)
		case name == "--rpc":                                         o.rpc = port_read(value) if value != "" else RPC_PORT
		case name == "--files" && value != "":                        o.files = value
		case name == "--forward":                                     o.forward = port_read(value)
		case arg == "--ephemeral" && !builds:                         o.ephemeral = true
		case arg == "--headless" && !builds:                          o.headless = true
		case arg == "--sign":                                         o.sign = true
		case machine_option_read(&o.machine, arg):
		case:                                                         fail("unknown option '%s'\n%s", arg, USAGE)
		}
	}
	if o.ephemeral && (o.sign || o.build.given) {
		fail("--ephemeral runs what was built last, so there is nothing to build or to --sign")
	}
	if o.machine.no_net && o.forward != 0 {
		fail("without a network there is no port for --forward")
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

// QEMU keeps the code that it makes of ours in a buffer, takes all of its memory at once, and begins anew when it is full.
// Our choice: a scenario that starts three times needs 102 MiB, and a desktop with large pages and eight programs 67.
CODE_BYTES :: 128 << 20
QEMU_BYTES :: CODE_BYTES + 256 << 20 // our choice: what it takes besides the memory of the machine

// Builds everything and returns the QEMU command line shared by all VM commands. An ephemeral machine only
// takes what is there.
prepare_vm :: proc(o: Options) -> []string {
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
		system_build(o.build, o.sign)
	}
	if files == EMPTY_IMAGE {
		empty_image_make()
	} else if !o.ephemeral { // which only reads it
		files_image_open(files)
	}
	// Its own copy, so that the next build can replace the image while this machine runs.
	system := fmt.tprintf("%s/ragnarok.img", vm_folder())
	image_write(system, read_file(SYSTEM_IMAGE), passing = true)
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
	card := []string{"-netdev", network, "-device", "virtio-net-pci,netdev=net,disable-legacy=on,iommu_platform=on"}
	return concat({
		qemu, "-M", "q35", "-accel", fmt.tprintf("tcg,tb-size=%d", CODE_BYTES >> 20), "-cpu", "max",
		"-device", iommu_option(qemu),
		"-nodefaults", "-boot", "menu=off",
		"-drive", fmt.tprintf("if=pflash,format=raw,readonly=on,file=%s", firmware),
		"-drive", fmt.tprintf("if=none,id=disk,format=raw,snapshot=on,file=%s", system),
		"-device", "nvme,serial=RAGNAROK0,drive=disk,bootindex=1,mqes=31",
		"-drive", fmt.tprintf("if=none,id=files,format=raw,snapshot=%s,file=%s", "on" if o.ephemeral else "off", strings.join(strings.split(files, ","), ",,")),
		"-device", "nvme,serial=RAGNAROK1,drive=files,mqes=31",
		"-device", "qemu-xhci,id=xhci",
		"-device", "usb-kbd,bus=xhci.0",
		"-device", "usb-mouse,bus=xhci.0",
	}, machine_arguments(o.machine, o.ephemeral), {} if o.machine.no_net else card, rpc)
}

vm :: proc(o: Options, extra: ..[]string) {
	o := o
	o.machine.memory = o.machine.memory if o.machine.memory != 0 else MEMORY_RUN
	vm_run(concat(prepare_vm(o), concat(..extra)))
}

// What the machine of this process needs only while it runs.
vm_folder :: proc() -> string {
	folder := fmt.tprintf("%s/vm-%d", CACHE_DIR, os.get_pid())
	os.make_directory_all(folder)
	return folder
}

g_vm: os.Process // the machine that runs, if `fail` has to end it

vm_run :: proc(command: []string) {
	place_try(max(places_count() - PLACES_TESTS, 1))
	vm_start(command, os.stdin, os.stdout, os.stderr)
	fmt.printfln(PLACE_HAS + " %d", g_vm.pid)
	good := finish(g_vm)
	g_vm = {}
	os.remove_all(vm_folder())
	if !good {
		fail("QEMU failed")
	}
}

// QEMU puts what it is to forget into files, which it leaves behind on Windows. So they go to our folder.
vm_start :: proc(command: []string, keys, screen, errors: ^os.File) {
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
	err: os.Error
	if g_vm, err = os.process_start({command = command, env = kept[:], stdin = keys, stdout = screen, stderr = errors}); err != nil {
		fail("cannot run '%s': %v", command[0], err)
	}
	host_tie(g_vm) // so that it gives its place back with us
}

debug :: proc(o: Options) {
	command := prepare_vm(o)
	fmt.println("QEMU paused at reset vector on gdbserver :1234 (COM1 on stdio).")
	fmt.println("Attach with LLDB:")
	fmt.println("  lldb -o 'target create " + EFI + "' -o 'gdb-remote localhost:1234'")
	fmt.println("  # Note ImageBase from COM1 [INFO] ImageBase=..., then slide PE sections:")
	fmt.println("  #   target modules load --file " + EFI + " --slide <ImageBase - 0x140000000>")
	fmt.println("Or GDB:")
	fmt.println("  gdb -ex 'target remote :1234'")
	vm_run(concat(command, window(o, {"-s", "-S", "-no-reboot", "-serial", "stdio"})))
}

asm_dump :: proc(symbol: string) {
	if !os.exists(KERNEL_OBJ) {
		o, _ := build_options_take(nil)
		build_targets(o, {KERNEL})
	}
	// The object files keep the symbol names that the linked image drops
	state, stdout, stderr, exec_err := os.process_exec(
		{command = {host_find_tool("llvm-objdump"), "-d", "-M", "intel", KERNEL_OBJ, CACHE_DIR + "/arch.obj"}},
		context.allocator,
	)
	if exec_err != nil {
		fail("cannot run llvm-objdump, which comes with LLVM: %v", exec_err)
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
		o, _ := build_options_take(nil)
		build_targets(o, {KERNEL})
	}
	os.write(os.stdout, read_file(KERNEL_MAP))
}

clean :: proc() {
	files, err := os.read_all_directory_by_path(BUILD_DIR, context.allocator)
	for file in files {
		if err != nil {
			break
		}
		switch {
		case file.name == KEY_NAME, file.name == PUPPET_NAME, file.name == MESH_NAME, file.name == "firmware",
			strings.has_prefix(file.name, "files.img"):
			continue
		case file.name == "cache":
			cached, cache_err := os.read_all_directory_by_path(file.fullpath, context.allocator)
			err = cache_err
			for entry in cached {
				if err == nil && !strings.has_prefix(entry.name, "meta-") { // this program, perhaps
					err = os.remove_all(entry.fullpath)
				}
			}
		case:
			err = os.remove_all(file.fullpath)
		}
	}
	if err != nil {
		fail("cannot clean build: %v", err)
	}
}
