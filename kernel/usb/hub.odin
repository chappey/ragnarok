#+private
package usb

import "../arch"
import "../base"
import "../interrupt"

// Powers a hub's ports and attaches what is behind them. USB 2.0, 11.24.2; USB 3.2, 10.16.2
hub_start :: proc "contextless" (d: ^Device, configuration: []u8) {
	place := d.place
	if place.depth == HUBS_DEEP_MOST {
		attach_failed(place, "too many hubs in a row")
		return
	}
	super := place.speed >= .Super
	if !configuration_set(d, configuration) || (super && !request(d, 0x20, SET_HUB_DEPTH, u16(place.depth), 0)) {
		attach_failed(place, "the hub does not start")
		return
	}
	kind := DESCRIPTOR_HUB_SUPER if super else DESCRIPTOR_HUB
	head := descriptor_read(d, kind, 8, 0xA0) or_else nil
	if len(head) < 8 || head[1] != kind || head[2] == 0 {
		attach_failed(place, "no hub descriptor")
		return
	}
	ports := min(head[2], 15) // what a route can name
	think_time := (head[3] >> 5) & 3 if place.speed == .High else 0
	power_ms := u64(head[5]) * 2
	if !d.host.hub(d.host, d.number, ports, think_time) {
		attach_failed(place, "the controller refuses the hub")
		return
	}

	for port in 1 ..= ports {
		request(d, 0x23, SET_FEATURE, PORT_POWER, u16(port))
	}
	interrupt.sleep_ms(power_ms + DEBOUNCE_MS)
	for port in 1 ..= ports {
		speed := hub_port_enable(d, port)
		if speed == .None {
			continue
		}
		child := Place {
			port            = place.port,
			speed           = speed,
			depth           = place.depth + 1,
			route           = place.route | u32(port) << (4 * place.depth),
			translator      = place.translator,
			translator_port = place.translator_port,
		}
		if place.speed == .High && speed != .High {
			child.translator, child.translator_port = d.number, port
		}
		attach(d.host, child)
	}
}

// Resets the device on a port and returns its speed, or .None if there is none that works.
hub_port_enable :: proc "contextless" (d: ^Device, port: u8) -> Speed {
	status := hub_port_status(d, port)
	if status & PORT_CONNECTED == 0 {
		return .None
	}
	request(d, 0x23, CLEAR_FEATURE, CHANGED_CONNECTION, u16(port))
	if status & PORT_ENABLED == 0 || d.place.speed < .Super {
		request(d, 0x23, SET_FEATURE, PORT_RESET, u16(port))
		end := arch.tsc_us() + HUB_RESET_MS * 1000
		for {
			interrupt.sleep_ms(10)
			status = hub_port_status(d, port)
			if status & PORT_IN_RESET == 0 && status & PORT_ENABLED != 0 {
				break
			}
			if arch.tsc_us() >= end {
				base.log_line("WARN", "Timeout: USB hub port reset")
				return .None
			}
		}
		request(d, 0x23, CLEAR_FEATURE, CHANGED_RESET, u16(port))
		interrupt.sleep_ms(RECOVERY_MS)
	}
	switch {
	case d.place.speed >= .Super:       return d.place.speed
	case status & PORT_LOW_SPEED != 0:  return .Low
	case status & PORT_HIGH_SPEED != 0: return .High
	}
	return .Full
}

hub_port_status :: proc "contextless" (d: ^Device, port: u8) -> u16 {
	data := d.buffer[:4]
	if !request(d, 0xA3, GET_STATUS, 0, u16(port), data) {
		return 0
	}
	return u16(data[0]) | u16(data[1]) << 8
}
