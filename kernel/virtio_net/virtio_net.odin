/*
The virtio network card. Moves whole frames between the device and the slots of its client. One thread calls open and
then, for each direction, submit and reap. Follows Virtio 1.2. Drivers 11
*/
// [spec:virtio-1.2], [doc:drivers#11]
package virtio_net

import "kernel:arch"
import "kernel:card"
import "kernel:log"
import "kernel:pci"
import "kernel:thread"
import "kernel:virtio"

#assert(card.HEADER_BYTES == 12) // before each frame. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2280006

@(private)
TYPE :: 1 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2180001
@(private)
FEATURE_MAC :: 1 << 5 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2200003

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2190002
#assert(u16(card.Direction.Receive) == 0 && u16(card.Direction.Send) == 1)

@(private)
Queue :: struct {
	using queue: virtio.Queue,
	stride:      u16, // descriptors of a slot: one to receive, two to send
	lent:        [card.SLOTS]bool, // submitted to the device
}

@(private)
g_queues: [card.Direction]Queue

// Starts the first card. `arrived` is raised when either direction can be reaped.
open :: proc "contextless" (receive, send: ^card.Slots, arrived: ^thread.Event) -> (c: card.Card, ok: bool) {
	dev := virtio.find(TYPE, older = 0x1000)
	if dev == nil {
		return
	}
	c = {submit = submit, notify = notify, reap = reap}
	c.mac, ok = card_start(dev, {.Receive = receive, .Send = send}, arrived)
	if !ok {
		log.line("WARN", "virtio-net: cannot start the device")
	}
	return
}

@(private)
card_start :: proc "contextless" (dev: ^pci.Device, slots: [card.Direction]^card.Slots, arrived: ^thread.Event) -> (mac: [6]u8, ok: bool) {
	d := virtio.start(dev, size_of(mac), FEATURE_MAC, "network", arrived) or_return
	defer if !ok {
		virtio.fail(&d)
	}
	for direction in slots {
		pci.dma_map(dev, u64(uintptr(direction)), size_of(card.Slots))
	}
	header := pci.dma_alloc(dev, 1) // always zero: no checksum or segmentation offload
	for &q, direction in g_queues {
		q.stride = 1 if direction == .Receive else 2
		q.queue = virtio.queue_open(&d, u16(direction), card.SLOTS * q.stride) or_return
		for i in 0 ..< u16(card.SLOTS) {
			slot := u64(uintptr(&slots[direction][i]))
			if direction == .Receive {
				q.descriptors[i] = {slot, card.SLOT_BYTES, virtio.DESCRIPTOR_WRITE, 0}
			} else {
				q.descriptors[2 * i] = {header, card.HEADER_BYTES, virtio.DESCRIPTOR_NEXT, 2 * i + 1}
				q.descriptors[2 * i + 1] = {slot + card.HEADER_BYTES, 0, 0, 0}
			}
		}
	}
	for &b, i in mac {
		b = arch.mmio_read8(d.config + u64(i))
	}
	virtio.ready(&d)
	return mac, true
}

// Submits a slot: to receive into, or to send a frame of `bytes`. The card sees it after the next notify.
submit :: proc "contextless" (direction: card.Direction, slot: u32, bytes: u32 = 0) {
	q := &g_queues[direction]
	if slot >= card.SLOTS || q.lent[slot] {
		return
	}
	q.lent[slot] = true
	head := u16(slot) * q.stride
	if direction == .Send {
		q.descriptors[head + 1].length = bytes
	}
	virtio.queue_submit(q, head)
}

notify :: proc "contextless" (direction: card.Direction) {
	virtio.notify(&g_queues[direction])
}

// Takes back a slot, with the length of its frame. 0 if the card reports an invalid length.
reap :: proc "contextless" (direction: card.Direction) -> (slot: u32, bytes: u32, ok: bool) {
	q := &g_queues[direction]
	for {
		head, length := virtio.queue_reap(q) or_return
		slot = head / u32(q.stride)
		if slot >= card.SLOTS || !q.lent[slot] {
			continue
		}
		q.lent[slot] = false
		if length >= card.HEADER_BYTES + card.FRAME_BYTES_LEAST && length <= card.HEADER_BYTES + card.FRAME_BYTES_MOST {
			bytes = length - card.HEADER_BYTES
		}
		return slot, bytes, true
	}
}
