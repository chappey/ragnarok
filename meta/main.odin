package meta

import "core:fmt"
import "core:os"
import "core:strings"

// The one harness: odin run meta -- <command>

EFI        :: "build/BOOTX64.EFI"
KERNEL_OBJ :: "build/kernel.obj"
KERNEL_MAP :: "build/kernel.map"

// For the kernel and the programs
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
	"-vet-packages:kernel,acpi,arch,audio,block,display,dsa,hda,input,interrupt,log,memory,nvme,pci,task,thread,uefi,usb,virtio,virtio_console,virtio_gpu,virtio_net,xhci,app,certificate,cipher,curve,diff,draw,flac,font,hash,image,inflate,json,kem,keys,line,lms,manifest,pattern,proto,sys,theme,tool,ui,edit,exfat,fat,init,net,terminal,tools,wm,files,imgview,play,launcher,sysmon,wallpaper,screenshot,bridge",
	"-vet-unused-procedures",
	"-strict-style",
}

// A window, and a sound card without a microphone that plays on the host's default output.
WINDOW :: []string{
	"-display", "sdl,gl=off",
	"-audiodev", "sdl,id=sound,out.frequency=48000", "-device", "intel-hda", "-device", "hda-output,audiodev=sound",
}

USAGE :: `Commands:
  build      build the kernel and a bootable disk image (the default)
  app <dir>  build the program in a folder, as build/<name of the folder>.exe
  run        boot in QEMU, full screen (Ctrl+Alt+F toggles)
  debug      boot paused, waiting for a debugger on port 1234
  log        boot headless, tracing interrupts to build/qemu.log
             With --rpc behind them, these three let programs on this computer
             drive the machine:
  rpc <method> [json]     send it a request; - reads the JSON from the input,
             and 'rpc describe' lists all there is
  rpc screenshot [f.png]  save what is on its screen
  asm [sym]  disassemble the kernel, or symbols matching sym (needs LLVM)
  sym        print the kernel symbol map
  keygen     make a signing key that stays, build/lms.key, instead of a new one for each build
  roots <f>  remake the list of trusted authorities from a PEM bundle
  clean      delete all in build/ but the signing key
`

main :: proc() {
	context.allocator = context.temp_allocator // short-lived process: never free
	if err := os.set_working_directory(#directory + "/.."); err != nil {
		fail("cannot enter the repository root: %v", err)
	}
	os.make_directory_all("build")

	command := os.args[1] if len(os.args) > 1 else "build"
	argument := os.args[2] if len(os.args) > 2 else ""
	switch command {
	case "build":
		key, stays := key_open()
		build_kernel()
		build_image(&key, stays)
	case "app":
		app_build(argument)
	case "run":
		vm(vm_options(argument), WINDOW, {"-full-screen", "-serial", "none"})
	case "debug":
		debug(vm_options(argument))
	case "log":
		vm(vm_options(argument), {"-d", "int,cpu_reset", "-D", "build/qemu.log", "-no-reboot", "-display", "none", "-serial", "stdio"})
	case "rpc":
		rpc(argument, os.args[3] if len(os.args) > 3 else "")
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

start :: proc(command: []string) -> os.Process {
	p, err := os.process_start({command = command, stdin = os.stdin, stdout = os.stdout, stderr = os.stderr})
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

// The first two are in the kernel's image, which has nothing else to start from; the others are on the
// disk.
PROGRAMS :: []string{"init", "fat", "exfat", "net", "audio", "wm", "terminal", "edit", "tools", "launcher", "files", "imgview", "play", "sysmon", "wallpaper", "screenshot", "bridge"}

build_kernel :: proc(debug := false) {
	host_check_build()
	if !os.exists(PUBLIC_FILE) {
		key_open()
	}
	fmt.println("Building programs...")
	build_programs(PROGRAMS)
	fmt.println("Building kernel...")
	run({NASM, "-f", "win64", "kernel/arch/arch.asm", "-o", "build/arch.obj"})
	run(concat({"odin", "build", "kernel", "-out:" + KERNEL_OBJ}, FLAGS, {"-debug"} if debug else {}))
	run({
		LLD_LINK, "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
		"/debug", "/pdb:build/kernel.pdb", "/map:" + KERNEL_MAP,
		"/out:" + EFI, KERNEL_OBJ, "build/arch.obj",
	})
	fmt.println("Built", EFI)
}

// The address is the first that is not the kernel's, and the stack is all it will ever have.
build_programs :: proc(names: []string, folder := "userspace/programs") {
	run({NASM, "-f", "win64", "userspace/lib/sys/sys.asm", "-o", "build/sys.obj"})
	compilers := make([]os.Process, len(names))
	for name, i in names {
		compilers[i] = start(concat({"odin", "build", fmt.tprintf("%s/%s", folder, name), fmt.tprintf("-out:build/%s.obj", name)}, FLAGS, {"-o:speed"}))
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
			"/base:0x400000000000", "/stack:0x8000",
			fmt.tprintf("/out:%s", path), fmt.tprintf("build/%s.obj", name), "build/sys.obj",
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
	wallpapers := []Node{{name = "DEFAULT.PNG", data = wallpaper_png()}}
	list := manifest_make(key, stays, {{name = "PROGRAMS", children = programs[:]}, {name = "WALLPAPERS", children = wallpapers}})
	append(&programs, Node{name = "MANIFEST", data = list})
	write_image("build/ragnarok.img", {
		{name = "EFI", children = {{name = "BOOT", children = {{name = "BOOTX64.EFI", data = read_file(EFI)}}}}},
		{name = "PROGRAMS", children = programs[:]},
		{name = "WALLPAPERS", children = wallpapers},
	})
}

// Newer versions of QEMU let devices past the IOMMU unless asked not to; older ones do not know the option.
iommu_option :: proc(qemu: string) -> string {
	_, stdout, stderr, _ := os.process_exec({command = {qemu, "-device", "amd-iommu,help"}}, context.allocator)
	known := strings.contains(string(stdout), "dma-remap") || strings.contains(string(stderr), "dma-remap")
	return "amd-iommu,dma-remap=on" if known else "amd-iommu"
}

// Builds everything and returns the QEMU command line shared by all VM commands.
prepare_vm :: proc(debug := false) -> []string {
	qemu, firmware := host_find_qemu()
	key, stays := key_open()
	build_kernel(debug)
	build_image(&key, stays)
	files_image_make()
	return concat({
		qemu, "-M", "q35", "-accel", "tcg", "-cpu", "max", "-m", "512M",
		"-smp", "4",
		"-device", iommu_option(qemu),
		"-nodefaults", "-device", "virtio-vga,disable-legacy=on,iommu_platform=on", "-boot", "menu=off",
		"-drive", fmt.tprintf("if=pflash,format=raw,readonly=on,file=%s", firmware),
		"-drive", "if=none,id=disk,format=raw,file=build/ragnarok.img",
		"-device", "nvme,serial=RAGNAROK0,drive=disk,bootindex=1,mqes=31",
		"-drive", "if=none,id=files,format=raw,file=" + FILES_IMAGE,
		"-device", "nvme,serial=RAGNAROK1,drive=files,mqes=31",
		"-device", "qemu-xhci,id=xhci",
		"-device", "usb-kbd,bus=xhci.0",
		"-device", "usb-mouse,bus=xhci.0",
		"-netdev", "user,id=net", "-device", "virtio-net-pci,netdev=net,disable-legacy=on,iommu_platform=on",
	})
}

vm :: proc(extra: ..[]string) {
	run(concat(prepare_vm(), concat(..extra)))
}

debug :: proc(options: []string) {
	command := prepare_vm(debug = true)
	fmt.println("QEMU paused at reset vector on gdbserver :1234 (COM1 on stdio).")
	fmt.println("Attach with LLDB:")
	fmt.println("  lldb -o 'target create " + EFI + "' -o 'gdb-remote localhost:1234'")
	fmt.println("  # Note ImageBase from COM1 [INFO] ImageBase=..., then slide PE sections:")
	fmt.println("  #   target modules load --file " + EFI + " --slide <ImageBase - 0x140000000>")
	fmt.println("Or GDB:")
	fmt.println("  gdb -ex 'target remote :1234'")
	run(concat(command, options, WINDOW, {"-s", "-S", "-no-reboot", "-serial", "stdio"}))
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
		if err == nil && file.name != KEY_NAME {
			err = os.remove_all(file.fullpath)
		}
	}
	if err != nil {
		fail("cannot clean build: %v", err)
	}
}
