#+private
package usb

import "base:intrinsics"
import "kernel:arch"
import "kernel:dsa"
import "kernel:log"
import "kernel:thread"

// Configures a hub and powers its ports. ports_explore does the rest. [spec:usb-2.0#11.24.2]; [spec:usb-3.2#10.16.2]
hub_start :: proc "contextless" (d: ^Device, configuration: []u8) {
	route := d.route
	if route.depth == HUB_DEPTH_MOST {
		attach_warn(route, "too many hubs in a chain")
		return
	}
	// Read this first, as the next response overwrites the configuration
	endpoint: Endpoint_Descriptor
	r := dsa.Reader{data = configuration}
	for r.at < len(r.data) && endpoint == {} {
		type, body := descriptor_next(&r) or_break
		if type == DESCRIPTOR_ENDPOINT {
			if found, ok := endpoint_read(body); ok && endpoint_reports(found) {
				endpoint = found
			}
		}
	}
	super := route.speed >= .Super
	if !configuration_set(d, configuration) || (super && !request(d, 0x20, SET_HUB_DEPTH, u16(route.depth), 0)) {
		attach_warn(route, "cannot start the hub")
		return
	}
	kind := DESCRIPTOR_HUB_SUPER if super else DESCRIPTOR_HUB
	head := descriptor_read(d, kind, 8, 0xA0) or_else nil
	if len(head) < 8 || head[1] != kind || head[2] == 0 {
		attach_warn(route, "no hub descriptor")
		return
	}
	ports := min(head[2], 15) // the most that a route string can address
	think_time := (head[3] >> 5) & 3 if route.speed == .High else 0
	power_ms := u64(head[5]) * 2
	if !d.host.hub(d.host, d.number, ports, think_time) {
		attach_warn(route, "the controller refuses the hub")
		d.refused = true
		return
	}

	packet := int(endpoint.packet & 0x7FF)
	if packet == 0 || packet > HUB_REPORT_MOST {
		attach_warn(route, "a hub without an interrupt endpoint")
		return
	}
	d.hub_pipe = device_pipe(d, endpoint)
	if d.hub_pipe == nil {
		attach_warn(route, "cannot start the hub")
		return
	}
	d.hub_pipe.hub_ports = &d.hub_reported
	for &report in d.hub_pipe.reports {
		report = d.buffer[d.taken:][:packet]
		d.taken += HUB_REPORT_MOST
	}

	for port in 1 ..= ports {
		request(d, 0x23, SET_FEATURE, PORT_POWER, u16(port))
	}
	thread.sleep_ms(power_ms + DEBOUNCE_MS)
	d.hub_ports = ports
	intrinsics.atomic_or(&d.hub_reported, 1 << (ports + 1) - 2)
	ports_changed()
}

hub_route :: proc "contextless" (d: ^Device, port: u8, speed: Speed) -> Route {
	route := d.route
	child := Route {
		port            = route.port,
		speed           = speed,
		depth           = route.depth + 1,
		route_string    = route.route_string | u32(port) << (4 * route.depth),
		translator      = route.translator,
		translator_port = route.translator_port,
	}
	if route.speed == .High && speed != .High {
		child.translator, child.translator_port = d.number, port
	}
	return child
}

// Resets the device on a port and returns its speed, or .None on failure.
hub_port_enable :: proc "contextless" (d: ^Device, port: u8, reset: bool) -> Speed {
	status, _, _ := hub_port_read(d, port)
	if status & PORT_CONNECTED == 0 {
		return .None
	}
	if reset || status & PORT_ENABLED == 0 || d.route.speed < .Super {
		request(d, 0x23, SET_FEATURE, PORT_RESET, u16(port))
		end := arch.tsc_us() + HUB_RESET_MS * 1000
		for {
			thread.sleep_ms(10)
			is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
			status, _, _ = hub_port_read(d, port)
			if status & PORT_IN_RESET == 0 && status & PORT_ENABLED != 0 {
				break
			}
			if is_late {
				log.line("WARN", "Timeout: USB hub port reset")
				return .None
			}
		}
		request(d, 0x23, CLEAR_FEATURE, CHANGED_RESET, u16(port))
		thread.sleep_ms(RECOVERY_MS)
	}
	switch {
	case d.route.speed >= .Super:       return d.route.speed
	case status & PORT_LOW_SPEED != 0:  return .Low
	case status & PORT_HIGH_SPEED != 0: return .High
	}
	return .Full
}

hub_port_read :: proc "contextless" (d: ^Device, port: u8) -> (status, changes: u16, ok: bool) {
	data := d.buffer[:4]
	if !request(d, 0xA3, GET_STATUS, 0, u16(port), data) {
		return
	}
	return u16(data[0]) | u16(data[1]) << 8, u16(data[2]) | u16(data[3]) << 8, true
}

// Reads the status of a port and clears its change bits, as the hub keeps reporting them otherwise.
hub_port_status :: proc "contextless" (d: ^Device, port: u8) -> (connected, changed, ok: bool) {
	status, changes: u16
	status, changes, ok = hub_port_read(d, port)
	// [spec:usb-2.0#11.24.2.7.2]; [spec:usb-3.2#10.16.2.6.2], which adds the last three
	features := [8]u16{16, 17, 18, 19, 20, 29, 25, 26}
	for feature, i in features {
		if changes & (1 << uint(i)) != 0 {
			request(d, 0x23, CLEAR_FEATURE, feature, u16(port))
		}
	}
	return status & PORT_CONNECTED != 0, changes & 1 != 0, ok
}
