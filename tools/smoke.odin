package tools

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"

// Boots headless, drives the shell over COM1, and checks the transcript.

SMOKE_TIMEOUT :: 120 * time.Second

// The first newline exits the live animated splash into the shell
SMOKE_INPUT :: "\nsys\nrtc\nuptime\nselftest\ndmesg | find PMM\ntime echo bench\nmem\npci | head 3\ndisks\ndf\nls\nls /EFI/BOOT\nls /BIN\n" +
	"mount 1\nread NVME.TXT\nmount 0\n" +
	"mkdir TESTDIR\ncd TESTDIR\npwd\n" +
	"write A.TXT subfile\ncopy A.TXT B.TXT\nmove B.TXT C.TXT\n" +
	"read /TESTDIR/C.TXT\ndel A.TXT\ndel C.TXT\ncd ..\nrmdir TESTDIR\n" +
	"tree / | find PRG\nexec /BIN/TREE.PRG /EFI\n" +
	"note NTEST.TXT first line\necho second line | note NTEST.TXT\nnote NTEST.TXT | count\nread NTEST.TXT\ndel NTEST.TXT\n" +
	"echo boot=$os-$ver\nlet x = 20\nlet y = $x + 22\necho sum=$y\nread NO_SUCH_FILE\necho st=$status\n" +
	"note T.RSH 'let total = 0'\nnote T.RSH 'for i in 1..4'\nnote T.RSH 'let total = $total + $i'\nnote T.RSH 'end'\n" +
	"note T.RSH 'if $total == 10'\nnote T.RSH 'echo rsh_ok=$total arg1=$1'\nnote T.RSH 'else'\nnote T.RSH 'echo rsh_fail'\nnote T.RSH 'end'\n" +
	"run T.RSH hello\nT.RSH piped | find rsh_ok\ndel T.RSH\n" +
	"read WELCOME.TXT | find AHCI\nread WELCOME.TXT | count\n" +
	"echo hello | hex\n" +
	"echo foo bar\x17baz\n" +
	"\x1b[A\n" +
	"history\n" +
	"edit EDTEST.TXT\n" +
	"hello ragnarok\x03\x16\x06ragnarok\n\x13\x11" +
	"read EDTEST.TXT\nread EDTEST.TXT | count\ndel EDTEST.TXT\n" +
	"matrix\nqstarfield\nqspiro\nqc64\nq" +
	"mem\nhalt\n"

SMOKE_EXPECTED :: []string{
	"RAGNAROK_READY",
	"USB=kbd",
	"[TXT] WELCOME.TXT",
	"BOOTX64.EFI",
	"/TESTDIR",
	"subfile",
	"Read directly via AHCI/NVMe DMA",
	"lines=2",
	"68 65 6C 6C 6F",
	"foo baz",
	"UTC",
	"[INFO]",
	"tsc=",
	"[time]",
	"us (",
	"IDT #BP test: PASS",
	"PIT IRQ0",
	"Arena test: PASS",
	"Hello from NVMe SSD",
	"ACPI PM1a_CNT=",
	"[PRG] MATRIX.PRG",
	"[PRG] TREE.PRG",
	"[PRG] NOTE.PRG",
	"STARFIELD.PRG",
	"Appended",
	"first line",
	"second line",
	"boot=Ragnarok-0.1",
	"sum=42",
	"st=1",
	"rsh_ok=10 arg1=hello",
	"rsh_ok=10 arg1=piped",
	"[PRG] EDIT.PRG",
	"hello ragnarok",
}

smoke_test :: proc() {
	vm_args := prepare_vm()

	// COM1 goes over loopback TCP: QEMU's stdio drops piped input
	listener, listen_err := net.listen_tcp({address = net.IP4_Loopback})
	endpoint, bound_err := net.bound_endpoint(listener)
	if listen_err != nil || bound_err != nil {
		fail("cannot open a loopback socket")
	}
	net.set_blocking(listener, false)

	begin := time.tick_now()
	qemu := start(concat(vm_args, {"-display", "none", "-serial", fmt.tprintf("tcp:127.0.0.1:%d", endpoint.port)}))
	com1: net.TCP_Socket
	for {
		client, _, err := net.accept_tcp(listener)
		if err == nil {
			com1 = client
			break
		}
		if state, _ := os.process_wait(qemu, 10 * time.Millisecond); state.exited {
			fail("QEMU exited before booting")
		}
		if time.tick_since(begin) > SMOKE_TIMEOUT {
			_ = os.process_kill(qemu)
			fail("QEMU never opened COM1")
		}
	}
	net.set_blocking(com1, true)
	net.set_option(com1, .Receive_Timeout, time.Second)

	transcript: [dynamic]u8
	sent := false
	for {
		if time.tick_since(begin) > SMOKE_TIMEOUT {
			_ = os.process_kill(qemu)
			fail("VM did not power off within %v", SMOKE_TIMEOUT)
		}
		buf: [4096]u8
		n, err := net.recv_tcp(com1, buf[:])
		if err == .Timeout || err == .Would_Block {
			continue
		}
		if err != nil || n == 0 {
			break // QEMU closed COM1: the VM powered off
		}
		os.write(os.stdout, buf[:n])
		append(&transcript, ..buf[:n])
		if !sent && strings.contains(string(transcript[:]), "RAGNAROK_READY") {
			sent = true
			net.send_tcp(com1, transmute([]u8)string(SMOKE_INPUT))
		}
	}
	if !finish(qemu) {
		fail("QEMU exited with an error")
	}

	output := string(transcript[:])
	for needle in SMOKE_EXPECTED {
		if !strings.contains(output, needle) {
			fail("missing expected output %q", needle)
		}
	}

	// Page usage must match before and after running everything
	used: [dynamic]string
	for chunk in strings.split(output, "used=")[1:] {
		digits := len(chunk) - len(strings.trim_left(chunk, "0123456789"))
		if digits > 0 && strings.has_prefix(chunk[digits:], " pages") {
			append(&used, chunk[:digits])
		}
	}
	if len(used) != 2 || used[0] != used[1] {
		fail("expected two matching PMM used page counts, got %v", used)
	}
	fmt.printfln("\nPASS: booted, ran the shell script, and powered off in %.1fs", time.duration_seconds(time.tick_since(begin)))
}
