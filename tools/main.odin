package tools

import "core:fmt"
import "core:os"
import "core:strings"

// The one harness: odin run tools -- <command>

EFI        :: "build/BOOTX64.EFI"
KERNEL_OBJ :: "build/kernel.obj"
KERNEL_MAP :: "build/kernel.map"

// Both ship with the compiler
NASM     :: ODIN_ROOT + "bin/nasm/windows/nasm.exe"
LLD_LINK :: ODIN_ROOT + "bin/lld-link.exe"

ODIN_FLAGS :: []string{
	"-target:freestanding_amd64_win64",
	"-build-mode:obj",
	"-no-crt",
	"-no-entry-point",
	"-default-to-nil-allocator",
	"-no-thread-local",
	"-disable-red-zone",
}

main :: proc() {
	context.allocator = context.temp_allocator // short-lived process: never free
	if err := os.set_working_directory(#directory + "/.."); err != nil {
		fail("cannot enter the repository root: %v", err)
	}
	os.make_directory_all("build")

	command := os.args[1] if len(os.args) > 1 else "build"
	switch command {
	case "build":  build_kernel(); build_images()
	case "run":    vm("-display", "sdl,gl=off", "-full-screen", "-serial", "none")
	case "test":   smoke_test()
	case "debug":  debug()
	case "log":    vm("-d", "int,cpu_reset", "-D", "build/qemu.log", "-no-reboot", "-display", "none", "-serial", "stdio")
	case "asm":    asm_dump(os.args[2] if len(os.args) > 2 else "")
	case "sym":    sym_dump()
	case "clean":  clean()
	case:
		fail("unknown command '%s'\nCommands: build run test debug asm [sym] sym log clean", command)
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

odin_build :: proc(dir, out: string, extra: ..string) -> []string {
	return concat({"odin", "build", dir, fmt.tprintf("-out:%s", out)}, ODIN_FLAGS, extra)
}

concat :: proc(parts: ..[]string) -> []string {
	all: [dynamic]string
	for p in parts {
		append(&all, ..p)
	}
	return all[:]
}

build_kernel :: proc(debug := false) {
	fmt.println("Building kernel...")
	run({NASM, "-f", "win64", "kernel/arch.asm", "-o", "build/arch.obj"})
	run(odin_build("kernel", KERNEL_OBJ, ..([]string{"-use-single-module", "-debug"} if debug else []string{"-use-single-module"})))
	run({
		LLD_LINK, "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
		"/debug", "/pdb:build/kernel.pdb", "/map:" + KERNEL_MAP,
		"/out:" + EFI, KERNEL_OBJ, "build/arch.obj",
	})
	fmt.println("Built", EFI)
}

read_file :: proc(path: string) -> []u8 {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", path, err)
	}
	return data
}

build_images :: proc() {
	write_image("build/ragnarok.img", 64, "RAGNAROK", GUID_ESP, {
		{name = "EFI", children = {{name = "BOOT", children = {{name = "BOOTX64.EFI", data = read_file(EFI)}}}}},
	})
	write_image("build/nvme.img", 40, "RAGNVME", GUID_DATA, {})
}

// Builds everything and returns the QEMU command line shared by all VM commands.
prepare_vm :: proc(debug := false) -> []string {
	// The QEMU installer does not add itself to PATH
	dir := fmt.tprintf("%s/qemu", os.get_env("ProgramFiles", context.allocator))
	qemu := fmt.tprintf("%s/qemu-system-x86_64.exe", dir)
	firmware := fmt.tprintf("%s/share/edk2-x86_64-code.fd", dir)
	if !os.exists(firmware) {
		fail("UEFI firmware not found at %s (is QEMU installed? see README.md)", firmware)
	}
	build_kernel(debug)
	build_images()
	return concat({
		qemu, "-accel", "tcg", "-cpu", "max", "-m", "512M", "-smp", "2",
		"-nodefaults", "-vga", "std", "-boot", "menu=off",
		"-drive", fmt.tprintf("if=pflash,format=raw,readonly=on,file=%s", firmware),
		"-device", "ich9-ahci,id=ahci",
		"-drive", "if=none,id=esp,format=raw,file=build/ragnarok.img",
		"-device", "ide-hd,drive=esp,bus=ahci.0,bootindex=1",
		"-drive", "if=none,id=nvmedisk,format=raw,file=build/nvme.img",
		"-device", "nvme,serial=RAGNAROK0,drive=nvmedisk",
		"-device", "qemu-xhci,id=xhci",
		"-device", "usb-kbd,bus=xhci.0",
	})
}

vm :: proc(extra: ..string) {
	run(concat(prepare_vm(), extra))
}

debug :: proc() {
	command := prepare_vm(debug = true)
	fmt.println("QEMU paused at reset vector on gdbserver :1234 (COM1 on stdio).")
	fmt.println("Attach with LLDB:")
	fmt.println("  lldb -o 'target create " + EFI + "' -o 'gdb-remote localhost:1234'")
	fmt.println("  # Note ImageBase from COM1 [INFO] ImageBase=..., then slide PE sections:")
	fmt.println("  #   target modules load --file " + EFI + " --slide <ImageBase - 0x140000000>")
	fmt.println("Or GDB:")
	fmt.println("  gdb -ex 'target remote :1234'")
	run(concat(command, {"-s", "-S", "-no-reboot", "-display", "sdl,gl=off", "-serial", "stdio"}))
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
		if err := os.write_entire_file("build/kernel.asm", listing); err != nil {
			fail("cannot write build/kernel.asm: %v", err)
		}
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
	if err := os.remove_all("build"); err != nil {
		fail("cannot remove build: %v", err)
	}
}
