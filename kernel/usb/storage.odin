#+private
package usb

// USB disks: SCSI commands over Bulk-Only Transport. Each logical unit is a disk of the block package. A device
// runs one command at a time, under a mutex, with one data buffer. [doc:drivers#6]

import "kernel:arch"
import "kernel:block"
import "kernel:dsa"
import "kernel:log"
import "kernel:thread"

BOUNCE_BYTES :: 64 * 1024 // the most that one bulk transfer moves. [doc:drivers#2] (2.3)
READY_TRIES  :: 3 // our choice: the first command after a reset always fails
BROKEN_MOST  :: 3 // our choice: transport failures before a unit is given up

Storage :: struct {
	mutex:     thread.Mutex,
	device:    ^Device,
	interface: u8,
	into:      u8, // the endpoint addresses
	out:       u8,
	tag:       u32,
	wrappers:  []u8, // the command wrapper, and at WRAPPER_GAP the status wrapper
	bounce:    []u8, // aligned to its size, so that it never crosses a 64 KiB boundary
	units:     [LUNS_MOST]Unit,
	waiting:   bit_set[0 ..< LUNS_MOST], // units that are not ready
	open:      bit_set[0 ..< LUNS_MOST], // units added to block, or about to be. This and `gone` need the mutex
	gone:      bit_set[0 ..< LUNS_MOST], // open units whose medium was removed or may have changed
	broken:    int, // failures in a row while polling
	sense:     u8, // the sense key of the last command, 0 for none, or SENSE_UNKNOWN
}

WRAPPER_GAP :: 64

// One logical unit, a disk of block
Unit :: struct {
	storage: ^Storage,
	lun:     u8,
	disk:    block.Disk, // zero until the unit is ready
	no_sync: bool, // SYNCHRONIZE CACHE is not supported
}

Bulk_Endpoint :: struct {
	address: u8,
	packet:  u16,
	burst:   u8,
}

Direction :: enum u8 {
	In, // from the device
	Out,
}

Outcome :: enum u8 {
	Good,
	Refused, // the device says the command failed
	Broken, // the transport failed, and has been reset
}

// The mass storage interface and its bulk endpoints. The address of a missing endpoint is 0.
Storage_Interface :: struct {
	number:    u8,
	into, out: Bulk_Endpoint,
}

// Starts the disks of a device, if it has any.
storage_start :: proc "contextless" (d: ^Device, configuration: []u8) {
	interface, found := storage_find(configuration, super = d.route.speed >= .Super)
	if !found {
		return
	}
	into, out := interface.into, interface.out
	if into.address == 0 || out.address == 0 {
		attach_warn(d.route, "a disk without both bulk endpoints")
		return
	}
	if !d.host.bulk_open(d.host, d.number, into.address, into.packet, into.burst) ||
	   !d.host.bulk_open(d.host, d.number, out.address, out.packet, out.burst) {
		attach_warn(d.route, "cannot open the endpoints of a disk")
		d.refused = true
		return
	}

	s, bounce := device_push(d, Storage), dsa.arena_push(&d.memory, BOUNCE_BYTES, BOUNCE_BYTES)
	if s == nil || bounce == nil {
		attach_warn(d.route, "out of memory for the disk")
		return
	}
	s^ = {
		device    = d,
		interface = interface.number,
		into      = into.address,
		out       = out.address,
		wrappers  = d.buffer[d.taken:][:WRAPPER_GAP + size_of(Status_Wrapper)],
		bounce    = bounce,
	}
	units_find(s)
	d.storage = s
	for _ in 0 ..< READY_TRIES {
		storage_poll(s) or_break
	}
}

// Finds the first interface with a supported protocol, and its first endpoint of each direction.
// [spec:usb-bot-1.0#4]
storage_find :: proc "contextless" (configuration: []u8, super: bool) -> (found: Storage_Interface, ok: bool) {
	inside := false // within that interface
	last: ^Bulk_Endpoint // the endpoint that a companion descriptor describes
	r := dsa.Reader{data = configuration}
	for r.at < len(r.data) {
		type, body := descriptor_next(&r) or_break
		switch type {
		case DESCRIPTOR_INTERFACE:
			interface, good := interface_read(body)
			inside = !ok && good && interface.alternate == 0 && interface.class == CLASS_MASS_STORAGE &&
			         interface.subclass == SUBCLASS_SCSI && interface.protocol == PROTOCOL_BULK_ONLY
			if inside {
				found.number, ok = interface.number, true
			}
			last = nil
		case DESCRIPTOR_ENDPOINT:
			last = nil
			endpoint, good := endpoint_read(body)
			packet := endpoint.packet & 0x7FF
			if !inside || !good || endpoint.kind != .Bulk || packet > 1024 {
				continue
			}
			into := &found.into if endpoint.address & 0x80 != 0 else &found.out
			if into.address == 0 {
				into^ = {address = endpoint.address, packet = packet}
				last = into
			}
		case DESCRIPTOR_ENDPOINT_COMPANION: // [spec:usb-3.2#9.6.7]
			burst := dsa.reader_read(&body, u8)
			if last != nil && !body.failed && super {
				last.burst = min(burst, 15)
			}
			last = nil
		}
	}
	return
}

// Finds the logical units that are disks.
units_find :: proc "contextless" (s: ^Storage) {
	// A device with one unit may stall this request. [spec:usb-bot-1.0#3.2]
	d := s.device
	highest := d.buffer[d.taken + 128:][:1]
	d.taken += 192 // the wrappers and this byte stay ours
	highest[0] = 0
	units := 1
	if request(d, 0xA1, GET_MAX_LUN, 0, u16(s.interface), highest) {
		units = min(int(highest[0]) + 1, LUNS_MOST)
	}
	for lun in 0 ..< units {
		inquiry := [6]u8{INQUIRY, 0, 0, 0, INQUIRY_BYTES, 0}
		// Zero is a direct access device, connected. [spec:scsi#3.6.2]
		if storage_command(s, u8(lun), inquiry[:], INQUIRY_BYTES) && s.bounce[0] == 0 {
			s.waiting += {lun}
		}
	}
}

// Removes disks whose medium is gone, and polls the units that are not ready, such as an empty card reader. True if
// some are still not ready. [doc:drivers#6] (6.4)
storage_poll :: proc "contextless" (s: ^Storage) -> bool {
	for lun in 0 ..< LUNS_MOST {
		thread.mutex_lock(&s.mutex)
		is_gone := lun in s.gone
		thread.mutex_unlock(&s.mutex)
		if is_gone { // reads and writes fail until block has removed the disk
			log.line("INFO", "USB: the medium of a disk was removed or changed")
			block.unregister(s.units[lun].disk)
			s.units[lun] = {}
			thread.mutex_lock(&s.mutex)
			s.open -= {lun}
			s.gone -= {lun}
			thread.mutex_unlock(&s.mutex)
			s.waiting += {lun}
		}
		if lun not_in s.waiting {
			continue
		}
		ready := [6]u8{TEST_UNIT_READY, 0, 0, 0, 0, 0}
		thread.mutex_lock(&s.mutex)
		_, outcome := storage_transport(s, u8(lun), ready[:], 0)
		if outcome == .Refused {
			storage_sense(s, u8(lun))
		}
		thread.mutex_unlock(&s.mutex)
		switch outcome {
		case .Good:
			s.waiting -= {lun}
			unit_open(s, u8(lun))
			s.broken = 0
		case .Refused:
			s.broken = 0
		case .Broken:
			s.broken += 1
			if s.broken == BROKEN_MOST {
				attach_warn(s.device.route, "a disk does not respond")
				s.waiting = {}
			}
		}
	}
	return s.waiting != {}
}

// Called after host.detach, so that pending reads fail soon.
storage_detach :: proc "contextless" (s: ^Storage) {
	for unit in s.units {
		if unit.disk != {} {
			block.unregister(unit.disk)
		}
	}
}

@(private)
g_scan: block.Scan

// Reads the size of a unit and adds it to block.
unit_open :: proc "contextless" (s: ^Storage, lun: u8) {
	last, block_size, ok := unit_size(s, lun)
	// The size in bytes must fit in 64 bits.
	if !ok || block_size < 512 || block_size > 4096 || block_size & (block_size - 1) != 0 ||
	   last >= max(u64) / u64(block_size) {
		log.line("WARN", "USB: a disk has an invalid size")
		return
	}
	unit := &s.units[lun]
	unit.storage, unit.lun = s, lun
	thread.mutex_lock(&s.mutex)
	s.open += {int(lun)} // from here on, a changed medium is detected and gets no commands
	thread.mutex_unlock(&s.mutex)
	unit.disk, ok = block.register({"usb", unit, block_size, last + 1, storage_read, storage_write, nil}, &g_scan)
	if !ok {
		log.line("WARN", "USB: too many disks")
	}
}

unit_size :: proc "contextless" (s: ^Storage, lun: u8) -> (last: u64, block_size: u32, ok: bool) {
	thread.mutex_lock(&s.mutex)
	defer thread.mutex_unlock(&s.mutex)
	short := [10]u8{0 = READ_CAPACITY_10}
	storage_command(s, lun, short[:], size_of(Capacity_10)) or_return
	size := (^Capacity_10)(raw_data(s.bounce))
	last, block_size = u64(size.last_block), u32(size.block_size)
	if last == u64(max(u32)) {
		long := Capacity_Command_16{code = SERVICE_ACTION, action = READ_CAPACITY_16, bytes = size_of(Capacity_16)}
		storage_command(s, lun, ([^]u8)(&long)[:size_of(long)], size_of(Capacity_16)) or_return
		wide := (^Capacity_16)(raw_data(s.bounce))
		last, block_size = u64(wide.last_block), u32(wide.block_size)
	}
	return last, block_size, true
}

// A block.Read_Proc.
storage_read :: proc "contextless" (dev: ^block.Device, lba: u64, count: u32, buf: rawptr) -> bool {
	return storage_transfer(dev, lba, count, buf, .In)
}

// A block.Write_Proc.
storage_write :: proc "contextless" (dev: ^block.Device, lba: u64, count: u32, buf: rawptr) -> bool {
	if count > 0 {
		return storage_transfer(dev, lba, count, buf, .Out)
	}
	unit := (^Unit)(dev.driver_data)
	thread.mutex_lock(&unit.storage.mutex)
	defer thread.mutex_unlock(&unit.storage.mutex)
	if int(unit.lun) in unit.storage.gone {
		return false
	}
	if unit.no_sync {
		return true
	}
	command := Block_Command_10{code = SYNCHRONIZE_CACHE_10} // block 0 and a count of 0 mean the whole disk
	if storage_command(unit.storage, unit.lun, ([^]u8)(&command)[:size_of(command)], 0) {
		return true
	}
	// Many flash drives do not support the command. For those, a completed write has to be enough.
	unit.no_sync = unit.storage.sense == SENSE_ILLEGAL
	if unit.no_sync {
		log.line("INFO", "USB: a disk does not support SYNCHRONIZE CACHE")
	}
	return unit.no_sync
}

storage_transfer :: proc "contextless" (dev: ^block.Device, lba: u64, count: u32, buf: rawptr, direction: Direction) -> bool {
	if lba >= dev.total_blocks || u64(count) > dev.total_blocks - lba {
		return false
	}
	unit := (^Unit)(dev.driver_data)
	s := unit.storage
	most := u32(BOUNCE_BYTES) / dev.block_size
	for done := u32(0); done < count; {
		blocks := min(count - done, most)
		first := lba + u64(done)
		bytes := int(blocks * dev.block_size)
		memory := ([^]u8)(buf)[int(done) * int(dev.block_size):][:bytes]

		thread.mutex_lock(&s.mutex)
		defer thread.mutex_unlock(&s.mutex) // at the end of each iteration
		if int(unit.lun) in s.gone {
			return false
		}
		if direction == .Out {
			arch.bytes_copy(s.bounce, memory)
		}
		ok: bool
		if first + u64(blocks - 1) <= u64(max(u32)) {
			command := Block_Command_10{code = READ_10 if direction == .In else WRITE_10, lba = u32be(first), blocks = u16be(blocks)}
			ok = storage_command(s, unit.lun, ([^]u8)(&command)[:size_of(command)], bytes, direction)
		} else {
			command := Block_Command_16{code = READ_16 if direction == .In else WRITE_16, lba = u64be(first), blocks = u32be(blocks)}
			ok = storage_command(s, unit.lun, ([^]u8)(&command)[:size_of(command)], bytes, direction)
		}
		if !ok {
			log.line("WARN", "USB: a disk read failed" if direction == .In else "USB: a disk write failed")
			return false
		}
		if direction == .In {
			arch.bytes_copy(memory, s.bounce)
		}
		done += blocks
	}
	return true
}

/*
A command that must move all of its data, tried once more if it does not. Drivers 6.3
It does not retry if the medium of an open unit may have changed: block still has the partitions of the old medium, and
the retry would write to the new one at those offsets. Drivers 6.4
*/
// [doc:drivers#6] (6.3), [doc:drivers#6] (6.4)
storage_command :: proc "contextless" (s: ^Storage, lun: u8, command: []u8, bytes: int, direction := Direction.In) -> bool {
	for _ in 0 ..< 2 {
		s.sense = 0
		moved, outcome := storage_transport(s, lun, command, bytes, direction)
		if outcome == .Good && moved == bytes {
			return true
		}
		if outcome == .Refused {
			storage_sense(s, lun)
			if int(lun) in s.open && (s.sense == SENSE_NOT_READY || s.sense == SENSE_ATTENTION || s.sense == SENSE_UNKNOWN) {
				s.gone += {int(lun)}
				ports_changed() // storage_poll removes the disk, as it has to wait for this caller
				break
			}
		}
	}
	return false
}

// Reads the sense data of a failure, which also clears it, and sets s.sense.
storage_sense :: proc "contextless" (s: ^Storage, lun: u8) {
	command := [6]u8{REQUEST_SENSE, 0, 0, 0, SENSE_BYTES, 0}
	moved, outcome := storage_transport(s, lun, command[:], SENSE_BYTES)
	s.sense = s.bounce[2] & 0xF if outcome == .Good && moved > 2 && s.bounce[0] & 0x7F == SENSE_FIXED else SENSE_UNKNOWN
}

/*
Runs one command: command wrapper, data to or from the start of the bounce buffer, status wrapper.
USB Mass Storage Class Bulk-Only Transport 1.0, 5.3, 6.3 and 6.5
*/
// [spec:usb-bot-1.0#5.3], [spec:usb-bot-1.0#6.3], [spec:usb-bot-1.0#6.5]
storage_transport :: proc "contextless" (s: ^Storage, lun: u8, command: []u8, bytes: int, direction := Direction.In) -> (moved: int, outcome: Outcome) {
	s.tag += 1
	wrapper := (^Command_Wrapper)(raw_data(s.wrappers))
	wrapper^ = {
		signature     = COMMAND_SIGNATURE,
		tag           = s.tag,
		length        = u32(bytes),
		flags         = DATA_IN if bytes > 0 && direction == .In else 0,
		lun           = lun,
		command_bytes = u8(len(command)),
	}
	copy(wrapper.command[:], command)
	sent, result := storage_bulk(s, s.out, s.wrappers[:size_of(Command_Wrapper)])
	if result != .Done || sent != size_of(Command_Wrapper) {
		storage_reset(s)
		return 0, .Broken
	}

	if bytes > 0 {
		endpoint := s.into if direction == .In else s.out
		moved, result = storage_bulk(s, endpoint, s.bounce[:bytes])
		// A device may stall to end the data stage early. The status still follows.
		if result == .Failed || (result == .Stalled && !endpoint_clear_halt(s.device, endpoint)) {
			storage_reset(s)
			return 0, .Broken
		}
	}

	buffer := s.wrappers[WRAPPER_GAP:][:size_of(Status_Wrapper)]
	got: int
	got, result = storage_bulk(s, s.into, buffer)
	if result == .Stalled && endpoint_clear_halt(s.device, s.into) {
		got, result = storage_bulk(s, s.into, buffer)
	}
	status := (^Status_Wrapper)(raw_data(buffer))
	if result != .Done || got != size_of(Status_Wrapper) || status.signature != STATUS_SIGNATURE ||
	   status.tag != s.tag || status.status > STATUS_FAILED || status.residue > u32(bytes) {
		storage_reset(s)
		return 0, .Broken
	}
	moved = min(moved, bytes - int(status.residue))
	return moved, .Good if status.status == STATUS_PASSED else .Refused
}

// Reset recovery. [spec:usb-bot-1.0#5.3.4]
storage_reset :: proc "contextless" (s: ^Storage) {
	log.line("WARN", "USB: resetting a disk")
	request(s.device, 0x21, BULK_ONLY_RESET, 0, u16(s.interface))
	endpoint_clear_halt(s.device, s.into)
	endpoint_clear_halt(s.device, s.out)
}

storage_bulk :: proc "contextless" (s: ^Storage, address: u8, data: []u8) -> (int, Result) {
	return s.device.host.bulk(s.device.host, s.device.number, address, data)
}
