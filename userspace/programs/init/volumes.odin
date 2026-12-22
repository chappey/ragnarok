package init

import "base:intrinsics"
import "lib:proto"
import "lib:sys"

// Volumes: each partition gets the service that can read it, and what we load ourselves comes through
// those too. Services 2.4

READY_US :: u64(20_000_000) // our choice: for a service to look at its volume

// Finds partitions that came or went since the last time.
volumes_follow :: proc "contextless" () {
	for &v, i in g_volumes {
		if v.state != .None {
			p := intrinsics.volatile_load(&g_telemetry.partitions[v.number])
			if p.block_size == 0 || p.serial != v.serial {
				volume_end(i)
			}
		}
	}
	// FAT32 first, as the program for all others is on such a volume.
	for is_fat in ([2]bool{true, false}) {
		for number in u32(0) ..< proto.PARTITIONS_MOST {
			p := intrinsics.volatile_load(&g_telemetry.partitions[number])
			if p.block_size == 0 {
				continue
			}
			known := -1
			for v, i in g_volumes {
				if v.state != .None && v.number == number {
					known = i
				}
			}
			if known < 0 && is_fat {
				for &v, i in g_volumes {
					if v.state == .None {
						v = {state = .Unread, number = number, serial = p.serial, writable = bool(p.writable), is_fat = true}
						known = i
						volume_start(i)
						break
					}
				}
			} else if known >= 0 && !is_fat && g_volumes[known].state == .Unread && g_volumes[known].is_fat && g_boot >= 0 {
				g_volumes[known].is_fat = false // tried once
				volume_start(known)
			}
		}
	}
}

// Starts the service of a volume. The volume stays Unread if it holds nothing that the service knows.
volume_start :: proc "contextless" (number: int) {
	v := &g_volumes[number]
	s.channel, s.partition, s.writable = u32(number), v.number, b32(v.writable)
	if !system_call(.Bind) {
		return
	}
	program := -1
	for &p, i in g_programs {
		if p.kind == .None {
			p = {kind = .Volume, volume = number, parent = -1}
			p.wake, _ = sys.event_new()
			program = i
			break
		}
	}
	if program < 0 || !service_start(program) {
		if program >= 0 {
			sys.handle_close(g_programs[program].wake)
			g_programs[program] = {}
		}
		return
	}
	p := &g_programs[program]
	end := proto.now_us() + READY_US
	list := [2]sys.Handle{s.wake, p.task}
	index := 0
	error := sys.Error.None
	for index == 0 && error == .None && intrinsics.atomic_load(&p.start.request.turn) != .Requested {
		index, error = sys.event_wait_any(list[:], end)
	}
	if index != 0 || error != .None || p.start.request.op != .Ready || p.start.request.error != .None {
		p.stopped = true
		sys.task_stop(p.task)
		sys.event_wait(p.task)
		program_ended(program)
		return
	}
	v.state, v.program = .Ready, program
	link := link_new(-1, program, .Files, size_of(proto.Fs_Channel), number)
	if link != nil {
		m := proto.Message{id = link.id, volume = v.number, writable = b32(v.writable), peer = p.wake, region = link.region}
		v.files = proto.files_open(&m)
	}
	p.start.request.error = .None
	intrinsics.atomic_store(&p.start.request.turn, .Answered)
	sys.event_raise(p.wake)
	if g_boot < 0 && v.is_fat && volume_call(number, .Open, "PROGRAMS/EXFAT.EXE") == .None {
		g_boot = number
	}
	for other, i in g_programs { // those that see all volumes
		if other.kind == .Terminal && other.task != 0 {
			link_new(i, program, .Files, size_of(proto.Fs_Channel), number)
		}
	}
}

volume_end :: proc "contextless" (number: int) {
	v := &g_volumes[number]
	was := v^
	v^ = {}
	if g_boot == number {
		g_boot = -1
	}
	if was.state != .Ready {
		return
	}
	if was.files.channel != nil {
		sys.region_unmap(was.files.channel, size_of(proto.Fs_Channel) / sys.PAGE_BYTES)
	}
	p := &g_programs[was.program]
	for &link in g_links {
		if link.id == 0 || link.server != was.program {
			continue
		}
		if link.client >= 0 {
			m := proto.Message{kind = .Disconnect, id = link.id}
			message_push(link.client, &m)
			// It may be waiting for an answer, or ask before it has read that.
			if at, error := sys.region_map(link.region, {.Read, .Write}); error == .None {
				intrinsics.atomic_store(&(^proto.Fs_Channel)(at).turn, .Closed)
				sys.region_unmap(at, u64(link.pages))
				sys.event_raise(g_programs[link.client].wake)
			}
		}
		sys.handle_close(link.region)
		link = {}
	}
	if p.task != 0 {
		sys.task_stop(p.task)
	} else { // it had just ended, and was to start again
		sys.handle_close(p.wake)
		p^ = {}
	}
}

// As proto.fs_call, but if the service ends meanwhile this starts it again, as nobody else would.
volume_call :: proc "contextless" (number: int, op: proto.Fs_Op, path := "") -> proto.Fs_Error {
	v := &g_volumes[number]
	c := v.files.channel
	if v.state != .Ready || c == nil || len(path) > proto.PATH_BYTES_MOST {
		return .Not_Found
	}
	p := &g_programs[v.program]
	if p.task == 0 {
		p.again_us = 0
		if !service_start(v.program) {
			return .Broken
		}
	}
	c.op, c.path_count = op, u32(copy(c.path[:], path))
	intrinsics.atomic_store(&c.turn, .Requested)
	sys.event_raise(p.wake)
	for intrinsics.atomic_load(&c.turn) != .Answered {
		list := [2]sys.Handle{s.wake, p.task}
		if index, _ := sys.event_wait_any(list[:]); index == 1 {
			program_ended(v.program)
			p.again_us = 0
			if !service_start(v.program) {
				return .Broken
			}
		}
		if p.start != nil && p.start.request.turn == .Requested && p.start.request.op == .Ready { // one that started again
			intrinsics.atomic_store(&p.start.request.turn, .Answered)
			sys.event_raise(p.wake)
		}
	}
	c.turn = .Idle
	return c.error
}

// Takes a path like 1:/folder/name apart.
volume_of :: proc "contextless" (path: string) -> (volume: int, rest: string, ok: bool) {
	number, at := u32(0), 0
	for at < len(path) && path[at] >= '0' && path[at] <= '9' && at < 6 {
		number = number * 10 + u32(path[at] - '0')
		at += 1
	}
	if at == 0 || at + 1 >= len(path) || path[at:at + 2] != ":/" {
		return
	}
	for v, i in g_volumes {
		if v.state == .Ready && v.number == number {
			return i, path[at + 2:], true
		}
	}
	return
}

// A whole file, in memory of its own. 0 if it cannot be read.
file_load :: proc "contextless" (volume: int, path: string) -> (region: sys.Handle, size: u64) {
	if volume < 0 {
		return
	}
	FILE_BYTES_MOST :: 32 * 1024 * 1024 // our choice
	for _ in 0 ..< 2 { // once more, if the service ended meanwhile
		if error := volume_call(volume, .Open, path); error == .Broken {
			continue
		} else if error != .None {
			return
		}
		c := g_volumes[volume].files.channel
		size = c.size
		if c.is_directory || size == 0 || size > FILE_BYTES_MOST {
			return 0, 0
		}
		pages := (size + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES
		error: sys.Error
		if region, error = sys.region_new(pages); error != .None {
			return 0, 0
		}
		at: rawptr
		if at, error = sys.region_map(region, {.Read, .Write}); error != .None {
			sys.handle_close(region)
			return 0, 0
		}
		bytes := ([^]u8)(at)[:size]
		done := u64(0)
		for done < size {
			c.offset, c.count = done, proto.FILE_BYTES
			if volume_call(volume, .Read) != .None || c.count == 0 {
				break
			}
			done += u64(copy(bytes[done:], c.data.bytes[:min(c.count, proto.FILE_BYTES)]))
		}
		sys.region_unmap(at, pages)
		if done == size {
			return
		}
		sys.handle_close(region)
		region = 0
	}
	return 0, 0
}

// -- Images of programs --

// Those from /PROGRAMS/, which nobody can change while we run.
g_images: [24]struct {
	name:   [32]u8,
	count:  int,
	region: sys.Handle,
}
g_loaded: sys.Handle // the last one from elsewhere

// By a name in /PROGRAMS/, or by a path like 1:/folder/name.exe.
image_find :: proc "contextless" (name: string) -> sys.Handle {
	if volume, rest, is_path := volume_of(name); is_path {
		if g_loaded != 0 {
			sys.handle_close(g_loaded)
		}
		g_loaded, _ = file_load(volume, rest)
		return g_loaded
	}
	if len(name) > len(g_images[0].name) || !is_plain(name) {
		return 0
	}
	for &image in g_images {
		if image.region != 0 && string(image.name[:image.count]) == name {
			return image.region
		}
	}
	path: [64]u8
	count := copy(path[:], "PROGRAMS/")
	count += copy(path[count:], name)
	count += copy(path[count:], ".EXE")
	region, _ := file_load(g_boot, string(path[:count]))
	if region == 0 {
		return 0
	}
	for &image in g_images {
		if image.region == 0 {
			image.count = copy(image.name[:], name)
			image.region = region
			return region
		}
	}
	if g_loaded != 0 {
		sys.handle_close(g_loaded)
	}
	g_loaded = region
	return region
}
