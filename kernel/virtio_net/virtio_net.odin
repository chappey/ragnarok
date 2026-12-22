/*
The virtio network card: moves whole frames between it and slots of memory, whose owner decides what
is in them. Follows Virtio 1.2. One thread calls open and then, for each direction, submit and reap.
Drivers 11
*/
package virtio_net

import "base:intrinsics"
import "kernel:arch"
import "kernel:log"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"

SLOTS :: 64 // our choice, for each direction
HEADER_BYTES :: 12 // before each frame. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2280006
SLOT_BYTES :: 2048 // HEADER_BYTES, which the card may write, and then the frame
FRAME_BYTES_LEAST :: 14
FRAME_BYTES_MOST  :: 1514 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2340003

Slot :: [SLOT_BYTES]u8

@(private)
RESET_MS :: 1000 // our choice: the specification sets no limit

Direction :: enum u16 { // the numbers of the queues, https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2190002
	Receive,
	Send,
}

// A split virtqueue. A slot is lent while the card has it.
// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-350007
@(private)
Queue :: struct {
	size:        u16, // descriptors: one for each slot to receive, two to send
	given:       u16, // count of what the card got, as it counts them
	taken:       u16,
	stride:      u16, // descriptors of a slot
	doorbell:    u64,
	descriptors: [^]Descriptor,
	available:   [^]u16, // flags, index, ring
	used_index:  ^u16,
	used:        [^]Used,
	lent:        [SLOTS]bool,
}

@(private)
g_queues: [Direction]Queue

// Starts the first card there is. `arrived` is raised when a slot of either direction can be taken.
open :: proc "contextless" (receive, send: ^[SLOTS]Slot, arrived: ^thread.Event) -> (mac: [6]u8, ok: bool) {
	for &dev in pci.g_devs {
		if dev.vendor_id == VENDOR && (dev.device_id == DEVICE || dev.device_id == DEVICE_TRANSITIONAL) {
			mac, ok = card_start(&dev, {.Receive = receive, .Send = send}, arrived)
			if !ok {
				log.line("WARN", "virtio-net: the card does not start")
			}
			return
		}
	}
	return
}

// The first structure of a kind that lies in memory, and what follows it in the list.
@(private)
structure_find :: proc "contextless" (dev: ^pci.Device, kind: Structure, bytes: u64) -> (address, extra: u64) {
	at := u64(0)
	for {
		at = pci.capability_find(dev, CAPABILITY, at) or_break
		bar := u8(arch.config_read32(dev.config + at + 4))
		if arch.config_read32(dev.config + at) >> 24 != u32(kind) || bar > 5 {
			continue
		}
		start := pci.bar_map(dev, bar)
		address = start + u64(arch.config_read32(dev.config + at + 8))
		length := u64(arch.config_read32(dev.config + at + 12))
		if start != 0 && length >= bytes && memory.is_mapped(address, length) {
			return address, u64(arch.config_read32(dev.config + at + 16))
		}
	}
	return 0, 0
}

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1080001 (the order of steps)
@(private)
card_start :: proc "contextless" (dev: ^pci.Device, slots: [Direction]^[SLOTS]Slot, arrived: ^thread.Event) -> (mac: [6]u8, ok: bool) {
	common, _ := structure_find(dev, .Common, COMMON_BYTES)
	notify, multiplier := structure_find(dev, .Notify, 2)
	config, _ := structure_find(dev, .Device, 6)
	if common == 0 || notify == 0 || config == 0 {
		return
	}
	pci.enable_mmio_dma(dev)
	arch.mmio_write8(common + STATUS, 0)
	end := arch.tsc_us() + RESET_MS * 1000
	for arch.mmio_read8(common + STATUS) != 0 {
		if arch.tsc_us() > end {
			return
		}
		arch.pause()
	}
	arch.mmio_write8(common + STATUS, ACKNOWLEDGE | DRIVER)
	defer if !ok {
		arch.mmio_write8(common + STATUS, FAILED)
		pci.dma_forbid(dev)
	}

	for want, word in ([2]u32{FEATURE_MAC, FEATURE_VERSION_1}) {
		arch.mmio_write32(common + DEVICE_FEATURE_SELECT, u32(word))
		offered := arch.mmio_read32(common + DEVICE_FEATURE)
		if offered & want != want {
			return
		}
		arch.mmio_write32(common + DRIVER_FEATURE_SELECT, u32(word))
		arch.mmio_write32(common + DRIVER_FEATURE, want | (offered & FEATURE_ACCESS_PLATFORM if word == 1 else 0))
	}
	arch.mmio_write8(common + STATUS, ACKNOWLEDGE | DRIVER | FEATURES_OK)
	if arch.mmio_read8(common + STATUS) & FEATURES_OK == 0 {
		return
	}

	vector := thread.vector_claim("network", arrived)
	if vector == 0 {
		return
	}
	table := pci.msix_open(dev) or_return
	pci.msix_route(table, 0, vector, arch.core().index)
	arch.mmio_write16(common + CONFIG_VECTOR, NO_VECTOR)
	for direction in slots {
		pci.dma_allow(dev, u64(uintptr(direction)), size_of([SLOTS]Slot))
	}
	header := pci.dma_push(dev, 1) // always zero: a whole frame with nothing left to do
	for &q, direction in g_queues {
		queue_open(dev, &q, direction, common, notify, multiplier) or_return
		for i in 0 ..< u16(SLOTS) {
			slot := u64(uintptr(&slots[direction][i]))
			if direction == .Receive {
				q.descriptors[i] = {slot, SLOT_BYTES, DESCRIPTOR_WRITE, 0}
			} else {
				q.descriptors[2 * i] = {header, HEADER_BYTES, DESCRIPTOR_NEXT, 2 * i + 1}
				q.descriptors[2 * i + 1] = {slot + HEADER_BYTES, 0, 0, 0}
			}
		}
	}
	for &b, i in mac {
		b = arch.mmio_read8(config + u64(i))
	}
	arch.mmio_write8(common + STATUS, ACKNOWLEDGE | DRIVER | FEATURES_OK | DRIVER_OK)
	return mac, true
}

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1550003
@(private)
queue_open :: proc "contextless" (dev: ^pci.Device, q: ^Queue, direction: Direction, common, notify, multiplier: u64) -> bool {
	q.stride = 1 if direction == .Receive else 2
	q.size = SLOTS * q.stride
	arch.mmio_write16(common + QUEUE_SELECT, u16(direction))
	if arch.mmio_read16(common + QUEUE_SIZE) < q.size {
		return false
	}
	arch.mmio_write16(common + QUEUE_SIZE, q.size)
	arch.mmio_write16(common + QUEUE_VECTOR, 0)
	if arch.mmio_read16(common + QUEUE_VECTOR) != 0 {
		return false
	}
	q.doorbell = notify + u64(arch.mmio_read16(common + QUEUE_NOTIFY_OFF)) * multiplier
	if !memory.is_mapped(q.doorbell, 2) {
		return false
	}

	// Each part at most 2 KiB, so all fit one page, at alignments of 16, 2 and 4.
	#assert(2 * SLOTS * size_of(Descriptor) <= 2048 && 6 + 2 * SLOTS * size_of(Used) <= 1536)
	page := pci.dma_push(dev, 1)
	q.descriptors = ([^]Descriptor)(uintptr(page))
	q.available = ([^]u16)(uintptr(page + 2048))
	q.used_index = (^u16)(uintptr(page + 2560 + 2))
	q.used = ([^]Used)(uintptr(page + 2560 + 4))
	arch.mmio_write64(common + QUEUE_DESCRIPTORS, page)
	arch.mmio_write64(common + QUEUE_DRIVER, page + 2048)
	arch.mmio_write64(common + QUEUE_DEVICE, page + 2560)
	arch.mmio_write16(common + QUEUE_ENABLE, 1)
	return true
}

// Lends a slot to the card: to fill it, or to send the `bytes` of frame in it. The card looks at the
// next notify.
submit :: proc "contextless" (direction: Direction, slot: u32, bytes: u32 = 0) {
	q := &g_queues[direction]
	if slot >= SLOTS || q.lent[slot] {
		return
	}
	q.lent[slot] = true
	head := u16(slot) * q.stride
	if direction == .Send {
		q.descriptors[head + 1].length = bytes
	}
	q.available[2 + q.given & (q.size - 1)] = head
	q.given += 1
	intrinsics.atomic_store_explicit(&q.available[1], q.given, .Release)
}

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1570002
notify :: proc "contextless" (direction: Direction) {
	arch.mmio_write16(g_queues[direction].doorbell, u16(direction))
}

// Gets a slot back, and how long the frame in it is; 0 if the card made no sense.
reap :: proc "contextless" (direction: Direction) -> (slot: u32, bytes: u32, ok: bool) {
	q := &g_queues[direction]
	for q.taken != intrinsics.atomic_load_explicit(q.used_index, .Acquire) {
		used := intrinsics.volatile_load(&q.used[q.taken & (q.size - 1)])
		q.taken += 1
		slot = used.id / u32(q.stride)
		if slot >= SLOTS || !q.lent[slot] {
			continue
		}
		q.lent[slot] = false
		if used.length >= HEADER_BYTES + FRAME_BYTES_LEAST && used.length <= HEADER_BYTES + FRAME_BYTES_MOST {
			bytes = used.length - HEADER_BYTES
		}
		return slot, bytes, true
	}
	return
}
