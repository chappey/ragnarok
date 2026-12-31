package usb

// Hotplug. One thread handles all port changes, of controllers and hubs, and attaches and detaches the devices.
// [doc:drivers#2] (2.2)

import "base:intrinsics"
import "kernel:arch"
import "kernel:dsa"
import "kernel:log"
import "kernel:memory"
import "kernel:thread"

@(private)
HOSTS_MOST :: 8 // our choice
DEVICES_MOST :: 32 // our choice, over all controllers
@(private)
PIPES_MOST :: INTERFACES_MOST + 1 // our choice: one for each interface, and one for a hub
@(private)
FAILURES_MOST :: 3 // our choice: failed reports in a row before the pipe is given up
@(private)
ROUNDS_MOST :: 5 // our choice: scans in a row while ports still change
@(private)
POLL_US :: u64(1_000_000) // our choice: how often a drive without a medium is polled

// The memory of a device, freed as a whole when it is removed. [doc:foundations#1.1]
// This part is accessible by the controller through DMA, so its contents are not trusted.
@(private)
Device_Memory :: struct #align (BOUNCE_BYTES) {
	bytes: [2 * BOUNCE_BYTES]u8,
}

// This part is private to the kernel.
@(private)
Device_State :: struct {
	bytes: [PIPES_MOST * (size_of(Pipe) + size_of(Hid)) + size_of(Storage) + 64]u8,
}

@(private)
Device :: struct {
	used:       bool,
	host:       ^Host,
	hub:        ^Device, // or nil at a port of the controller
	port:       u8, // of that hub or controller
	number:     u8, // 0 until it has an address
	route:      Route,
	memory:     dsa.Arena, // of a Device_Memory
	state:      dsa.Arena, // of a Device_State
	buffer:     []u8, // one page: control data first, then a report for each pipe
	taken:      int, // bytes of the buffer
	vendor:     u16,
	product:    u16,
	refused:    bool, // the controller rejected a command, so a retry may help
	pipes:      [PIPES_MOST]^Pipe,
	pipe_count: int,
	storage:    ^Storage,
	hub_ports:  u8, // 0 if it is not a hub
	hub_pipe:   ^Pipe,
	hub_pending:   u32, // bitmap of ports to examine
	hub_reported:   u32, // further ports, set by the thread that handles reports
}

@(private)
g_hosts: [HOSTS_MOST]^Host
@(private)
g_host_count: int
@(private)
g_devices: []Device
@(private)
g_changed: thread.Event

// Adds a running controller. Only before start.
host_add :: proc "contextless" (host: ^Host) {
	if g_host_count == HOSTS_MOST {
		log.line("WARN", "USB: too many controllers")
		return
	}
	g_hosts[g_host_count] = host
	g_host_count += 1
}

// Starts the thread that attaches devices, and does not wait for it.
start :: proc "contextless" () {
	if g_host_count == 0 {
		return
	}
	g_devices = memory.boot_push(Device, DEVICES_MOST)
	pages := memory.boot_push(Device_Memory, DEVICES_MOST)
	for &state, i in memory.boot_push(Device_State, DEVICES_MOST) {
		g_devices[i].memory.memory = pages[i].bytes[:]
		g_devices[i].state.memory = state.bytes[:]
	}
	for host in g_hosts[:g_host_count] {
		host.dma_map(host, u64(uintptr(raw_data(pages))), DEVICES_MOST * size_of(Device_Memory))
	}
	thread.start("usb ports", run)
}

Kind :: enum u8 {
	Unused, // no driver
	Hub,
	Disk,
	Input,
}

Info :: struct {
	host:            int,
	route:           Route,
	vendor, product: u16,
	kind:            Kind,
}

// Describes the device in a row, for display. Not synchronized, so it may mix two devices if the row changes meanwhile.
info :: proc "contextless" (row: int) -> (i: Info, ok: bool) {
	if row < 0 || row >= len(g_devices) || !g_devices[row].used {
		return
	}
	d := &g_devices[row]
	i = {route = d.route, vendor = d.vendor, product = d.product}
	for host, number in g_hosts[:g_host_count] {
		if host == d.host {
			i.host = number
		}
	}
	i.kind = .Hub if d.hub_ports != 0 else .Disk if d.storage != nil else .Input if d.pipe_count != 0 else .Unused
	return i, true
}

// Signals that a port may have changed.
ports_changed :: proc "contextless" () {
	thread.raise(&g_changed)
}

@(private)
run :: proc "contextless" () -> ! {
	thread.sleep_ms(DEBOUNCE_MS) // the reset of the controllers dropped every connection
	for {
		again := true // a port with a loose contact keeps changing, and must not starve the rest
		for round := 0; again && round < ROUNDS_MOST; round += 1 {
			again = ports_explore()
		}
		waiting := false
		for &d in g_devices {
			if !d.used {
				continue
			}
			for pipe in d.pipes[:d.pipe_count] {
				pipe_clear_halt(&d, pipe)
			}
			waiting |= d.storage != nil && storage_poll(d.storage)
		}
		wait_us := u64(DEBOUNCE_MS * 1000) if again else POLL_US
		thread.wait(&g_changed, arch.tsc_us() + wait_us if again || waiting else 0)
	}
}

// Detaches removed devices, then attaches new ones. True if there are more changes.
@(private)
ports_explore :: proc "contextless" () -> (again: bool) {
	for &d in g_devices {
		d.hub_pending |= intrinsics.atomic_exchange(&d.hub_reported, 0)
	}
	found := false
	for host in g_hosts[:g_host_count] {
		for port in 1 ..= host.ports {
			found |= port_detach(host, nil, port)
		}
	}
	for &hub in g_devices {
		for port in 1 ..= hub.hub_ports {
			if hub.hub_pending & (1 << port) != 0 {
				found |= port_detach(hub.host, &hub, port)
			}
		}
	}
	if found {
		thread.sleep_ms(DEBOUNCE_MS)
		for host in g_hosts[:g_host_count] {
			for port in 1 ..= host.ports {
				again |= port_attach(host, nil, port)
			}
		}
	}
	for &hub in g_devices {
		if hub.hub_pending == 0 {
			continue
		}
		look := hub.hub_pending
		hub.hub_pending = 0
		for port in 1 ..= hub.hub_ports {
			if look & (1 << port) != 0 && port_attach(hub.host, &hub, port) {
				hub.hub_pending |= 1 << port
				again = true
			}
		}
		if hub.hub_pending == 0 && hub.hub_pipe != nil {
			hub.host.pipe_refill(hub.host, hub.hub_pipe) // it reports changes since the last scan
		}
	}
	for &d in g_devices {
		again |= intrinsics.atomic_load(&d.hub_reported) != 0 // a new hub marks all of its ports
	}
	return
}

@(private)
port_status :: proc "contextless" (host: ^Host, hub: ^Device, port: u8) -> (connected, changed, ok: bool) {
	if hub != nil {
		return hub_port_status(hub, port)
	}
	connected, changed = host.port_status(host, port)
	return connected, changed, true
}

// Detaches the device of a port if it was removed. True if the port has a new one.
@(private)
port_detach :: proc "contextless" (host: ^Host, hub: ^Device, port: u8) -> bool {
	connected, changed, ok := port_status(host, hub, port)
	if !ok {
		return false
	}
	d := device_at(host, hub, port)
	if d != nil && (changed || !connected) {
		device_detach(d)
		d = nil
	}
	return connected && d == nil
}

// Attaches the new device of a port. True if the connection has not settled.
@(private)
port_attach :: proc "contextless" (host: ^Host, hub: ^Device, port: u8) -> bool {
	if device_at(host, hub, port) != nil {
		return false
	}
	connected, changed, ok := port_status(host, hub, port)
	if !ok || !connected || changed {
		return ok && changed
	}
	d: ^Device
	for &row in g_devices {
		if !row.used {
			d = &row
			break
		}
	}
	if d == nil {
		log.line("WARN", "USB: too many devices")
		return false
	}
	// A device that fails keeps its row, so that it is not tried again until it is unplugged.
	for attempt in 0 ..< 2 {
		if attempt > 0 && !device_free(d) {
			return false
		}
		d.used, d.host, d.hub, d.port = true, host, hub, port
		speed := hub_port_enable(hub, port, attempt > 0) if hub != nil else host.port_enable(host, port, attempt > 0)
		if speed == .None {
			continue
		}
		d.route = {port = port, speed = speed}
		if hub != nil {
			d.route = hub_route(hub, port, speed)
		}
		if attach(d) {
			break
		}
	}
	return false
}

@(private)
device_at :: proc "contextless" (host: ^Host, hub: ^Device, port: u8) -> ^Device {
	for &d in g_devices {
		if d.used && d.host == host && d.hub == hub && d.port == port {
			return &d
		}
	}
	return nil
}

// Detaches a device and all devices behind it.
@(private)
device_detach :: proc "contextless" (d: ^Device) {
	for &child in g_devices {
		if child.used && child.hub == d {
			device_detach(&child)
		}
	}
	device_free(d)
}

// Stops all use of the device, has the controller release it, and only then frees its memory. If the controller does not
// release it, returns false, and the row stays in use forever.
@(private)
device_free :: proc "contextless" (d: ^Device) -> bool {
	if d.number != 0 {
		d.host.detach(d.host, d.number)
		if d.storage != nil {
			storage_detach(d.storage)
		}
		if !d.host.release(d.host, d.number) {
			log.line("WARN", "USB: the controller does not release a removed device")
			d^ = {used = true}
			return false
		}
	}
	d^ = {memory = {memory = d.memory.memory}, state = {memory = d.state.memory}}
	return true
}

// Allocates zeroed memory with the lifetime of the device, or returns nil.
@(private)
device_push :: proc "contextless" (d: ^Device, $T: typeid) -> ^T {
	return (^T)(raw_data(dsa.arena_push(&d.state, size_of(T), align_of(T))))
}

// Opens an interrupt IN endpoint.
@(private)
device_pipe :: proc "contextless" (d: ^Device, e: Endpoint_Descriptor) -> ^Pipe {
	pipe := device_push(d, Pipe)
	if pipe == nil || d.pipe_count == PIPES_MOST {
		return nil
	}
	pipe^ = {
		host     = d.host,
		device   = d.number,
		endpoint = e.address & 0xF,
		interval = e.interval,
		packet   = e.packet & 0x7FF,
		burst    = u8(e.packet >> 11) & 3,
	}
	if !d.host.pipe_open(d.host, pipe) {
		d.refused = true
		return nil
	}
	d.pipes[d.pipe_count] = pipe
	d.pipe_count += 1
	return pipe
}

// Restarts a pipe after a failed report.
@(private)
pipe_clear_halt :: proc "contextless" (d: ^Device, pipe: ^Pipe) {
	if !intrinsics.atomic_load(&pipe.failed) || pipe.failures == FAILURES_MOST {
		return
	}
	pipe.failures += 1
	if pipe.failures == FAILURES_MOST || !endpoint_clear_halt(d, pipe.endpoint | 0x80) {
		pipe.failures = FAILURES_MOST
		attach_warn(d.route, "stopped reporting")
		return
	}
	pipe.completed = pipe.queued // the reset has dropped the buffers from the ring
	pipe.failed = false
	d.host.pipe_refill(d.host, pipe)
}

// Clears a halt and resets the data toggle, on the host and on the device. [spec:usb-2.0#9.4.1] and [spec:usb-2.0#9.4.5]
@(private)
endpoint_clear_halt :: proc "contextless" (d: ^Device, address: u8) -> bool {
	return d.host.bulk_reset(d.host, d.number, address) &&
	       request(d, 0x02, CLEAR_FEATURE, ENDPOINT_HALT, u16(address))
}
