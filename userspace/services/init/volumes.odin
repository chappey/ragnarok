package init

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"
import "lib:system/manifest"

// Volumes: each partition gets a file service of its own. init reads files only through these.
// [doc:services/02-init#2] (2.4)

Volume :: struct {
	state:     enum {
		None,
		Starting, // its service probes it
		Unread, // no service can read it
		Ready,
	},
	number:    u32, // of the partition
	serial:    u32,
	writable:  bool,
	is_fat:    bool,
	program:   int,
	files:     ipc.Files, // init's own connection
	asked_us:  u64, // since when it is Starting
	fat_broken: bool, // `fat` could not read it
	broken:    int, // failed reads in a row
	again_us:  u64, // when to probe it again after such a failure
	told:      bool, // the user was told
	load:      Load, // the file being read from it
}

g_volumes: [ipc.BLOCK_CHANNELS]Volume // the index is also the block channel
g_again_us: u64 // when to probe partitions again after a disk did not respond

READY_US :: u64(20_000_000) // our choice: how long the services wait for the other volumes
BROKEN_MOST :: 3 // our choice: tries for a volume that cannot be read
BROKEN_US :: u64(5_000_000) // our choice: the pause between them
CALL_US  :: u64(120_000_000) // our choice: for one response. A disk may take 30 s for a command. [doc:drivers#8] (8.4)

// Attaches new partitions, detaches those that are gone, and retries failed ones.
volumes_update :: proc "contextless" () {
	now := ipc.now_us()
	for v, i in g_volumes {
		if v.state != .None {
			p := intrinsics.volatile_load(&g_telemetry.partitions[v.number])
			if p.block_size == 0 || p.serial != v.serial {
				volume_detach(i) // its channel can be reused at once
			} else if v.state == .Starting && now - v.asked_us > CALL_US {
				volume_retry(i)
			}
		}
	}
	if now < g_again_us {
		return
	}
	// FAT first, as `exfat` itself is loaded from such a volume. Until the system is found, all others are
	// detached again, so that they cannot use up the channels.
	for number in u32(0) ..< ipc.PARTITIONS_MOST {
		p := intrinsics.volatile_load(&g_telemetry.partitions[number])
		if g_boot < 0 && p.doubt == .No_Gpt { // the system always is on a GPT disk. [doc:drivers#5] (5.7)
			continue
		}
		if p.block_size == 0 || volume_is_known(number) || (!g_began && g_boot < 0 && g_looked_at[number] == p.serial) {
			continue
		}
		volume_new({number = number, serial = p.serial, writable = bool(p.writable), is_fat = true})
	}
	for &v, i in g_volumes {
		if v.state == .Unread && v.is_fat && g_boot >= 0 {
			v.is_fat = false // FAT was tried
			volume_start(i)
		} else if v.state == .Unread && !v.is_fat && v.broken > 0 && !v.told {
			if v.broken < BROKEN_MOST {
				if now >= v.again_us {
					v.is_fat = true // FAT first again, as the format is still unknown
					volume_start(i)
				}
			} else if g_wm >= 0 { // sent once the window manager's queue has room
				v.told = message_push_optional(g_wm, &{kind = .Unread, volume = v.number})
			}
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

// Uses the first channel that the kernel can bind. A detached one stays busy until its last command is done.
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

// Detaches a volume and waits for its service to end, as that can access the disk until then.
volume_detach :: proc "contextless" (number: int) {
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

// Detaches a volume whose disk does not respond, to probe it again later.
volume_retry :: proc "contextless" (number: int) {
	serial_write("A disk does not respond, retrying")
	volume_detach(number)
	g_again_us = ipc.now_us() + TICK_US
}

// Detaches a volume without the system and remembers it, so that the search does not try it again.
volume_skip :: proc "contextless" (number: int) {
	g_looked_at[g_volumes[number].number] = g_volumes[number].serial
	volume_detach(number)
}

// Starts the service of a volume, which later sends Ready, or ends. Nothing waits for it, as a disk may
// be slow. If the channel cannot be bound, the state is None again.
volume_start :: proc "contextless" (number: int) {
	v := &g_volumes[number]
	s.channel, s.partition, s.writable, s.system = u32(number), v.number, b32(v.writable), false
	if !kernel_request(.Bind) {
		v^ = {}
		return
	}
	v.state = .Unread
	program := program_slot_new(.Volume, volume = number)
	if program < 0 {
		volume_start_failed(number)
		return
	}
	if !service_start(program) {
		program_free(program)
		volume_start_failed(number)
		return
	}
	v.state, v.program, v.asked_us = .Starting, program, ipc.now_us()
}

// Whether some volume is still being probed.
volumes_pending :: proc "contextless" () -> bool {
	for v in g_volumes {
		if v.state == .Starting || (v.state == .Unread && v.is_fat) {
			return true
		}
	}
	return false
}

// The service of a volume ended before it was Ready, or could not start. `broken`: it could not read the disk or the
// volume is damaged, rather than of another format. That may pass, so it is probed a few times before the user is told,
// and until the system is found for as long as it takes. [doc:services/02-init#2] (2.4)
volume_start_failed :: proc "contextless" (number: int, broken := false) {
	v := &g_volumes[number]
	v.state = .Unread
	if !g_began && g_boot < 0 {
		if broken { // it may be the system volume
			volume_retry(number)
		} else {
			volume_skip(number)
		}
		return
	}
	if v.is_fat {
		v.fat_broken = broken // `exfat` is tried next, and both count as one failure
	} else if broken || v.fat_broken {
		v.broken, v.again_us = v.broken + 1, ipc.now_us() + BROKEN_US
		if v.broken == BROKEN_MOST {
			serial_write("A volume cannot be read, skipping it")
		}
	}
}

// The service of a volume can read it, and serves requests from now on.
volume_ready :: proc "contextless" (number: int) {
	v := &g_volumes[number]
	v.state = .Ready
	v.files = volume_files(number) // without it, init loads nothing from this volume
	if g_boot < 0 && v.is_fat {
		g_start_error = .None
		if system_open(number) {
			g_boot = number
			backdrop_default()
		} else if !g_began && g_start_error == .Broken {
			volume_retry(number)
			return
		}
	}
	if !g_began && g_boot < 0 {
		volume_skip(number)
		return
	}
	if g_wm >= 0 {
		own_link(g_wm, ipc.SETTINGS_FILE)
	}
	if g_net >= 0 {
		own_link(g_net, ipc.WIFI_FILE, writable = true)
	}
	for other, i in g_programs { // these get every volume, if they have room for it
		if (other.kind == .Terminal || other.kind in BRIDGES) && other.task != 0 {
			volume_link(i, number)
		}
	}
}

// Opens init's own connection. Its channel is nil on failure.
volume_files :: proc "contextless" (number: int) -> ipc.Files {
	v := &g_volumes[number]
	link := files_link(-1, number, "", single = false, writable = v.writable)
	if link == nil {
		return {}
	}
	m := ipc.Message{id = link.id, volume = v.number, writable = b32(v.writable), peer = g_programs[v.program].wake, region = link.region}
	return ipc.files_open(&m)
}

// Waits for a program's Ready. False if it reports an error, ends or takes too long.
ready_wait :: proc "contextless" (p: ^Program, limit_us: u64) -> bool {
	r := &p.start.request
	end := ipc.now_us() + limit_us
	list := [2]sys.Handle{p.task, s.wake} // in this order, as in wait
	for intrinsics.atomic_load(&r.turn) != .Requested {
		if index, error := sys.event_wait_any(list[:], end); index != 1 || error != .None {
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
	load_end(&was.load)
	if was.files.channel != nil {
		sys.region_unmap(was.files.channel, size_of(ipc.Fs_Channel) / sys.PAGE_BYTES)
	}
	if g_log.volume == number {
		log_close()
	}
	p := &g_programs[was.program]
	for &link in g_links {
		if link.id == 0 || link.server != was.program {
			continue
		}
		if link.client >= 0 {
			m := ipc.Message{kind = .Disconnect, id = link.id}
			message_push(link.client, &m)
			// It may be waiting for a response, or send a request before reading the message.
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
	} else { // it had ended and was about to restart
		program_free(was.program)
	}
}

// Like ipc.fs_call, but restarts the service itself if it ends, and stops one that does not respond in
// time, so that it cannot block init. [doc:security#1] (1.2)
volume_call :: proc "contextless" (number: int, op: ipc.Fs_Op, path := "") -> ipc.Fs_Error {
	v := &g_volumes[number]
	if v.state != .Ready || v.files.channel == nil {
		return .Not_Found
	}
	for v.load.state == .Asks { // it uses the same connection
		volume_wait(number)
		load_update(number)
	}
	ipc.fs_begin(&v.files, op, path) or_return
	volume_wait(number)
	return ipc.fs_end(&v.files)
}

// Waits for the response of a file service.
volume_wait :: proc "contextless" (number: int) {
	v := &g_volumes[number]
	p := &g_programs[v.program]
	list := [2]sys.Handle{0, s.wake} // in this order, as in wait
	ends := 0
	for end := ipc.now_us() + CALL_US; ipc.fs_busy(&v.files); {
		if p.task == 0 {
			p.again_us = 0
			// Its replacement ended too, so give up here. `wait` goes on restarting it.
			if ends > 1 || !service_start(v.program) {
				p.again_us = ipc.now_us() + 1_000_000
				v.files.channel.error = .Broken
				intrinsics.atomic_store(&v.files.channel.turn, .Responded)
				break
			}
		}
		list[0] = p.task
		index, error := sys.event_wait_any(list[:], end)
		if error == .Timeout {
			sys.task_stop(p.task) // its replacement responds Broken
			end = ipc.now_us() + CALL_US
		}
		if index == 0 {
			ends += 1
			program_ended(v.program)
		} else {
			ready_respond(p)
		}
	}
	sys.event_raise(s.wake) // whatever else that was for
}

// Responds to the Ready of a restarted service, for loops in which requests_handle does not run.
ready_respond :: proc "contextless" (p: ^Program) {
	if p.start != nil && intrinsics.atomic_load(&p.start.request.turn) == .Requested && p.start.request.op == .Ready {
		request_end(p, p.start.request.error)
	}
}

// The first writable volume, which has the settings, or -1.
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

// Loads a whole file into a new region. 0 if it cannot be read, or is on the system volume and fails its
// signature check. The check is done on our private copy. [doc:security#5] (5.1)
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
		serial_write(path, " fails its signature check, not used")
		return 0, 0
	}
	return region, u64(len(bytes))
}

// The same without the check. The region is still mapped here.
file_read :: proc "contextless" (volume: int, path: string) -> (region: sys.Handle, bytes: []u8) {
	if load := load_get(volume, .Open, path); load != nil {
		region, bytes = load.region, load.bytes
		if load.error == .Broken || load.error == .No_Memory || load.error == .Full {
			g_start_error = load.error
		}
		load.region, load.bytes = 0, nil
		load_end(load)
	}
	return
}

folder_make :: proc "contextless" (volume: int, path: string) {
	if load := load_get(volume, .Make_Directory, path); load != nil {
		load_end(load)
	}
}

/*
Work for a volume in the background, one at a time: reading a whole file, or making a folder. A request that needs it is
retried from the start after each event until the load is done. So a waiting request has no state here, and its program can
end at any time. [doc:services/02-init#2] (2.12)
*/
Load :: struct {
	state:      enum {
		None,
		Asks,
		Done, // until taken, or discarded by loads_discard
	},
	op:         ipc.Fs_Op, // .Open or .Make_Directory
	path_count: int,
	path:       [ipc.PATH_BYTES_MOST]u8,
	asked_us:   u64,
	region:     sys.Handle, // for the file, once it is open
	bytes:      []u8, // the same, mapped
	done:       int,
	error:      ipc.Fs_Error,
	again:      bool, // this is the second try, after the service ended during the first
}

FILE_BYTES_MOST :: 32 * 1024 * 1024 // our choice

g_can_wait: bool // the current work can be retried later, so it must not wait for a disk
g_waits:    bool // it needs a disk, and has to be retried

// Returns the finished load, starting it if needed. Nil on failure, or with g_waits set to try again later.
load_get :: proc "contextless" (volume: int, op: ipc.Fs_Op, path: string) -> ^Load {
	if volume < 0 || len(path) > ipc.PATH_BYTES_MOST {
		return nil
	}
	for {
		v := &g_volumes[volume]
		load := &v.load
		if v.state != .Ready || v.files.channel == nil {
			return nil
		}
		ours := load.op == op && string(load.path[:load.path_count]) == path
		if load.state == .Done && ours {
			return load
		}
		if load.state == .Done && !g_can_wait {
			load_end(load)
		}
		if load.state == .None {
			load.op, load.path_count = op, copy(load.path[:], path)
			load_begin(v, op, path)
			continue
		}
		if g_can_wait {
			g_waits = true
			return nil
		}
		volume_wait(volume)
		load_update(volume)
	}
}

load_begin :: proc "contextless" (v: ^Volume, op: ipc.Fs_Op, path := "") {
	v.load.state, v.load.asked_us = .Asks, ipc.now_us()
	if error := ipc.fs_begin(&v.files, op, path); error != .None {
		v.load.state, v.load.error = .Done, error
	}
}

// Does the next step of a load once the service has responded.
load_update :: proc "contextless" (volume: int) {
	v := &g_volumes[volume]
	load, c := &v.load, v.files.channel
	if load.state != .Asks {
		return
	}
	if ipc.fs_busy(&v.files) {
		if ipc.now_us() - load.asked_us > CALL_US { // as in volume_wait
			load.asked_us = ipc.now_us()
			sys.task_stop(g_programs[v.program].task)
		}
		return
	}
	load.error = ipc.fs_end(&v.files)
	if load.error == .None && load.op == .Open {
		if load.region == 0 {
			load.error = load_alloc(load, c.size, bool(c.is_directory))
		} else {
			count := copy(load.bytes[load.done:], c.data.bytes[:min(intrinsics.volatile_load(&c.count), ipc.FILE_BYTES)])
			load.done += count
			if count == 0 {
				load.error = .Broken
			}
		}
		if load.error == .None && load.done < len(load.bytes) {
			c.offset, c.count = u64(load.done), ipc.FILE_BYTES
			load_begin(v, .Read)
			return
		}
	}
	if load.error != .None && load.region != 0 {
		load_free(load)
	}
	if (load.error == .Broken || load.error == .Not_Open) && !load.again {
		load.again = true
		load_begin(v, load.op, string(load.path[:load.path_count]))
		return
	}
	load.state = .Done
}

// Allocates and maps the region for a file.
load_alloc :: proc "contextless" (load: ^Load, size: u64, is_directory: bool) -> ipc.Fs_Error {
	if is_directory || size == 0 || size > FILE_BYTES_MOST {
		return .Not_Found
	}
	region, error := sys.region_new(pages_of(size))
	if error != .None {
		return .No_Memory if error == .No_Memory else .Full
	}
	at, no_room := sys.region_map(region, {.Read, .Write})
	if no_room != .None {
		sys.handle_close(region)
		return .No_Memory
	}
	load.region, load.bytes, load.done = region, ([^]u8)(at)[:size], 0
	return .None
}

load_free :: proc "contextless" (load: ^Load) {
	if load.region != 0 {
		sys.region_unmap(raw_data(load.bytes), pages_of(u64(len(load.bytes))))
		sys.handle_close(load.region)
	}
	load.region, load.bytes, load.done = 0, nil, 0
}

// Frees a load, and wakes init as another may be waiting for the volume.
load_end :: proc "contextless" (load: ^Load) {
	load_free(load)
	if load.state != .None {
		sys.event_raise(s.wake)
	}
	load.state, load.error, load.again = .None, .None, false
}

// Discards finished loads that no waiting request has taken.
loads_discard :: proc "contextless" () {
	for &v in g_volumes {
		if v.load.state == .Done {
			load_end(&v.load)
		}
	}
}

// Loads the firmware of the wireless card, if the kernel asks for it. It has to be signed. [doc:drivers#16] (16.2)
firmware_load :: proc "contextless" () {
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
		if kernel_request(.Firmware) {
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

// A system font, shared by all programs and loaded on first use.
Font_File :: struct {
	region: sys.Handle, // 0 if it could not be loaded
	bytes:  u32,
	tried:  bool, // not tried again, or a program could have us read a damaged one forever
}

font_load :: proc "contextless" (name: ipc.Font_Name) -> Font_File {
	@(static, rodata) paths := [ipc.Font_Name]string{
		.Mono       = ipc.PROGRAMS_FOLDER + "/font.ttf",
		.Sans       = ipc.PROGRAMS_FOLDER + "/sans.ttf",
		.Serif      = ipc.PROGRAMS_FOLDER + "/serif.ttf",
		.Sans_Bold  = ipc.PROGRAMS_FOLDER + "/sansbold.ttf",
		.Serif_Bold = ipc.PROGRAMS_FOLDER + "/serifbld.ttf",
	}
	font := &g_fonts[name]
	if !font.tried && g_boot >= 0 { // without the system volume, this does not count as a try
		region, bytes := file_load(g_boot, paths[name])
		if g_waits {
			return {}
		}
		font^ = {region, u32(bytes), true}
	}
	return font^
}

// -- Images of programs --

// Cache of images from /programs/, which cannot change while the system runs.
g_images: [48]struct {
	name:   [32]u8,
	count:  int,
	region: sys.Handle,
}
g_loaded: [ipc.STAGES_MOST]struct { // images from elsewhere, for one request at a time
	region: sys.Handle,
	volume: int,
	count:  int,
	path:   [ipc.PATH_BYTES_MOST]u8,
}
g_loaded_for: int // the program with that request, or -1

// An image from any path, loaded again for each request. 0 if it cannot be loaded.
image_load :: proc "contextless" (number: int, volume: int, path: string) -> sys.Handle {
	if g_loaded_for >= 0 && g_loaded_for != number {
		g_waits = true
		return 0
	}
	g_loaded_for = number
	for &image in g_loaded {
		if image.region == 0 {
			image.region, _ = file_load(volume, path)
			image.volume, image.count = volume, copy(image.path[:], path)
			return image.region
		}
		if image.volume == volume && string(image.path[:image.count]) == path {
			return image.region
		}
	}
	return 0 // more paths than stages: the program has changed its request meanwhile
}

// Frees the images of a program's request, once that or the program has ended.
images_release :: proc "contextless" (number: int) {
	if g_loaded_for == number {
		for &image in g_loaded {
			if image.region != 0 {
				sys.handle_close(image.region)
				image.region = 0
			}
		}
		g_loaded_for = -1
		sys.event_raise(s.wake) // another request may be waiting for g_loaded
	}
}

// An image from /programs/. Only letters, digits, - and _ are allowed, so the name cannot be a path.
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
	path: [64]u8
	count := copy(path[:], ipc.PROGRAMS_FOLDER + "/")
	count += copy(path[count:], name)
	count += copy(path[count:], ".exe")
	region, _ := file_load(g_boot, string(path[:count]))
	if region != 0 {
		@(static) next: int // the slot to reuse next, the oldest once all are in use
		image := &g_images[next]
		if image.region != 0 {
			sys.handle_close(image.region)
		}
		image.count, image.region = copy(image.name[:], name), region
		next = (next + 1) % len(g_images)
	}
	return region
}
