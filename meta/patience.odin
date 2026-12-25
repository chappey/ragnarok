package meta

import "base:intrinsics"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

/*
How long to wait for a machine. On a computer that is busy it can be slow without anything being wrong, so a limit alone
says little. Once it has passed, what counts is whether it still does something: its log grows, a
processor runs a program, or its disks move something. QEMU tells that. A processor in the kernel says nothing: on a
computer that is busy those of a machine without work stand behind a halt or wait for a lock, until it is their turn. There are three ends, and each says which it was:
  it stands still: nothing of that has happened for a while, and the disk of this computer is not why
  it goes in circles: it had as much of the processor as a machine needs that has it for itself
  it is only slow, and that for too long
*/
Patience :: struct {
	limit:     time.Duration,
	began:     time.Tick,
	cpu_began: f64, // seconds of the processor that QEMU had by then
	disk_slow: time.Duration, // the longest that the disk of this computer took for a small write
	why:       string, // it is over, or ""
}

PATIENCE_TIMES :: 6 // our choice: so many limits are the end, whatever it does
STILL_AFTER    :: 10 * time.Second // our choice
LOOK_EVERY     :: time.Second // our choice
LOOKS          :: 10 // the last ones, which count: as long as STILL_AFTER
LOOKS_WORK     :: 5 // our choice: with work in so many of them it is at work, and with less it only has some now and then
DISK_SLOW      :: 500 * time.Millisecond // our choice: it takes some 10 ms

// What was seen of a machine, by whoever waited for it: one thing often waits within another.
Seen :: struct {
	looked, moved: time.Tick, // and when it last did something
	works:         u32, // one bit for each look, the last one lowest: whether it had work
	log:           i64, // bytes
	disks:         int, // what they have done since the start
}

patience_begin :: proc(m: ^Machine, limit: time.Duration) -> (p: Patience) {
	now := time.tick_now()
	cpu := host_process_seconds(g_vm.pid)
	return {limit = limit, began = now, cpu_began = cpu}
}

// Call it often. "" as long as there is reason to wait, and then why there is none.
patience_end :: proc(m: ^Machine, p: ^Patience) -> string {
	p.why = patience_look(m, p)
	return p.why
}

@(private = "file")
patience_look :: proc(m: ^Machine, p: ^Patience) -> string {
	waited := time.tick_since(p.began)
	if time.tick_since(m.seen.looked) >= LOOK_EVERY {
		bytes := file_bytes(m.log)
		m.seen.works = (m.seen.works << 1 | u32(machine_works(m))) & (1 << LOOKS - 1)
		m.seen.looked = time.tick_now()
		// A machine without work has some now and then, and needs longer for it on a computer that is busy
		if bytes != m.seen.log || intrinsics.count_ones(m.seen.works) >= LOOKS_WORK {
			m.seen.log, m.seen.moved = bytes, m.seen.looked
		}
	}
	if waited < p.limit {
		return ""
	}
	had := host_process_seconds(g_vm.pid) - p.cpu_began
	disk := fmt.tprintf("; the disk of this computer took %.1f s for a small write meanwhile", time.duration_seconds(p.disk_slow)) if p.disk_slow > 0 else ""
	switch {
	case min(waited, time.tick_since(m.seen.moved)) >= STILL_AFTER:
		if took := disk_try(); took >= DISK_SLOW && waited < PATIENCE_TIMES * p.limit { // it waits for that, as we do
			p.disk_slow, m.seen.moved = max(p.disk_slow, took), time.tick_now()
			return ""
		}
		return fmt.tprintf("after %.0f s it stands still, and had the processor for %.1f s of that%s", time.duration_seconds(waited), had, disk)
	case had >= time.duration_seconds(p.limit):
		return fmt.tprintf("after %.0f s it had the processor for %.0f s, so it is not slow but goes in circles, or waits for what never comes%s", time.duration_seconds(waited), had, disk)
	case waited >= PATIENCE_TIMES * p.limit:
		return fmt.tprintf("it is still busy after %.0f s, but only had the processor for %.0f s: this computer does too much else%s", time.duration_seconds(waited), had, disk)
	}
	return ""
}

// Whether any processor of the machine is in a program, or its disks have moved something since the last look. Until the
// desktop is there it is the firmware and the kernel that work, so then any that is not halted counts. False too if QEMU
// does not answer. It is wrong about long work in the kernel that neither tells anything nor moves a disk.
// https://www.qemu.org/docs/master/system/monitor.html, info registers: HLT=1 is for one that is halted, CPL=3 for a program
@(private = "file")
machine_works :: proc(m: ^Machine) -> bool {
	answer, _ := control_ask(m.options.control, {"human-monitor-command", `{"command-line":"info registers -a"}`})
	works := strings.contains(answer.(json.String) or_else "", "CPL=3" if m.wire.socket != 0 else "HLT=0")
	answer, _ = control_ask(m.options.control, {"query-blockstats", "{}"})
	done := 0
	for value in answer.(json.Array) or_else nil {
		device := value.(json.Object) or_else nil
		stats := device["stats"].(json.Object) or_else nil
		done += json_int(stats["rd_operations"]) + json_int(stats["wr_operations"]) + json_int(stats["flush_operations"])
	}
	moved := done != m.seen.disks
	m.seen.disks = done
	return works || moved
}

@(private = "file")
file_bytes :: proc(path: string) -> i64 {
	info, err := os.stat(path, context.allocator)
	return info.size if err == nil else 0
}

// How long the disk of this computer takes for a little that has to be on it.
@(private = "file")
disk_try :: proc() -> time.Duration {
	path := fmt.tprintf("%s/try", vm_folder())
	began := time.tick_now()
	file, err := os.open(path, {.Write, .Create, .Trunc})
	if err != nil {
		return 0
	}
	data: [4096]u8
	os.write(file, data[:])
	os.sync(file)
	took := time.tick_since(began)
	os.close(file)
	os.remove(path)
	return took
}
