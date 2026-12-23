/*
The virtio network card: moves whole frames between it and slots of memory, whose owner decides what
is in them. Follows Virtio 1.2. One thread calls open and then, for each direction, submit and reap.
Drivers 11
*/
package virtio_net

import "kernel:arch"
import "kernel:log"
import "kernel:pci"
import "kernel:thread"
import "kernel:virtio"

SLOTS :: 64 // our choice, for each direction
HEADER_BYTES :: 12 // before each frame. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2280006
SLOT_BYTES :: 2048 // HEADER_BYTES, which the card may write, and then the frame
FRAME_BYTES_LEAST :: 14
FRAME_BYTES_MOST  :: 1514 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2340003

Slot :: [SLOT_BYTES]u8

@(private)
TYPE :: 1 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2180001
@(private)
FEATURE_MAC :: 1 << 5 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2200003

Direction :: enum u16 { // the numbers of the queues, https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2190002
	Receive,
	Send,
}

// A slot is lent while the card has it.
@(private)
Queue :: struct {
	using queue: virtio.Queue,
	stride:      u16, // descriptors of a slot: one to receive, two to send
	lent:        [SLOTS]bool,
}

@(private)
g_queues: [Direction]Queue

// Starts the first card there is. `arrived` is raised when a slot of either direction can be taken.
open :: proc "contextless" (receive, send: ^[SLOTS]Slot, arrived: ^thread.Event) -> (mac: [6]u8, ok: bool) {
	dev := virtio.find(TYPE, older = 0x1000)
	if dev == nil {
		return
	}
	mac, ok = card_start(dev, {.Receive = receive, .Send = send}, arrived)
	if !ok {
		log.line("WARN", "virtio-net: the card does not start")
	}
	return
}

@(private)
card_start :: proc "contextless" (dev: ^pci.Device, slots: [Direction]^[SLOTS]Slot, arrived: ^thread.Event) -> (mac: [6]u8, ok: bool) {
	d := virtio.start(dev, size_of(mac), FEATURE_MAC, "network", arrived) or_return
	defer if !ok {
		virtio.fail(&d)
	}
	for direction in slots {
		pci.dma_allow(dev, u64(uintptr(direction)), size_of([SLOTS]Slot))
	}
	header := pci.dma_push(dev, 1) // always zero: a whole frame with nothing left to do
	for &q, direction in g_queues {
		q.stride = 1 if direction == .Receive else 2
		q.queue = virtio.queue_open(&d, u16(direction), SLOTS * q.stride) or_return
		for i in 0 ..< u16(SLOTS) {
			slot := u64(uintptr(&slots[direction][i]))
			if direction == .Receive {
				q.descriptors[i] = {slot, SLOT_BYTES, virtio.DESCRIPTOR_WRITE, 0}
			} else {
				q.descriptors[2 * i] = {header, HEADER_BYTES, virtio.DESCRIPTOR_NEXT, 2 * i + 1}
				q.descriptors[2 * i + 1] = {slot + HEADER_BYTES, 0, 0, 0}
			}
		}
	}
	for &b, i in mac {
		b = arch.mmio_read8(d.config + u64(i))
	}
	virtio.ready(&d)
	return mac, true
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
	virtio.queue_submit(q, head)
}

notify :: proc "contextless" (direction: Direction) {
	virtio.notify(&g_queues[direction])
}

// Gets a slot back, and how long the frame in it is; 0 if the card made no sense.
reap :: proc "contextless" (direction: Direction) -> (slot: u32, bytes: u32, ok: bool) {
	q := &g_queues[direction]
	for {
		head, length := virtio.queue_reap(q) or_return
		slot = head / u32(q.stride)
		if slot >= SLOTS || !q.lent[slot] {
			continue
		}
		q.lent[slot] = false
		if length >= HEADER_BYTES + FRAME_BYTES_LEAST && length <= HEADER_BYTES + FRAME_BYTES_MOST {
			bytes = length - HEADER_BYTES
		}
		return slot, bytes, true
	}
}
