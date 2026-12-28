package init

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

// What the kernel says, in a file where the settings are: a machine without COM1 has no other place that keeps it.
// The disk is never waited for, as one that stands still may take 30 s for each command. Services 2.9, Drivers 8.4

LOG_PATH       :: "boot.log"
LOG_PATH_PREV  :: "boot.prev.log" // of the start before
LOG_BYTES_MOST :: u64(512 * 1024) // our choice: of a file, so that a device that fails all day does not fill the disk
LOG_END_US     :: u64(40_000_000) // our choice: for the last of it, so that one command can fail and be done again

g_log: struct {
	files:          ipc.Files, // a connection of its own, so that whoever loads something does not get in between
	volume:         int, // that it leads to
	step:           enum { // what the service was asked for last
		None,
		Look, // for the file of the start before
		Clear, // the name that it gets
		Rename,
		Create,
		Keep,
		Write,
	},
	asked_us:       u64,
	error:          ipc.Fs_Error, // of the last one
	number, serial: u32, // of the partition where the file is
	began:          bool,
	end, size:      u64, // of the log, as far as the file has it, and of the file
	end_next, size_next: u64, // the same after this Write
}

// Goes on once the service has responded. If nothing goes on, `begins` lets it look for something new.
log_update :: proc "contextless" (begins: bool) {
	l := &g_log
	if l.step == .None {
		if begins {
			log_begin()
		}
		return
	}
	if ipc.fs_busy(&l.files) {
		if ipc.now_us() - l.asked_us > CALL_US { // as in volume_call. It starts again, and says Broken
			l.asked_us = ipc.now_us()
			sys.task_stop(g_programs[g_volumes[l.volume].program].task)
		}
		return
	}
	step := l.step
	l.step, l.error = .None, ipc.fs_end(&l.files)
	switch step {
	case .None:
	case .Look:
		if l.error == .None {
			log_request(.Clear, .Remove, LOG_PATH_PREV)
		} else if l.error == .Not_Found {
			log_request(.Create, .Create, LOG_PATH)
		}
	case .Clear:
		log_request(.Rename, .Rename, LOG_PATH, LOG_PATH_PREV) // whatever came of it: there may have been none
	case .Rename:
		log_request(.Create, .Create, LOG_PATH)
	case .Create:
		if l.error == .None {
			log_request(.Keep, .Keep)
		}
	case .Keep:
		if l.error == .None {
			v := &g_volumes[l.volume]
			if !log_is_on(v) {
				l.number, l.serial, l.began, l.end = v.number, v.serial, true, 0
			}
			l.size = 0
			log_write()
		}
	case .Write:
		if l.error == .None {
			l.end, l.size = l.end_next, l.size_next
		} else if l.error == .Not_Found { // the user has deleted it, so it begins again
			log_request(.Create, .Create, LOG_PATH)
		}
	}
}

log_request :: proc "contextless" (step: type_of(g_log.step), op: ipc.Fs_Op, path := "", name := "") {
	l := &g_log
	l.error = ipc.fs_begin(&l.files, op, path, name)
	if l.error == .None {
		l.step, l.asked_us = step, ipc.now_us()
	}
}

log_is_on :: proc "contextless" (v: ^Volume) -> bool {
	return g_log.began && g_log.number == v.number && g_log.serial == v.serial
}

log_begin :: proc "contextless" () {
	l := &g_log
	own := volume_own()
	if own < 0 || !g_serves {
		return
	}
	same := log_is_on(&g_volumes[own])
	if same && (g_telemetry.log_end == l.end || l.size >= LOG_BYTES_MOST) {
		return
	}
	if l.files.channel != nil && l.volume != own {
		for &link in g_links {
			if link.id == l.files.id {
				link_close(&link)
			}
		}
		log_close()
	}
	if l.files.channel == nil {
		l.files, l.volume = volume_files(own), own
	}
	if same {
		log_write()
	} else {
		log_request(.Look, .Open, LOG_PATH)
	}
}

// Forgets the connection, which is over.
log_close :: proc "contextless" () {
	if g_log.files.channel != nil {
		sys.region_unmap(g_log.files.channel, size_of(ipc.Fs_Channel) / sys.PAGE_BYTES)
	}
	g_log.files, g_log.step, g_log.error = {}, .None, .Broken
}

// Adds what the file does not have yet.
log_write :: proc "contextless" () {
	l := &g_log
	c := l.files.channel
	version := intrinsics.atomic_load(&g_telemetry.version)
	end, count := g_telemetry.log_end, min(g_telemetry.log_count, ipc.LOG_BYTES)
	if c == nil || version & 1 != 0 {
		return
	}
	LOST :: "[...]\n"
	#assert(ipc.LOG_BYTES + len(LOST) <= ipc.FILE_BYTES)
	fresh := u32(min(end - l.end, u64(count)))
	used := u32(0)
	if end - l.end > u64(count) { // more than the kernel keeps
		used = u32(copy(c.data.bytes[:], LOST))
	}
	copy(c.data.bytes[used:], g_telemetry.log[count - fresh:count])
	used += fresh
	intrinsics.atomic_thread_fence(.Acquire)
	if intrinsics.atomic_load(&g_telemetry.version) != version { // it was made new meanwhile. The next time, then
		return
	}
	c.offset, c.count = l.size, used
	l.end_next, l.size_next = end, l.size + u64(used)
	log_request(.Write, .Write_At, LOG_PATH)
}

// The last of it, before the machine stops. A disk that does not answer cannot keep it from that. Everything else goes
// on meanwhile, as the service may have to start again.
log_finish :: proc "contextless" () {
	ipc.telemetry_refresh(g_telemetry)
	end := ipc.now_us() + LOG_END_US
	for tries := 2; tries > 0 && ipc.now_us() < end; { // no more, or a volume that is full would keep it for so long
		log_update(begins = false) // a step that is done, or there would be no new one
		log_update(begins = true)
		if g_log.step == .None {
			return
		}
		wait()
		if v := &g_volumes[g_log.volume]; v.state == .Ready {
			ready_respond(&g_programs[v.program])
		}
		if g_log.step == .None && g_log.error != .None {
			tries -= 1
		}
	}
	serial_write("Could not write the end of boot.log")
}
