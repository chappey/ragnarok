/*
Gives orders to `record`, the program that records the screen, and prints what it is doing. Services 54.8
*/
package rec

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"
import "lib:system/tool"

WAIT_US :: u64(120_000_000) // our choice: a file may have to be written

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, verb, words := tool.open(start)
	r := tool.g_recorder
	if r == nil {
		tool.fail("the right to record was not given")
	}
	switch verb {
	case "status": r.op = .Status
	case "start":  r.op = .Start
	case "stop":   r.op = .Stop
	case "save":   r.op = .Save
	case "replay":
		switch words[0].text {
		case "on":  r.op = .Replay_On
		case "off": r.op = .Replay_Off
		case:       tool.fail("replay on, or replay off")
		}
	}
	if verb == "save" && len(words) > 0 {
		name := words[0].text
		if len(name) > len(r.name.bytes) || ipc.has(name, '/') || ipc.has(name, ':') {
			tool.fail("that is not a name: it goes to the folder videos")
		}
		r.name.count = u32(copy(r.name.bytes[:], name))
	}
	intrinsics.atomic_store(&r.turn, .Requested)
	sys.event_raise(tool.g_recorder_peer)
	for end := ipc.now_us() + WAIT_US; intrinsics.atomic_load(&r.turn) != .Responded; {
		if ipc.now_us() > end {
			tool.fail("record does not respond")
		}
		ipc.wake_wait(end)
	}
	if r.answer_count > 0 {
		tool.fail(string(r.answer[:min(r.answer_count, len(r.answer))]))
	}
	s := &r.status
	switch verb {
	case "status":
		text_line("state       ", "closed" if !s.runs else "recording" if s.recording else "idle")
		text_line("replay      ", "on" if s.replaying else "off")
		number_line("recorded_ms ", s.recorded_ms)
		number_line("buffered_ms ", s.buffered_ms)
		number_line("frames      ", s.frames)
		number_line("lost        ", s.lost)
		number_line("ring_bytes  ", s.ring_bytes)
		text_line("last        ", last(s) if s.last.count > 0 else "-")
	case "stop", "save": text_line("", last(s))
	}
	tool.finish()
}

last :: proc "contextless" (s: ^ipc.Record_Status) -> string {
	return string(s.last.bytes[:min(s.last.count, len(s.last.bytes))])
}

text_line :: proc "contextless" (name, text: string) {
	tool.put(name)
	tool.put(text)
	tool.put("\n")
}

number_line :: proc "contextless" (name: string, value: u64) {
	tool.put(name)
	tool.put_number(value)
	tool.put("\n")
}