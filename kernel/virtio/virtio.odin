/*
What all virtio devices share: discovery, initialization and split virtqueues. Follows Virtio 1.2. The driver fills the
descriptors and owns the buffers. Drivers 4, 11 and 14
*/
// [spec:virtio-1.2], [doc:drivers#4], [doc:drivers#11], [doc:drivers#14]
package virtio

import "base:intrinsics"
import "kernel:arch"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"

@(private)
RESET_MS :: 1000 // our choice: the specification sets no limit
QUEUE_MOST :: 128 // our choice: descriptors, a power of two

Device :: struct {
	pci:        ^pci.Device,
	common:     u64,
	config:     u64, // the device-specific configuration
	notify:     u64,
	multiplier: u64,
	features:   u32, // the first 32 that were negotiated
}

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-430005
Descriptor :: struct {
	address: u64,
	length:  u32,
	flags:   u16,
	next:    u16,
}
#assert(size_of(Descriptor) == 16)
DESCRIPTOR_NEXT :: 1
DESCRIPTOR_WRITE :: 2 // the device writes to this buffer

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-540008
@(private)
Used :: struct {
	id:     u32,
	length: u32,
}
#assert(size_of(Used) == 8)

// A split virtqueue. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-350007
Queue :: struct {
	number:      u16,
	size:        u16, // descriptors
	submitted:   u16, // the available index, wraps around
	reaped:      u16, // the used index up to which we have read
	doorbell:    u64,
	descriptors: [^]Descriptor,
	available:   [^]u16, // flags, index, ring
	used_index:  ^u16,
	used:        [^]Used,
}

// Finds the first device of a type. `older` is its transitional device ID, if it has one.
find :: proc "contextless" (type: u16, older: u16 = 0) -> ^pci.Device {
	for &dev in pci.g_devs {
		if dev.vendor_id == VENDOR && (dev.device_id == DEVICE + type || (older != 0 && dev.device_id == older)) {
			return &dev
		}
	}
	return nil
}

// Finds the first usable structure of a kind in a memory BAR. `extra` is the dword after the capability.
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

/*
Initializes a device up to the point where its queues can be opened. The caller must then call `ready` or `fail`.
`wanted` features are required, `liked` ones optional. All interrupts raise `arrived`, but configuration changes only
if `watch` is set.
https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1080001 (the order of steps)
*/
start :: proc "contextless" (dev: ^pci.Device, config_bytes: u64, wanted: u32, name: string, arrived: ^thread.Event, watch := false, liked: u32 = 0) -> (d: Device, ok: bool) {
	d.pci = dev
	d.common, _ = structure_find(dev, .Common, COMMON_BYTES)
	d.notify, d.multiplier = structure_find(dev, .Notify, 2)
	d.config, _ = structure_find(dev, .Device, config_bytes)
	if d.common == 0 || d.notify == 0 || d.config == 0 {
		return
	}
	pci.device_enable(dev, name)
	defer if !ok {
		fail(&d)
	}
	reset(&d) or_return
	arch.mmio_write8(d.common + STATUS, ACKNOWLEDGE | DRIVER)

	for want, word in ([2]u32{wanted, FEATURE_VERSION_1}) {
		arch.mmio_write32(d.common + DEVICE_FEATURE_SELECT, u32(word))
		offered := arch.mmio_read32(d.common + DEVICE_FEATURE)
		if offered & want != want {
			return
		}
		taken := want | offered & (liked if word == 0 else FEATURE_ACCESS_PLATFORM)
		arch.mmio_write32(d.common + DRIVER_FEATURE_SELECT, u32(word))
		arch.mmio_write32(d.common + DRIVER_FEATURE, taken)
		if word == 0 {
			d.features = taken
		}
	}
	arch.mmio_write8(d.common + STATUS, ACKNOWLEDGE | DRIVER | FEATURES_OK)
	if arch.mmio_read8(d.common + STATUS) & FEATURES_OK == 0 {
		return
	}

	vector := thread.vector_alloc(name, arrived)
	if vector == 0 {
		return
	}
	table := pci.msix_open(dev) or_return
	pci.msix_route(table, 0, vector, arch.core().index)
	arch.mmio_write16(d.common + CONFIG_VECTOR, 0 if watch else NO_VECTOR)
	return d, true
}

// Resets the device. False on a timeout.
reset :: proc "contextless" (d: ^Device) -> bool {
	arch.mmio_write8(d.common + STATUS, 0)
	end := arch.tsc_us() + RESET_MS * 1000
	for {
		is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
		if arch.mmio_read8(d.common + STATUS) == 0 {
			return true
		}
		if is_late {
			return false
		}
		arch.pause()
	}
}

ready :: proc "contextless" (d: ^Device) {
	arch.mmio_write8(d.common + STATUS, ACKNOWLEDGE | DRIVER | FEATURES_OK | DRIVER_OK)
}

fail :: proc "contextless" (d: ^Device) {
	arch.mmio_write8(d.common + STATUS, arch.mmio_read8(d.common + STATUS) | FAILED) // a driver may not clear bits. [spec:virtio-1.2#p8] (2.1.1)
	pci.dma_disable(d.pci)
}

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1550003
queue_open :: proc "contextless" (d: ^Device, number, size: u16) -> (q: Queue, ok: bool) {
	q.number, q.size = number, size
	arch.mmio_write16(d.common + QUEUE_SELECT, number)
	if size > QUEUE_MOST || arch.mmio_read16(d.common + QUEUE_SIZE) < size {
		return
	}
	arch.mmio_write16(d.common + QUEUE_SIZE, size)
	arch.mmio_write16(d.common + QUEUE_VECTOR, 0)
	if arch.mmio_read16(d.common + QUEUE_VECTOR) != 0 {
		return
	}
	q.doorbell = d.notify + u64(arch.mmio_read16(d.common + QUEUE_NOTIFY_OFF)) * d.multiplier
	if !memory.is_mapped(q.doorbell, 2) {
		return
	}

	// All three parts fit in one page, at alignments of 16, 2 and 4.
	#assert(QUEUE_MOST * size_of(Descriptor) <= 2048 && 6 + QUEUE_MOST * size_of(Used) <= 1536)
	page := pci.dma_alloc(d.pci, 1)
	q.descriptors = ([^]Descriptor)(uintptr(page))
	q.available = ([^]u16)(uintptr(page + 2048))
	q.used_index = (^u16)(uintptr(page + 2560 + 2))
	q.used = ([^]Used)(uintptr(page + 2560 + 4))
	arch.mmio_write64(d.common + QUEUE_DESCRIPTORS, page)
	arch.mmio_write64(d.common + QUEUE_DRIVER, page + 2048)
	arch.mmio_write64(d.common + QUEUE_DEVICE, page + 2560)
	arch.mmio_write16(d.common + QUEUE_ENABLE, 1)
	return q, true
}

// Hands a descriptor chain to the device, which sees it after the next notify.
queue_submit :: proc "contextless" (q: ^Queue, head: u16) {
	q.available[2 + q.submitted & (q.size - 1)] = head
	q.submitted += 1
	intrinsics.atomic_store_explicit(&q.available[1], q.submitted, .Release)
}

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1570002
notify :: proc "contextless" (q: ^Queue) {
	arch.mmio_write16(q.doorbell, q.number)
}

// Takes the next completed chain. The driver must check that it had submitted `head`.
queue_reap :: proc "contextless" (q: ^Queue) -> (head, bytes: u32, ok: bool) {
	if q.reaped == intrinsics.atomic_load_explicit(q.used_index, .Acquire) {
		return
	}
	used := intrinsics.volatile_load(&q.used[q.reaped & (q.size - 1)])
	q.reaped += 1
	return used.id, used.length, true
}
