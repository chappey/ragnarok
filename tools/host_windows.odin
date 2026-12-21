package tools

import "core:fmt"
import "core:os"

// Both ship with the compiler
NASM     :: ODIN_ROOT + "bin/nasm/windows/nasm.exe"
LLD_LINK :: ODIN_ROOT + "bin/lld-link.exe"

host_check_build :: proc() {}

// The QEMU installer does not add itself to PATH.
host_find_qemu :: proc() -> (qemu, firmware: string) {
	dir := fmt.tprintf("%s/qemu", os.get_env("ProgramFiles", context.allocator))
	qemu = fmt.tprintf("%s/qemu-system-x86_64.exe", dir)
	firmware = fmt.tprintf("%s/share/edk2-x86_64-code.fd", dir)
	if !os.exists(qemu) || !os.exists(firmware) {
		fail("QEMU or its UEFI firmware is missing from %s (see README.md)", dir)
	}
	return
}
