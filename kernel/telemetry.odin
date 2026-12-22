package kernel

import "base:intrinsics"
import "kernel:arch"
import "kernel:block"
import "kernel:interrupt"
import "kernel:klib"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"
import "lib:proto"

// What the kernel knows of the machine, written down whenever somebody asks for it. Only to be read.

g_telemetry:        ^proto.Telemetry
g_telemetry_notify: thread.Event

telemetry_start :: proc "contextless" () -> ^proto.Telemetry {
	g_telemetry = shared_new(proto.Telemetry)
	telemetry_fill()
	return g_telemetry
}

telemetry_fill :: proc "contextless" () {
	t := g_telemetry
	intrinsics.atomic_add(&t.version, 1)
	t.now_us = arch.tsc_us()
	t.pages_free, t.pages_all = memory.g_pages_free, memory.g_pages_all
	t.arena_bytes = u64(memory.g_boot_arena.used)
	t.cores = u32(thread.g_running)
	idle := u64(0)
	for &row, i in t.threads {
		info, there := thread.info(i + 1)
		row = {name = name_of(info.name), core = info.core, ran_us = info.ran_us}
		if there {
			row.state = proto.Thread_State(info.state)
		}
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
		if i < pci.g_count {
			d := &pci.g_devs[i]
			row = {
				bus = u8(d.bus), slot = u8(d.slot), function = u8(d.func),
				class = u8(d.class), subclass = u8(d.subclass), progif = u8(d.progif),
				vendor = u16(d.vendor_id), device = u16(d.device_id),
			}
		}
	}
	for &row, i in t.disks {
		_, d, _ := block.disk_at(u64(i))
		row = {name_of(d.name), d.block_size, d.total_blocks}
	}
	for &row, i in t.partitions {
		row = {}
		if p, there := block.partition_at(u64(i)); there {
			row = {
				name = p.name, disk = p.disk.row, block_size = p.block_size, first = p.first_block, blocks = p.last_block - p.first_block + 1,
				serial = p.disk.generation, writable = b32(block.is_writable(p)),
			}
		}
	}
	@(static) count: u32
	count = 0
	klib.log_read(proc "contextless" (c: u8) {
		if count < proto.LOG_BYTES {
			g_telemetry.log[count] = c
			count += 1
		}
	})
	t.log_count = count
	intrinsics.atomic_add(&t.version, 1)
}

name_of :: proc "contextless" (text: string) -> (name: proto.Name) {
	copy(name[:len(name) - 1], text)
	return
}
#assert(int(max(thread.State)) == int(max(proto.Thread_State)) && proto.DISKS_MOST == block.DISKS_MOST)
