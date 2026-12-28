package kernel

import "base:intrinsics"
import "kernel:acpi"
import "kernel:arch"
import "kernel:block"
import "kernel:hda"
import "kernel:interrupt"
import "kernel:log"
import "kernel:memory"
import "kernel:nvme"
import "kernel:pci"
import "kernel:task"
import "kernel:thread"
import "kernel:usb"
import "lib:ipc"

// Fills a read-only page with the state of the system whenever a program asks for it.

g_telemetry:        ^ipc.Telemetry
g_telemetry_notify: thread.Event

telemetry_start :: proc "contextless" () -> ^ipc.Telemetry {
	g_telemetry = shared_alloc(ipc.Telemetry)
	telemetry_fill()
	return g_telemetry
}

BATTERIES_US :: u64(30_000_000) // our choice: the controller is slow to answer, and a battery slow to change

// Returns the state of the batteries, read from the embedded controller at most every BATTERIES_US.
@(private = "file")
batteries :: proc "contextless" () -> [ipc.BATTERIES_MOST]ipc.Battery_Info {
	@(static) known: [ipc.BATTERIES_MOST]ipc.Battery_Info
	@(static) next_us: u64
	if now := arch.tsc_us(); now >= next_us {
		next_us = now + BATTERIES_US
		known = {}
		if there, ok := acpi.batteries_read(); ok {
			for b, i in there {
				if b.is_present {
					known[i].state = .Charging if b.is_charging else .Discharging if b.is_discharging else .Idle
					if acpi.battery_select(i) {
						thread.sleep_ms(acpi.BATTERY_MS)
						if left, full, sane := acpi.battery_charge(); sane {
							known[i].left, known[i].full = left, full
						}
					}
				}
			}
		}
	}
	return known
}

telemetry_fill :: proc "contextless" () {
	t := g_telemetry
	charge := batteries() // slow, so before `version` makes readers wait
	intrinsics.atomic_add(&t.version, 1)
	t.now_us = arch.tsc_us()
	t.pages_free, t.pages_all = memory.g_pages_free, memory.g_pages_all
	t.arena_bytes = memory.g_early_bytes + u64(memory.g_boot_arena.used)
	t.cores, t.tasks = u32(thread.g_running), task.count()
	t.cpu = arch.cpu_name()
	degrees, _ := arch.temperatures_read()
	t.degrees, t.batteries = u32(max(degrees.whole, 0)), charge
	idle := u64(0)
	for &row, i in t.threads {
		info := thread.info(i + 1)
		row = {name_of(info.name), ipc.Thread_State(info.state), info.core, info.ran_us, task.memory_of(thread.Id(i + 1))}
		if i < len(interrupt.g_cores) {
			idle += info.ran_us
		}
	}
	t.idle_us = idle
	for vector, number in interrupt.g_vectors {
		count := u64(0)
		for core in interrupt.g_counts {
			count += core[number]
		}
		t.vectors[number] = {name_of(vector.name), count}
	}
	for &row, i in t.devices {
		row = {}
		if i < len(pci.g_devs) {
			d := &pci.g_devs[i]
			row = {
				bus      = d.bus,
				slot     = d.slot,
				function = d.func,
				class    = d.class,
				subclass = d.subclass,
				progif   = d.progif,
				vendor   = d.vendor_id,
				device   = d.device_id,
				driver   = name_of(d.driver),
			}
		}
	}
	t.screen = g_system.screen
	t.screen_by = name_of("virtio-gpu" if !t.screen.direct else "framebuffer")
	t.card = {is_there = g_card != nil, is_radio = g_card != nil && g_card.is_radio, mac = g_card.mac if g_card != nil else {}}
	t.card.is_linked = t.card.is_there && (g_card_driver.link == nil || b32(g_card_driver.link^))
	for &row, i in t.ports {
		row = {}
		if p, there := usb.info(i); there {
			row = {
				kind       = ipc.Port_Kind(p.kind),
				speed      = u8(p.route.speed),
				controller = u8(p.host),
				port       = p.route.port,
				route      = p.route.route_string,
				vendor     = p.vendor,
				product    = p.product,
			}
		}
	}
	for &row, i in t.pins {
		p := hda.g_pins[i] if i < hda.g_pin_count else {}
		row = {p.codec, p.config, p.node, b8(p.plays)}
	}
	for &row, i in t.disks {
		_, d, _ := block.disk_at(u64(i))
		row = {name = name_of(d.name), block_size = d.block_size, blocks = d.total_blocks, is_unread = b32(block.is_unread(u64(i)))}
		if h, ours := nvme.health(d.driver_data); ours {
			row.health = {
				is_known    = b32(h.is_known),
				is_lost     = b32(h.is_lost),
				warnings    = transmute(ipc.Disk_Warnings)u32(h.warnings),
				degrees     = h.degrees,
				spare       = h.spare,
				spare_least = h.spare_least,
				used        = h.used,
				written     = h.written,
				hours       = h.hours,
				power_cuts  = h.power_cuts,
				errors      = h.errors,
			}
		}
	}
	for &row, i in t.partitions {
		now: ipc.Partition_Info // built first, then stored: init takes an empty row for a disk that was removed
		if p, there := block.partition_at(u64(i)); there {
			now = {
				name       = p.name,
				disk       = p.disk.row,
				block_size = p.block_size,
				first      = p.first_block,
				blocks     = p.last_block - p.first_block + 1,
				serial     = p.disk.generation,
				writable   = b32(block.is_writable(p)),
				doubt      = ipc.Partition_Doubt(p.doubt),
				failed     = p.failed,
			}
		}
		intrinsics.volatile_store(&row, now)
	}
	count, end := log.read(t.log[:])
	t.log_count, t.log_end = u32(count), end
	intrinsics.atomic_add(&t.version, 1)
}

name_of :: proc "contextless" (text: string) -> (name: ipc.Name) {
	copy(name[:len(name) - 1], text)
	return
}
#assert(int(max(thread.State)) == int(max(ipc.Thread_State)) && ipc.DISKS_MOST == block.DISKS_MOST)
#assert(int(max(block.Partition_Doubt)) == int(max(ipc.Partition_Doubt)))
#assert(ipc.PINS_MOST == hda.PINS_MOST && ipc.PORTS_MOST == usb.DEVICES_MOST && int(max(usb.Kind)) == int(max(ipc.Port_Kind)))
