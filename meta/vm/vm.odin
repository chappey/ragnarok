package vm

import "core:fmt"
import "core:math/rand"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "../build"
import "../host"

// Runs the system in QEMU.

RPC_PORT :: 47110 // default port for --rpc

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
	return host.concat({"-display", "sdl,gl=on" if o.machine.gpu else "sdl,gl=off"}, WINDOW, more)
}

headless :: proc(o: Options) -> []string {
	return host.concat({"-display", "egl-headless" if o.machine.gpu else "none", "-serial", "stdio"}, SILENT)
}

// Newer versions of QEMU let devices past the IOMMU unless asked not to; older ones do not know the option. Each QEMU is
// asked once.
iommu_option :: proc(qemu: string) -> string {
	FILE   :: host.CACHE_DIR + "/.qemu-iommu"
	OPTION :: "amd-iommu,dma-remap=on"
	mark := build.file_mark(qemu) or_else ""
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
		host.write_file(FILE, transmute([]u8)fmt.tprintf("%s\n%s", mark, option))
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
	build:     build.Options,
}

options_read :: proc(args: []string, builds := false, profile := build.Profile.Release) -> (o: Options) {
	rest: []string
	o.build, rest = build.options_take(args, profile)
	for arg in rest {
		name, value := host.option_split(arg)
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
		case:                                                         host.fail("unknown option '%s'. 'help' lists them", arg)
		}
	}
	if o.ephemeral && (o.sign || o.build.given) {
		host.fail("--ephemeral runs what was built last, so there is nothing to build or to --sign")
	}
	if o.machine.no_net && o.forward != 0 {
		host.fail("without a network there is no port for --forward")
	}
	return
}

port_read :: proc(text: string) -> int {
	port, ok := strconv.parse_int(text, 10)
	if !ok || port < 1 || port > 65535 {
		host.fail("'%s' is not a port", text)
	}
	return port
}

port_free :: proc() -> int {
	FIRST, COUNT :: 20480, 1024 // our choice
	folder := build.shared_path("ports")
	if folder != "" && os.make_directory_all(folder) != nil && !os.is_dir(folder) {
		folder = ""
	}
	start := rand.int_max(COUNT)
	for i in 0 ..< COUNT {
		port := FIRST + (start + i) % COUNT
		if folder != "" && !host.hold(fmt.tprintf("%s/%d", folder, port)) {
			continue
		}
		if socket, err := net.listen_tcp({net.IP4_Loopback, port}); err == nil {
			net.close(socket)
			return port
		}
	}
	host.fail("cannot find a free port")
}

// QEMU keeps the code that it makes of ours in a buffer, takes all of its memory at once, and begins anew when it is full.
// Our choice: a desktop with large pages and eight programs takes 67 MiB.
CODE_BYTES :: 128 << 20

// Builds everything and returns the QEMU command line shared by all VM commands. An ephemeral machine only
// takes what is there.
prepare :: proc(o: Options) -> []string {
	qemu, firmware := host.find_qemu()
	files := o.files if o.files != "" else EMPTY_IMAGE if o.ephemeral else FILES_IMAGE
	if o.ephemeral {
		if !os.exists(build.SYSTEM_IMAGE) {
			host.fail("there is no %s yet; 'odin run meta' builds it", build.SYSTEM_IMAGE)
		}
		if o.files != "" && !os.exists(files) {
			host.fail("there is no %s", files)
		}
	} else {
		if host.is_written(files) {
			host.fail("another machine writes to %s; add --ephemeral, or --files=<path> for a disk of its own", files)
		}
		build.system_build(o.build, o.sign)
	}
	files_image_make(files)
	// Its own copy, so that the next build can replace the image while this machine runs.
	system := fmt.tprintf("%s/ragnarok.img", folder())
	host.image_write(system, host.read_file(build.SYSTEM_IMAGE), passing = true)
	rpc: []string
	if o.rpc != 0 {
		rpc = host.concat({
			"-chardev", fmt.tprintf("socket,id=rpc,host=127.0.0.1,port=%d,server=on,wait=off", o.rpc),
			"-device", "virtio-serial-pci,disable-legacy=on,iommu_platform=on", "-device", "virtconsole,chardev=rpc",
		})
	}
	network := "user,id=net"
	if o.forward != 0 {
		network = fmt.tprintf("%s,hostfwd=tcp:127.0.0.1:%d-:%d", network, o.forward, o.forward)
	}
	card := []string{"-netdev", network, "-device", "virtio-net-pci,netdev=net,disable-legacy=on,iommu_platform=on"}
	return host.concat({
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

run :: proc(o: Options, extra: ..[]string) {
	o := o
	o.machine.memory = o.machine.memory if o.machine.memory != 0 else MEMORY_RUN
	command_run(host.concat(prepare(o), host.concat(..extra)))
}

// What the machine of this process needs only while it runs.
folder :: proc() -> string {
	folder := fmt.tprintf("%s/vm-%d", host.CACHE_DIR, os.get_pid())
	os.make_directory_all(folder)
	return folder
}

command_run :: proc(command: []string) {
	start(command, os.stdin, os.stdout, os.stderr)
	good := host.finish(host.g_child)
	host.g_child = {}
	os.remove_all(folder())
	if !good {
		host.fail("QEMU failed")
	}
}

// QEMU puts what it is to forget into files, which it leaves behind on Windows. So they go to our folder.
start :: proc(command: []string, keys, screen, errors: ^os.File) {
	folder := folder()
	environment, env_err := os.environ(context.allocator)
	path, path_err := os.get_absolute_path(folder, context.allocator)
	if env_err != nil || path_err != nil {
		host.fail("cannot prepare %s", folder)
	}
	kept: [dynamic]string
	for variable in environment {
		name, _ := host.option_split(variable)
		if !strings.equal_fold(name, "TMP") && !strings.equal_fold(name, "TEMP") && !strings.equal_fold(name, "TMPDIR") {
			append(&kept, variable)
		}
	}
	append(&kept, fmt.tprintf("TMP=%s", path), fmt.tprintf("TEMP=%s", path), fmt.tprintf("TMPDIR=%s", path))
	err: os.Error
	if host.g_child, err = os.process_start({command = command, env = kept[:], stdin = keys, stdout = screen, stderr = errors}); err != nil {
		host.fail("cannot run '%s': %v", command[0], err)
	}
	host.tie(host.g_child) // so that it gives its place back with us
}

debug :: proc(o: Options) {
	command := prepare(o)
	fmt.println("QEMU paused at reset vector on gdbserver :1234 (COM1 on stdio).")
	fmt.println("Attach with LLDB:")
	fmt.println("  lldb -o 'target create " + build.EFI + "' -o 'gdb-remote localhost:1234'")
	fmt.println("  # Note ImageBase from COM1 [INFO] ImageBase=..., then slide PE sections:")
	fmt.println("  #   target modules load --file " + build.EFI + " --slide <ImageBase - 0x140000000>")
	fmt.println("Or GDB:")
	fmt.println("  gdb -ex 'target remote :1234'")
	command_run(host.concat(command, window(o, {"-s", "-S", "-no-reboot", "-serial", "stdio"})))
}
