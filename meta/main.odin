package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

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
  build      build the kernel and a bootable disk image (the default)
  app <dir>  build the program in a folder, as build/<name of the folder>.exe
  run        boot in QEMU, full screen (Ctrl+Alt+F toggles)
  debug      boot paused, waiting for a debugger on port 1234
  log        boot headless, tracing interrupts to build/qemu.log
             Behind these three:
    --rpc[=port]    let programs on this computer drive the machine, at 47110 or that port
    --files=<path>  use that disk instead of build/files.img, and make it if there is none
             Behind run only:
    --ephemeral     run what was built last, and forget all that is written to the disks;
                    any number of these can run at once, each with a port of its own
    --headless      no window and no sound; COM1 is here, where 'halt' powers off
  rpc [--port=<port>] <method> [json]
             send it a request; - reads the JSON from the input, and 'rpc describe'
             lists all there is
  rpc screenshot [f.png]
             save what is on its screen
  asm [sym]  disassemble the kernel, or symbols matching sym (needs LLVM)
  sym        print the kernel symbol map
  keygen     make a signing key that stays, build/lms.key, instead of a new one for each build
  roots <f>  remake the list of trusted authorities from a PEM bundle
  clean      delete all in build/ but the signing key and files.img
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
		key, stays := key_open()
		build_kernel()
		build_image(&key, stays)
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
		port := RPC_PORT
		if strings.has_prefix(argument, "--") {
			name, value := option_split(argument)
			if name != "--port" {
				fail("unknown option '%s'\n%s", argument, USAGE)
			}
			port, rest = port_read(value), rest[1:]
		}
		rpc(port, rest[0] if len(rest) > 0 else "", rest[1] if len(rest) > 1 else "")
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
PROGRAMS :: []string{"init", "fat", "exfat", "net", "audio", "wm", "terminal", "edit", "tools", "launcher", "files", "imgview", "play", "sysmon", "snake", "doom", "wallpaper", "screenshot", "bridge"}

build_kernel :: proc(debug := false) {
	host_check_build()
	if !os.exists(PUBLIC_FILE) {
		key_open()
	}
	fmt.println("Building programs...")
	build_programs(PROGRAMS)
	fmt.println("Building kernel...")
	run({NASM, "-f", "win64", "kernel/arch/arch.asm", "-o", "build/arch.obj"})
	run(concat({"odin", "build", "kernel", "-out:" + KERNEL_OBJ}, FLAGS, {vet_packages()}, {"-debug"} if debug else {"-o:speed"}))
	run({
		LLD_LINK, "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
		"/debug", "/pdb:build/kernel.pdb", "/map:" + KERNEL_MAP,
		"/out:" + EFI, KERNEL_OBJ, "build/arch.obj",
	})
	fmt.println("Built", EFI)
}

// The address is the first that is not the kernel's, and the stack is all it will ever have.
build_programs :: proc(names: []string, folder := "userspace/programs") {
	vet := vet_packages()
	compilers := make([]os.Process, len(names))
	for name, i in names {
		compilers[i] = start(concat({"odin", "build", fmt.tprintf("%s/%s", folder, name), fmt.tprintf("-out:build/%s.obj", name)}, FLAGS, {vet, "-o:speed"}))
	}
	good := true
	for p in compilers {
		good = finish(p) && good
	}
	if !good {
		fail("a program does not build")
	}
	for name in names {
		path := fmt.tprintf("build/%s.exe", name)
		run({
			LLD_LINK, "/subsystem:native", "/entry:program_main", "/nodefaultlib", "/fixed",
			"/base:0x400000000000", "/stack:0x40000",
			fmt.tprintf("/out:%s", path), fmt.tprintf("build/%s.obj", name),
		})
		// Its name goes where the kernel looks for one. docs/abi.md, 5
		image := read_file(path)
		copy(image[0x28:][:16], name)
		write_file(path, image)
	}
}

// A program of its own, to be taken into the system by disk or network. docs/program.md
app_build :: proc(folder: string) {
	path := strings.trim_right(folder, "/\\")
	at := strings.last_index_any(path, "/\\")
	if name := path[at + 1:]; name != "" && os.is_dir(path) {
		host_check_build()
		build_programs({name}, path[:at] if at > 0 else "/" if at == 0 else ".")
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
	programs: [dynamic]Node
	names := PROGRAMS
	for name in names[2:] {
		append(&programs, Node{
			name = fmt.tprintf("%s.EXE", strings.to_upper(name)),
			data = read_file(fmt.tprintf("build/%s.exe", name)),
		})
	}
	append(&programs, Node{name = "FONT.TTF", data = read_file("userspace/lib/font/JetBrainsMono-Regular.ttf")})
	wallpapers := []Node{
		{name = "DEFAULT.PNG", data = wallpaper_png()},
		{name = "CARINA.PNG", data = read_file("meta/samples/carina.png")},
	}
	music := []Node{
		{name = "SATIE.FLAC", data = read_file("meta/samples/satie.flac")},
	}
	list := manifest_make(key, stays, {
		{name = "PROGRAMS", children = programs[:]},
		{name = "WALLPAPERS", children = wallpapers},
		{name = "MUSIC", children = music},
	})
	append(&programs, Node{name = "MANIFEST", data = list})
	// Under another name first, so that nobody ever finds half of one.
	NEW :: SYSTEM_IMAGE + ".new"
	write_image(NEW, {
		{name = "EFI", children = {{name = "BOOT", children = {{name = "BOOTX64.EFI", data = read_file(EFI)}}}}},
		{name = "PROGRAMS", children = programs[:]},
		{name = "WALLPAPERS", children = wallpapers},
		{name = "MUSIC", children = music},
	})
	if err := os.rename(NEW, SYSTEM_IMAGE); err != nil {
		fail("cannot replace %s, perhaps because something has it open: %v", SYSTEM_IMAGE, err)
	}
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
}

options_read :: proc(args: []string, builds := false) -> (o: Options) {
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--rpc":                                         o.rpc = port_read(value) if value != "" else RPC_PORT
		case name == "--files" && value != "":                        o.files = value
		case arg == "--ephemeral" && !builds:                         o.ephemeral = true
		case arg == "--headless" && !builds:                          o.headless = true
		case:                                                         fail("unknown option '%s'\n%s", arg, USAGE)
		}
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
	files := o.files if o.files != "" else "build/empty.img" if o.ephemeral else FILES_IMAGE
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
		key, stays := key_open()
		build_kernel(debug)
		build_image(&key, stays)
	}
	files_image_make(files)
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
		"-netdev", "user,id=net", "-device", "virtio-net-pci,netdev=net,disable-legacy=on,iommu_platform=on",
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
		if err == nil && file.name != KEY_NAME && file.name != "files.img" && !strings.has_prefix(file.name, "meta-") { // this program, perhaps
			err = os.remove_all(file.fullpath)
		}
	}
	if err != nil {
		fail("cannot clean build: %v", err)
	}
}
