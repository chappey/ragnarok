#+vet !unused-procedures
/*
Says what hardware there is and what drives it, as text, for whoever has to find out why something does not work.
The caller owns the memory; what does not fit is left out. Services 72
*/
// [doc:services/72#72]
package hardware

import "lib:fmt"
import "lib:ipc"

REPORT_BYTES :: 16 * 1024 // enough for all rows of the telemetry

@(private)
Text :: struct {
	into:  []u8,
	count: int,
}

@(private)
line :: proc "contextless" (t: ^Text, format: string, args: ..any) {
	t.count += len(fmt.bprintf(t.into[t.count:], format, ..args))
}

report :: proc "contextless" (m: ^ipc.Telemetry, into: []u8) -> string {
	t := Text{into = into}
	at := 0
	for at < len(m.cpu) && m.cpu[at] != 0 {
		at += 1
	}
	cpu := string(m.cpu[:at])
	line(&t, "Processor   %s, %i cores\n", cpu, m.cores)
	line(&t, "Memory      %i MiB\n", m.pages_all / 256)
	line(&t, "Screen      %i x %i by %s", m.screen.width, m.screen.height, ipc.name_text(&m.screen_by))
	if m.screen.monitor_count > 1 {
		line(&t, ", on %i monitors", m.screen.monitor_count)
	}
	line(&t, "\n")
	if c := m.card; c.is_there {
		line(&t, "Network     %x:%x:%x:%x:%x:%x, %s\n", c.mac[0], c.mac[1], c.mac[2], c.mac[3], c.mac[4], c.mac[5],
		     "connected" if c.is_linked else "no cable")
	} else {
		line(&t, "Network     no card that can be used\n")
	}

	line(&t, "\nPCI\n")
	for &d in m.devices {
		if d.vendor != 0 || d.device != 0 {
			line(&t, "  %x:%x.%i  %x:%x  %s", d.bus, d.slot, d.function, d.vendor, d.device, device_name(d.class, d.subclass, d.progif))
			if d.driver[0] != 0 {
				line(&t, ", driven by %s", ipc.name_text(&d.driver))
			}
			line(&t, "\n")
		}
	}

	line(&t, "\nUSB\n")
	for p in m.ports {
		if p.port == 0 {
			continue
		}
		line(&t, "  controller %i, port %i", p.controller, p.port)
		for route := p.route; route != 0; route >>= 4 {
			line(&t, ".%i", route & 0xF)
		}
		line(&t, "  %x:%x  %s, %s speed\n", p.vendor, p.product, port_name(p.kind), speed_name(p.speed))
	}

	line(&t, "\nDisks\n")
	for &d, i in m.disks {
		if d.block_size == 0 {
			continue
		}
		line(&t, "  %i  %s, %i MiB\n", i, ipc.name_text(&d.name), d.blocks / 1024 * u64(d.block_size) / 1024)
		text: [HEALTH_BYTES]u8
		if health := disk_health(d.health, text[:]); health != "" {
			line(&t, "     %s\n", health)
		}
		if advice := ipc.disk_advice(&d); advice != .None {
			line(&t, "     Warning: %s\n", ipc.disk_advice_text(advice))
		}
		for &p, number in m.partitions {
			if p.block_size != 0 && int(p.disk) == i {
				line(&t, "     %i:/  %i MiB, %s%s%s\n", number, p.blocks / 1024 * u64(p.block_size) / 1024, "can be written" if p.writable else "only read",
				     "" if p.doubt == .None else ": ", ipc.partition_doubt_text(p.doubt))
				if p.failed > 0 {
					line(&t, "       %i reads or writes failed\n", p.failed)
				}
			}
		}
	}

	line(&t, "\nSound\n")
	for p in m.pins {
		if p.codec != 0 {
			line(&t, "  codec %x:%x, pin %i  %s%s\n", u16(p.codec >> 16), u16(p.codec), p.node, pin_name(p.config), ", in use" if p.plays else "")
		}
	}
	return string(t.into[:t.count])
}

HEALTH_BYTES :: 160 // enough for all that disk_health says

// How a disk is, in one line without its end. Empty if it does not tell.
disk_health :: proc "contextless" (h: ipc.Disk_Health, into: []u8) -> string {
	if !h.is_known {
		return ""
	}
	t := Text{into = into}
	line(&t, "%i%% worn, %i errors, ", h.used, h.errors)
	if h.spare != 0 || h.spare_least != 0 {
		line(&t, "%i%% spare, ", h.spare)
	}
	if h.degrees != 0 {
		line(&t, "%i C, ", h.degrees)
	}
	in_gb := h.written >= 10_000_000_000
	line(&t, "%i hours, %i %s written, %i power cuts", h.hours, h.written / (1_000_000_000 if in_gb else 1_000_000),
	     "GB" if in_gb else "MB", h.power_cuts)
	return string(t.into[:t.count])
}

// By the codes that PCI-SIG gives to classes of devices
device_name :: proc "contextless" (class, subclass, progif: u8) -> string {
	switch u32(class) << 16 | u32(subclass) << 8 | u32(progif) {
	case 0x010601: return "AHCI SATA"
	case 0x010802: return "NVMe SSD"
	case 0x0C0300: return "UHCI USB1"
	case 0x0C0320: return "EHCI USB2"
	case 0x0C0330: return "xHCI USB3"
	}
	switch u32(class) << 8 | u32(subclass) {
	case 0x0101: return "IDE Storage"
	case 0x0200: return "Ethernet"
	case 0x0280: return "Network"
	case 0x0300: return "VGA Display"
	case 0x0403: return "HD Audio"
	case 0x0600: return "Host Bridge"
	case 0x0601: return "ISA Bridge"
	case 0x0604: return "PCI Bridge"
	case 0x0680: return "Bridge"
	case 0x0C05: return "SMBus"
	}
	return "Device"
}

@(private)
port_name :: proc "contextless" (kind: ipc.Port_Kind) -> string {
	switch kind {
	case .Unused: return "not used"
	case .Hub:    return "hub"
	case .Disk:   return "disk"
	case .Input:  return "keyboard, mouse or pad"
	}
	return "?"
}

@(private)
speed_name :: proc "contextless" (speed: u8) -> string {
	switch speed { // the codes of xHCI 1.2, 7.2.1
	case 0: return "no"
	case 1: return "full"
	case 2: return "low"
	case 3: return "high"
	}
	return "super"
}

// High Definition Audio 1.0a, 7.3.3.31
@(private)
pin_name :: proc "contextless" (config: u32) -> string {
	@(static, rodata) names := [16]string {
		"line out", "speakers", "headphones", "CD", "digital out", "digital out", "modem line", "modem handset",
		"line in", "aux", "microphone", "telephony", "digital in", "digital in", "reserved", "other",
	}
	return names[(config >> 20) & 0xF]
}