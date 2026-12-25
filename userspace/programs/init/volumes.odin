package init

import "base:intrinsics"
import "lib:ipc"
import "lib:manifest"
import "lib:sys"

// Volumes: each partition gets the service that can read it, and what we load ourselves comes through
// those too. Services 2.4

Volume :: struct {
	state:     enum {
		None,
		Starting, // its service looks at it
		Unread, // no service knows it
		Ready,
	},
	number:    u32, // of the partition
	serial:    u32,
	writable:  bool,
	is_fat:    bool,
	program:   int,
	files:     ipc.Files, // our own connection
	asked_us:  u64, // since when it is Starting
}

g_volumes: [ipc.BLOCK_CHANNELS]Volume // each on the channel with its number
g_again_us: u64 // when partitions whose disk did not answer are looked at again

READY_US :: u64(20_000_000) // our choice: how long the start of everything else waits for the other volumes
CALL_US  :: u64(120_000_000) // our choice: for one response. A disk may take 30 s for a command. Drivers 8.4

// Finds partitions that came or went since the last time.
volumes_follow :: proc "contextless" () {
	now := ipc.now_us()
	for v, i in g_volumes {
		if v.state != .None {
			p := intrinsics.volatile_load(&g_telemetry.partitions[v.number])
			if p.block_size == 0 || p.serial != v.serial {
				volume_drop(i) // its channel may be another partition's right away
			} else if v.state == .Starting && now - v.asked_us > CALL_US {
				volume_again(i)
			}
		}
	}
	if now < g_again_us {
		return
	}
	// FAT32 first, as the program for all others is on such a volume. Until the system is found we let go of
	// each other one, so that they cannot take all channels.
	for number in u32(0) ..< ipc.PARTITIONS_MOST {
		p := intrinsics.volatile_load(&g_telemetry.partitions[number])
		if g_boot < 0 && p.doubt == .No_Gpt { // the system is never on such a disk. Drivers 5.7
			continue
		}
		if p.block_size == 0 || volume_is_known(number) || (!g_began && g_boot < 0 && g_looked_at[number] == p.serial) {
			continue
		}
		volume_new({number = number, serial = p.serial, writable = bool(p.writable), is_fat = true})
	}
	for &v, i in g_volumes {
		if v.state == .Unread && v.is_fat && g_boot >= 0 {
			v.is_fat = false // tried once
			volume_start(i)
		}
	}
}

volume_is_known :: proc "contextless" (partition: u32) -> bool {
	for v in g_volumes {
		if v.state != .None && v.number == partition {
			return true
		}
	}
	return false
}

// Takes the first channel that is free. One that was let go of is not while the disk still has its last command.
volume_new :: proc "contextless" (volume: Volume) {
	for &v, i in g_volumes {
		if v.state == .None {
			v = volume
			volume_start(i)
			if v.state != .None {
				return
			}
		}
	}
}

// Lets go of a volume, and returns once its program is gone: until then that can still ask for its blocks.
volume_drop :: proc "contextless" (number: int) {
	v := g_volumes[number]
	volume_end(number)
	if v.state == .Starting {
		program_stop(v.program)
	}
	if (v.state == .Ready || v.state == .Starting) && g_programs[v.program].task != 0 {
		sys.event_wait(g_programs[v.program].task)
		program_ended(v.program)
	}
}

// Lets go of one whose disk does not answer, and has it looked at again, as only the disk may be to blame.
volume_again :: proc "contextless" (number: int) {
	serial_write("A disk does not answer, and is asked again")
	volume_drop(number)
	g_again_us = ipc.now_us() + TICK_US
}

// Lets go of one that is no use while we have no system, so that such ones cannot take all channels.
volume_pass :: proc "contextless" (number: int) {
	g_looked_at[g_volumes[number].number] = g_volumes[number].serial
	volume_drop(number)
}

// Starts the service of a volume. That says when it knows the volume, or it ends. Nobody waits for it, as a disk may
// take long. Without a channel the volume is None again.
volume_start :: proc "contextless" (number: int) {
	v := &g_volumes[number]
	s.channel, s.partition, s.writable, s.system = u32(number), v.number, b32(v.writable), false
	if !system_call(.Bind) {
		v^ = {}
		return
	}
	v.state = .Unread
	program := program_row(.Volume, volume = number)
	if program < 0 {
		volume_refused(number)
		return
	}
	if !service_start(program) {
		program_forget(program)
		volume_refused(number)
		return
	}
	v.state, v.program, v.asked_us = .Starting, program, ipc.now_us()
}

// Whether we do not know yet what is on some volume.
volumes_start :: proc "contextless" () -> bool {
	for v in g_volumes {
		if v.state == .Starting || (v.state == .Unread && v.is_fat) {
			return true
		}
	}
	return false
}

// Its service has ended before it was Ready, or could not start.
volume_refused :: proc "contextless" (number: int) {
	g_volumes[number].state = .Unread
	if !g_began && g_boot < 0 {
		volume_pass(number)
	}
}

// The service of a volume knows it, and waits for requests.
volume_started :: proc "contextless" (number: int) {
	v := &g_volumes[number]
	v.state = .Ready
	v.files = volume_files(number) // without it we load nothing from there
	if g_boot < 0 && v.is_fat {
		g_start_error = .None
		if system_open(number) {
			g_boot = number
			backdrop_default()
		} else if !g_began && g_start_error == .Broken {
			volume_again(number)
			return
		}
	}
	if !g_began && g_boot < 0 {
		volume_pass(number)
		return
	}
	if g_wm >= 0 {
		own_link(g_wm, ipc.SETTINGS_FILE)
	}
	if g_net >= 0 {
		own_link(g_net, ipc.WIFI_FILE, writable = true)
	}
	for other, i in g_programs { // those that see all volumes. One without room for it does not see it
		if (other.kind == .Terminal || other.kind in BRIDGES) && other.task != 0 {
			volume_link(i, number)
		}
	}
}
// A connection of our own, or one without a channel.
volume_files :: proc "contextless" (number: int) -> ipc.Files {
	v := &g_volumes[number]
	link := files_link(-1, number, "", single = false, writable = v.writable)
	if link == nil {
		return {}
	}
	m := ipc.Message{id = link.id, volume = v.number, writable = b32(v.writable), peer = g_programs[v.program].wake, region = link.region}
	return ipc.files_open(&m)
}

// Waits until a program says that it is Ready, and whether all is well.
program_is_ready :: proc "contextless" (p: ^Program, limit_us: u64) -> bool {
	r := &p.start.request
	end := ipc.now_us() + limit_us
	list := [2]sys.Handle{s.wake, p.task}
	for intrinsics.atomic_load(&r.turn) != .Requested {
		if index, error := sys.event_wait_any(list[:], end); index != 0 || error != .None {
			return false
		}
	}
	return r.op == .Ready && r.error == .None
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
		sys.region_unmap(was.files.channel, size_of(ipc.Fs_Channel) / sys.PAGE_BYTES)
	}
	if g_log.volume == number {
		log_leave()
	}
	p := &g_programs[was.program]
	for &link in g_links {
		if link.id == 0 || link.server != was.program {
			continue
		}
		if link.client >= 0 {
			m := ipc.Message{kind = .Disconnect, id = link.id}
			message_push(link.client, &m)
			// It may be waiting for a response, or ask before it has read that.
			if at, error := sys.region_map(link.region, {.Read, .Write}); error == .None {
				intrinsics.atomic_store(&(^ipc.Fs_Channel)(at).turn, .Closed)
				sys.region_unmap(at, u64(link.pages))
				sys.event_raise(g_programs[link.client].wake)
			}
		}
		sys.handle_close(link.region)
		link = {}
	}
	if p.task != 0 {
		program_stop(was.program)
	} else { // it had just ended, and was to start again
		program_forget(was.program)
	}
}

// As ipc.fs_call, but if the service ends meanwhile this starts it again, as nobody else would. One that
// does not respond is ended, so that it cannot stop everything here. Security 1.2
volume_call :: proc "contextless" (number: int, op: ipc.Fs_Op, path := "") -> ipc.Fs_Error {
	v := &g_volumes[number]
	c := v.files.channel
	if v.state != .Ready || c == nil || len(path) > ipc.PATH_BYTES_MOST {
		return .Not_Found
	}
	p := &g_programs[v.program]
	if p.task == 0 {
		p.again_us = 0
		if !service_start(v.program) {
			return .Broken
		}
	}
	c.op, c.path_count, c.modified = op, u32(copy(c.path[:], path)), 0
	intrinsics.atomic_store(&c.turn, .Requested)
	sys.event_raise(p.wake)
	end := ipc.now_us() + CALL_US
	for intrinsics.atomic_load(&c.turn) != .Responded {
		list := [2]sys.Handle{s.wake, p.task}
		index, error := sys.event_wait_any(list[:], end)
		if error == .Timeout {
			sys.task_stop(p.task)
			c.turn = .Idle
			return .Broken
		}
		if index == 1 {
			program_ended(v.program)
			p.again_us = 0
			if !service_start(v.program) {
				return .Broken
			}
		}
		if p.start != nil && p.start.request.turn == .Requested && p.start.request.op == .Ready { // one that started again
			request_end(p, p.start.request.error)
		}
	}
	sys.event_raise(s.wake) // whatever else that was for
	c.turn = .Idle
	return c.error
}

// The volume with the settings, which is the first that can be written, or -1.
volume_own :: proc "contextless" () -> int {
	for v, i in g_volumes {
		if v.state == .Ready && v.writable {
			return i
		}
	}
	return -1
}

pages_of :: proc "contextless" (bytes: u64) -> u64 {
	return (bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES
}

// A whole file, in memory of its own. 0 if it cannot be read, or is on the volume of the system and not as
// it was signed. It is checked where nobody can change it any more. Security 5.1
file_load :: proc "contextless" (volume: int, path: string) -> (region: sys.Handle, size: u64) {
	bytes: []u8
	g_start_error = .Not_Found
	region, bytes = file_read(volume, path)
	if region == 0 {
		return
	}
	good := volume != g_boot || manifest.check(g_signed, path, bytes)
	sys.region_unmap(raw_data(bytes), pages_of(u64(len(bytes))))
	if !good {
		sys.handle_close(region)
		g_start_error = .Broken
		serial_write(path, " is not as it was signed, and is not used")
		return 0, 0
	}
	return region, u64(len(bytes))
}

// The same without a check, and mapped here as well.
file_read :: proc "contextless" (volume: int, path: string) -> (region: sys.Handle, bytes: []u8) {
	if volume < 0 {
		return
	}
	FILE_BYTES_MOST :: 32 * 1024 * 1024 // our choice
	for _ in 0 ..< 2 { // once more, if the service ended meanwhile
		if error := volume_call(volume, .Open, path); error == .Broken {
			g_start_error = .Broken
			continue
		} else if error != .None {
			return
		}
		c := g_volumes[volume].files.channel
		size := c.size
		if c.is_directory || size == 0 || size > FILE_BYTES_MOST {
			return 0, nil
		}
		pages := pages_of(size)
		error: sys.Error
		if region, error = sys.region_new(pages); error != .None {
			start_error_know(error)
			return 0, nil
		}
		at: rawptr
		if at, error = sys.region_map(region, {.Read, .Write}); error != .None {
			sys.handle_close(region)
			return 0, nil
		}
		bytes = ([^]u8)(at)[:size]
		done := u64(0)
		for done < size {
			c.offset, c.count = done, ipc.FILE_BYTES
			if volume_call(volume, .Read) != .None {
				g_start_error = .Broken
				break
			}
			count := min(intrinsics.volatile_load(&c.count), ipc.FILE_BYTES) // once, as the service can still write there
			if count == 0 {
				break
			}
			done += u64(copy(bytes[done:], c.data.bytes[:count]))
		}
		if done == size {
			return
		}
		sys.region_unmap(at, pages)
		sys.handle_close(region)
	}
	return 0, nil
}

// Gives the wireless card its firmware, if there is one that waits for it. That is checked like a program. Drivers 16.2
firmware_give :: proc "contextless" () {
	if s.firmware == 0 {
		return
	}
	region, size := file_load(g_boot, ipc.FIRMWARE_FILE)
	if region == 0 {
		return
	}
	defer sys.handle_close(region)
	if size > s.firmware_pages * sys.PAGE_BYTES {
		return
	}
	from, no_from := sys.region_map(region, {.Read})
	to, no_to := sys.region_map(s.firmware, {.Read, .Write})
	if no_from == .None && no_to == .None {
		copy(([^]u8)(to)[:size], ([^]u8)(from)[:size])
		s.firmware_bytes = u32(size)
		if system_call(.Firmware) {
			sys.handle_close(s.firmware)
			s.firmware = 0
		}
	}
	if no_from == .None {
		sys.region_unmap(from, pages_of(size))
	}
	if no_to == .None {
		sys.region_unmap(to, s.firmware_pages)
	}
}

// A font of the system, for all who have a use for it. It is read when the first of them does.
Font_File :: struct {
	region: sys.Handle, // 0 if it could not be read
	bytes:  u32,
	tried:  bool, // once is enough, or a program could have us read a damaged one all day
}

font_load :: proc "contextless" (name: ipc.Font_Name) -> Font_File {
	@(static, rodata) paths := [ipc.Font_Name]string{
		.Mono       = "PROGRAMS/FONT.TTF",
		.Sans       = "PROGRAMS/SANS.TTF",
		.Serif      = "PROGRAMS/SERIF.TTF",
		.Sans_Bold  = "PROGRAMS/SANSBOLD.TTF",
		.Serif_Bold = "PROGRAMS/SERIFBLD.TTF",
	}
	font := &g_fonts[name]
	if !font.tried {
		region, bytes := file_load(g_boot, paths[name])
		font^ = {region, u32(bytes), true}
	}
	return font^
}

// -- Images of programs --

// Those from /PROGRAMS/, which nobody can change while we run.
g_images: [48]struct {
	name:   [32]u8,
	count:  int,
	region: sys.Handle,
}
g_loaded: sys.Handle // the last one from elsewhere

// From anywhere, loaded anew each time. 0 if there is none.
image_at :: proc "contextless" (volume: int, path: string) -> sys.Handle {
	if g_loaded != 0 {
		sys.handle_close(g_loaded)
	}
	g_loaded, _ = file_load(volume, path)
	return g_loaded
}

// By a name in /PROGRAMS/, of letters, digits, - and _, so that it cannot lead anywhere else.
image_named :: proc "contextless" (name: string) -> sys.Handle {
	g_start_error = .Not_Found
	if len(name) > len(g_images[0].name) {
		return 0
	}
	for c in transmute([]u8)name {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_':
		case: return 0
		}
	}
	for &image in g_images {
		if image.region != 0 && string(image.name[:image.count]) == name {
			return image.region
		}
	}
	free := -1
	for image, i in g_images {
		if image.region == 0 {
			free = i
			break
		}
	}
	path: [64]u8
	count := copy(path[:], "PROGRAMS/")
	count += copy(path[count:], name)
	count += copy(path[count:], ".EXE")
	if free < 0 {
		return image_at(g_boot, string(path[:count]))
	}
	region, _ := file_load(g_boot, string(path[:count]))
	if region != 0 {
		g_images[free].count = copy(g_images[free].name[:], name)
		g_images[free].region = region
	}
	return region
}
