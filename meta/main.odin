package meta

import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:net"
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
RPC_PORT     :: 47110 // default port for --rpc
MESH_NAME    :: "mesh" // kept by clean

// A window, and a sound card without a microphone that plays on the host's default output. QEMU empties the card's buffer
// every millisecond and not every 10, or it throws much of the sound away. Drivers 9.5
WINDOW :: []string{
	"-audiodev", "sdl,id=sound,out.frequency=48000,timer-period=1000", "-device", "intel-hda", "-device", "hda-output,audiodev=sound",
}

// The card is there all the same, so that programs find what they do on other machines.
SILENT :: []string{
	"-audiodev", "none,id=sound", "-device", "intel-hda", "-device", "hda-output,audiodev=sound",
}

// A card that draws in 3D needs a display that has OpenGL, also when nobody sees it.
window :: proc(o: Options, more: []string) -> []string {
	return concat({"-display", "sdl,gl=on" if o.machine.gpu else "sdl,gl=off"}, WINDOW, more)
}

headless :: proc(o: Options) -> []string {
	return concat({"-display", "egl-headless" if o.machine.gpu else "none", "-serial", "stdio"}, SILENT)
}

USAGE :: `Commands:
  build [<target>...] [--sign] [--firmware=<path>]
             build the kernel and a bootable disk image (the default), but only what has changed; or only some
             programs, or 'kernel', and no image
             All commands that build also take:
    --fast          compile without much optimizing: the whole system in a few seconds. It runs slower
    --release       optimize for speed, which is what they do if nothing is said, but for 'debug'
    --debug         for a debugger: lines in the kernel, and a build/programs/<name>.sym with them for each program
    -j<n>           compile so many at once, or --jobs=<n>; if not: one less than there are processors, up to 8
    --rebuild       build all of it anew, or --force
    --all           also the programs that are put away
  check      have the compiler look at everything, also at meta/ for Windows and Linux, without building
  self-test  build the system, boot it on 1 core and on 8, and have it go through the scripts in meta/self-test
    --script=<name> [--cores=<n>]
                    only that one, with what was built last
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
             Behind these two:
    --rpc[=port]    let programs on this computer drive the machine, at 47110 or that port; auto finds a free one
    --files=<path>  use that disk instead of build/files.img, and make it if there is none
    --sign          sign with build/lms.key, so that 'meta/ota -- deploy' can replace the system in that machine
    --memory=<size> such as 256M or 4G. If not said, 2G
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
  keygen     make the signing key that stays, build/lms.key: for 'usb', 'deploy' and --sign. All else is
             signed with a key for just that build, as this one has only 1024 signatures
  clean      delete all in build/ but the keys, the firmware and files.img
  --reset-files
             delete build/files.img WITH ALL FILES ON IT, and make a new one with the samples

Other tools:
  odin run meta/ota -- help   remote RPC, pairing, OTA deploy, and mesh networking
  odin run meta/gen -- help   one-time table generators (roots, unicode, zones, names)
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
	case "check":
		check(rest)
	case "self-test":
		self_test(rest)
	case "keygen":
		key_make()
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
	firmware := ""
	targets: [dynamic]string
	for arg in rest {
		name, value := option_split(arg)
		switch {
		case arg == "--sign":                     signs = true
		case name == "--firmware" && value != "": firmware = value
		case strings.has_prefix(arg, "-"):        fail("unknown option '%s'\n%s", arg, USAGE)
		case:                                     append(&targets, arg)
		}
	}
	if len(targets) > 0 {
		if signs || firmware != "" {
			fail("--sign and --firmware are for the image, which has all targets in it")
		}
		build_targets(o, targets[:])
		fmt.printfln("%s is as it was; 'build' without names packs it", SYSTEM_IMAGE)
		return
	}
	system_build(o, signs, firmware)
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

port_free :: proc() -> int {
	FIRST, COUNT :: 20480, 1024 // our choice
	folder := shared_path("ports")
	if folder != "" && os.make_directory_all(folder) != nil && !os.is_dir(folder) {
		folder = ""
	}
	start := rand.int_max(COUNT)
	for i in 0 ..< COUNT {
		port := FIRST + (start + i) % COUNT
		if folder != "" && !host_hold(fmt.tprintf("%s/%d", folder, port)) {
			continue
		}
		if socket, err := net.listen_tcp({net.IP4_Loopback, port}); err == nil {
			net.close(socket)
			return port
		}
	}
	fail("cannot find a free port")
}

// QEMU keeps the code that it makes of ours in a buffer, takes all of its memory at once, and begins anew when it is full.
// Our choice: a desktop with large pages and eight programs takes 67 MiB.
CODE_BYTES :: 128 << 20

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
	vm_start(command, os.stdin, os.stdout, os.stderr)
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
