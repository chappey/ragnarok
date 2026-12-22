#+private
package usb

// USB disks, read only: Bulk-Only Transport with SCSI commands, each unit a disk of block. A
// device has one mutex, one command at a time and one buffer for its data. Drivers 6

import "base:intrinsics"
import "../arch"
import "../base"
import "../block"
import "../memory"
import "../thread"

BOUNCE_BYTES :: 64 * 1024 // the most one bulk transfer may carry. Drivers 2.3
READY_MS     :: u64(5_000) // Drivers 6.4
READY_GAP_MS :: u64(100) // our choice

// Aligned to its size, so that it never crosses a 64 KiB boundary.
Bounce :: struct #align (BOUNCE_BYTES) {
	bytes: [BOUNCE_BYTES]u8,
}

Storage :: struct {
	mutex:     thread.Mutex,
	host:      ^Host,
	number:    u8, // of the device
	interface: u8,
	into:      u8, // the endpoint addresses
	out:       u8,
	tag:       u32,
	wrappers:  []u8, // the command wrapper, then the status wrapper at WRAPPER_GAP
	bounce:    []u8,
}

#assert(align_of(Bounce) == BOUNCE_BYTES)

WRAPPER_GAP :: 64

// What block knows as one disk.
Unit :: struct {
	storage: ^Storage,
	lun:     u8,
}

Bulk_Endpoint :: struct {
	address: u8,
	packet:  u16,
	burst:   u8,
}

Outcome :: enum u8 {
	Good,
	Refused, // the device says the command failed
	Broken, // the transport failed, and has been reset
}

// Starts the disks of a device, or returns false if it has no interface for this driver.
storage_start :: proc "contextless" (d: ^Device, configuration: []u8) -> bool {
	found, inside := false, false
	interface: u8
	into, out: Bulk_Endpoint
	last: ^Bulk_Endpoint // the one a companion descriptor would belong to
	r := base.Reader{data = configuration}
	for r.at < len(r.data) {
		start := r.at
		length := int(base.reader_read(&r, u8))
		type := base.reader_read(&r, u8)
		if length < 2 || !base.reader_skip(&r, length - 2) {
			break
		}
		body := base.Reader{data = configuration[start:][:length], at = 2}
		switch type {
		case DESCRIPTOR_INTERFACE: // USB 2.0, 9.6.5
			number := base.reader_read(&body, u8)
			alternate := base.reader_read(&body, u8)
			base.reader_skip(&body, 1)
			class := base.reader_read(&body, u8)
			subclass := base.reader_read(&body, u8)
			protocol := base.reader_read(&body, u8)
			inside = !found && !body.failed && alternate == 0 && class == CLASS_MASS_STORAGE &&
			         subclass == SUBCLASS_SCSI && protocol == PROTOCOL_BULK_ONLY
			if inside {
				found, interface = true, number
			}
			last = nil
		case DESCRIPTOR_ENDPOINT: // USB 2.0, 9.6.6
			address := base.reader_read(&body, u8)
			attributes := base.reader_read(&body, u8)
			packet := base.reader_read(&body, u16) & 0x7FF
			last = nil
			if !inside || body.failed || attributes & 3 != 2 || address & 0xF == 0 || packet == 0 || packet > 1024 {
				continue
			}
			// The first of each direction. USB Mass Storage Class Bulk-Only Transport 1.0, 4
			endpoint := &into if address & 0x80 != 0 else &out
			if endpoint.address == 0 {
				endpoint^ = {address = address, packet = packet}
				last = endpoint
			}
		case DESCRIPTOR_ENDPOINT_COMPANION: // USB 3.2, 9.6.7
			burst := base.reader_read(&body, u8)
			if last != nil && !body.failed && d.place.speed >= .Super {
				last.burst = min(burst, 15)
			}
			last = nil
		}
	}
	if !found {
		return false
	}
	if into.address == 0 || out.address == 0 {
		attach_failed(d.place, "a disk without both bulk endpoints")
		return true
	}
	if !configuration_set(d, configuration) ||
	   !d.host.bulk_open(d.host, d.number, into.address, into.packet, into.burst) ||
	   !d.host.bulk_open(d.host, d.number, out.address, out.packet, out.burst) {
		attach_failed(d.place, "the disk does not start")
		return true
	}

	s := &memory.boot_push(Storage, 1)[0]
	s^ = {
		host      = d.host,
		number    = d.number,
		interface = interface,
		into      = into.address,
		out       = out.address,
		wrappers  = d.buffer[d.used:][:WRAPPER_GAP + size_of(Status_Wrapper)],
		bounce    = memory.boot_push(Bounce, 1)[0].bytes[:],
	}

	// A device with one unit may refuse the question. Bulk-Only Transport 1.0, 3.2
	answer := d.buffer[d.used + 128:][:1]
	answer[0] = 0
	units := 1
	if request(d, 0xA1, GET_MAX_LUN, 0, u16(interface), answer) {
		units = min(int(answer[0]) + 1, LUNS_MOST)
	}

	waiting: bit_set[0 ..< LUNS_MOST]
	for lun in 0 ..< units {
		inquiry := [6]u8{INQUIRY, 0, 0, 0, INQUIRY_BYTES, 0}
		// Zero is a direct access device, connected. SCSI Commands Reference Manual J, 3.6.2
		if storage_command(s, u8(lun), inquiry[:], INQUIRY_BYTES) && s.bounce[0] == 0 {
			waiting += {lun}
		}
	}

	// All units are asked in turn, so that empty ones cost their time once. Drivers 6.4
	end := arch.tsc_us() + READY_MS * 1000
	for {
		for lun in 0 ..< units {
			if lun not_in waiting {
				continue
			}
			ready := [6]u8{TEST_UNIT_READY, 0, 0, 0, 0, 0}
			if _, outcome := storage_transport(s, u8(lun), ready[:], 0); outcome == .Good {
				waiting -= {lun}
				unit_open(s, u8(lun))
			} else if outcome == .Refused {
				storage_sense(s, u8(lun))
			}
		}
		if waiting == {} {
			break
		}
		if arch.tsc_us() >= end {
			attach_failed(d.place, "a disk is not ready")
			break
		}
		thread.sleep_ms(READY_GAP_MS)
	}
	return true
}

// Learns the size of a unit and gives it to block.
unit_open :: proc "contextless" (s: ^Storage, lun: u8) {
	short := [10]u8{0 = READ_CAPACITY_10}
	if !storage_command(s, lun, short[:], size_of(Capacity_10)) {
		base.log_line("WARN", "USB: a disk does not tell its size")
		return
	}
	answer := (^Capacity_10)(raw_data(s.bounce))
	last, block_size := u64(answer.last_block), u32(answer.block_size)
	if last == u64(max(u32)) {
		long := Capacity_Command_16{code = SERVICE_ACTION, action = READ_CAPACITY_16, bytes = size_of(Capacity_16)}
		if !storage_command(s, lun, ([^]u8)(&long)[:size_of(long)], size_of(Capacity_16)) {
			base.log_line("WARN", "USB: a disk does not tell its size")
			return
		}
		wide := (^Capacity_16)(raw_data(s.bounce))
		last, block_size = u64(wide.last_block), u32(wide.block_size)
	}
	// The size in bytes must fit 64 bits.
	if block_size < 512 || block_size > 4096 || block_size & (block_size - 1) != 0 ||
	   last >= max(u64) / u64(block_size) {
		base.log_line("WARN", "USB: a disk has an unsupported size")
		return
	}
	unit := &memory.boot_push(Unit, 1)[0]
	unit^ = {s, lun}
	if block.register("usb", unit, block_size, last + 1, storage_read) == nil {
		base.log_line("WARN", "USB: no room for another disk")
	}
}

// A block.Read_Proc.
storage_read :: proc "contextless" (dev: ^block.Device, lba: u64, count: u32, buf: rawptr) -> bool {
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

		thread.mutex_lock(&s.mutex)
		defer thread.mutex_unlock(&s.mutex) // at the end of this turn
		ok: bool
		if first + u64(blocks - 1) <= u64(max(u32)) {
			command := Read_Command_10{code = READ_10, lba = u32be(first), blocks = u16be(blocks)}
			ok = storage_command(s, unit.lun, ([^]u8)(&command)[:size_of(command)], bytes)
		} else {
			command := Read_Command_16{code = READ_16, lba = u64be(first), blocks = u32be(blocks)}
			ok = storage_command(s, unit.lun, ([^]u8)(&command)[:size_of(command)], bytes)
		}
		if !ok {
			base.log_line("WARN", "USB: a disk read failed")
			return false
		}
		to := rawptr(uintptr(buf) + uintptr(done) * uintptr(dev.block_size))
		intrinsics.mem_copy_non_overlapping(to, raw_data(s.bounce), bytes)
		done += blocks
	}
	return true
}

// A command that must bring all of its data, tried once more if it does not. Drivers 6.3
storage_command :: proc "contextless" (s: ^Storage, lun: u8, command: []u8, bytes: int) -> bool {
	for _ in 0 ..< 2 {
		moved, outcome := storage_transport(s, lun, command, bytes)
		if outcome == .Good && moved == bytes {
			return true
		}
		if outcome == .Refused {
			storage_sense(s, lun)
		}
	}
	return false
}

// Takes what the device has to say about a failure, which also clears it.
storage_sense :: proc "contextless" (s: ^Storage, lun: u8) {
	command := [6]u8{REQUEST_SENSE, 0, 0, 0, SENSE_BYTES, 0}
	storage_transport(s, lun, command[:], SENSE_BYTES)
}

/*
One command: its wrapper, its data into the start of the bounce buffer, its status.
USB Mass Storage Class Bulk-Only Transport 1.0, 5.3, 6.3 and 6.5
*/
storage_transport :: proc "contextless" (s: ^Storage, lun: u8, command: []u8, bytes: int) -> (moved: int, outcome: Outcome) {
	s.tag += 1
	wrapper := (^Command_Wrapper)(raw_data(s.wrappers))
	wrapper^ = {
		signature     = COMMAND_SIGNATURE,
		tag           = s.tag,
		length        = u32(bytes),
		flags         = DATA_IN if bytes > 0 else 0,
		lun           = lun,
		command_bytes = u8(len(command)),
	}
	copy(wrapper.command[:], command)
	sent, result := s.host.bulk(s.host, s.number, s.out, s.wrappers[:size_of(Command_Wrapper)])
	if result != .Done || sent != size_of(Command_Wrapper) {
		storage_recover(s)
		return 0, .Broken
	}

	if bytes > 0 {
		moved, result = s.host.bulk(s.host, s.number, s.into, s.bounce[:bytes])
		// A device may end its data early with a stall; the status still follows.
		if result == .Failed || (result == .Stalled && !endpoint_unhalt(s, s.into)) {
			storage_recover(s)
			return 0, .Broken
		}
	}

	buffer := s.wrappers[WRAPPER_GAP:][:size_of(Status_Wrapper)]
	got: int
	got, result = s.host.bulk(s.host, s.number, s.into, buffer)
	if result == .Stalled && endpoint_unhalt(s, s.into) {
		got, result = s.host.bulk(s.host, s.number, s.into, buffer)
	}
	status := (^Status_Wrapper)(raw_data(buffer))
	if result != .Done || got != size_of(Status_Wrapper) || status.signature != STATUS_SIGNATURE ||
	   status.tag != s.tag || status.status > STATUS_FAILED || status.residue > u32(bytes) {
		storage_recover(s)
		return 0, .Broken
	}
	moved = min(moved, bytes - int(status.residue))
	return moved, .Good if status.status == STATUS_PASSED else .Refused
}

// Reset recovery. USB Mass Storage Class Bulk-Only Transport 1.0, 5.3.4
storage_recover :: proc "contextless" (s: ^Storage) {
	base.log_line("WARN", "USB: resetting a disk")
	s.host.control(s.host, s.number, {0x21, BULK_ONLY_RESET, 0, u16(s.interface), 0}, nil)
	endpoint_unhalt(s, s.into)
	endpoint_unhalt(s, s.out)
}

// Both ends forget the stall and start their data toggle over. USB 2.0, 9.4.1 and 9.4.5
endpoint_unhalt :: proc "contextless" (s: ^Storage, address: u8) -> bool {
	return s.host.bulk_reset(s.host, s.number, address) &&
	       s.host.control(s.host, s.number, {0x02, CLEAR_FEATURE, ENDPOINT_HALT, u16(address), 0}, nil)
}
