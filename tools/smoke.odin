package tools

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"

// Boots headless, drives the shell over COM1, and checks the transcript.

SMOKE_TIMEOUT :: 120 * time.Second

// The first newline leaves the splash.
SMOKE_INPUT :: "\nmem\nhelp\nselftest\npci\ndisks\nsector 0 1\nsector 1 1\nsector 9 9\nlogx\x7F\nno-such\nmem\nhalt\n"

SMOKE_EXPECTED :: []string{
	"RAGNAROK_READY",
	"xHCI USB3 + HID Boot keyboard ready",
	"ACPI PM1a_CNT=",
	"power off",
	"breakpoint: PASS",
	"timer: PASS",
	"dma memory: PASS",
	"NVMe SSD",
	"[0] ahci",
	"[1] nvme",
	"|EFI PART",
	"No such sector",
	"[INFO] PCI enumerated",
	"Unknown command: no-such",
	"Powering off",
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

	// The two mem commands must report the same page count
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
	fmt.printfln("\nPASS: booted, ran every check, and powered off in %.1fs", time.duration_seconds(time.tick_since(begin)))
}
