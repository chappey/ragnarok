/*
The virtio console: a channel of bytes to whoever runs the machine, if they attach one. It moves them
between the device and memory whose owner decides what they mean. It wants only the first port, and
nothing the device offers beyond that. Follows Virtio 1.2. One thread calls open and then, for each
direction, submit and reap. Drivers 14
*/
package virtio_console

import "kernel:log"
import "kernel:pci"
import "kernel:thread"
import "kernel:virtio"

@(private)
TYPE :: 3 // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2910001
@(private)
CONFIG_BYTES :: 4 // the size of the console, which is not wanted either
@(private)
QUEUE_SIZE :: 2 // only one is in use, but some devices have no queues of one

Direction :: enum u16 { // the numbers of the queues, https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2920002
	Receive,
	Send,
}

// One piece of memory is lent to the device at a time, so the bytes stay in order and nothing has to be
// copied. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2980006
@(private)
Queue :: struct {
	using queue: virtio.Queue,
	memory:      []u8,
	lent:        u32, // bytes; 0 while the device has nothing
}

@(private)
g_queues: [Direction]Queue

is_there :: proc "contextless" () -> bool {
	return virtio.find(TYPE, older = 0x1003) != nil
}

// Starts the first console there is. `arrived` is raised when something of either direction can be reaped.
open :: proc "contextless" (receive, send: []u8, arrived: ^thread.Event) -> bool {
	dev := virtio.find(TYPE, older = 0x1003)
	if dev == nil {
		return false
	}
	if !console_start(dev, {.Receive = receive, .Send = send}, arrived) {
		log.line("WARN", "virtio-console: it does not start")
		return false
	}
	return true
}

@(private)
console_start :: proc "contextless" (dev: ^pci.Device, memories: [Direction][]u8, arrived: ^thread.Event) -> (ok: bool) {
	d := virtio.start(dev, CONFIG_BYTES, 0, "host", arrived) or_return
	defer if !ok {
		virtio.fail(&d)
	}
	for &q, direction in g_queues {
		q.memory = memories[direction]
		pci.dma_allow(dev, u64(uintptr(raw_data(q.memory))), u64(len(q.memory)))
		q.queue = virtio.queue_open(&d, u16(direction), QUEUE_SIZE) or_return
	}
	virtio.ready(&d)
	return true
}

is_lent :: proc "contextless" (direction: Direction) -> bool {
	return g_queues[direction].lent != 0
}

// Lends the device a piece of the memory: to fill it as far as it can, or to send all of it.
submit :: proc "contextless" (direction: Direction, at, bytes: u64) {
	q := &g_queues[direction]
	size := u64(len(q.memory))
	if q.lent != 0 || bytes == 0 || at >= size || bytes > size - at {
		return
	}
	q.lent = u32(bytes)
	q.descriptors[0] = {
		address = u64(uintptr(raw_data(q.memory))) + at,
		length  = q.lent,
		flags   = virtio.DESCRIPTOR_WRITE if direction == .Receive else 0,
	}
	virtio.queue_submit(q, 0)
	virtio.notify(q)
}

// Gets the memory back, and how many bytes of it were filled or sent; 0 if the device made no sense.
reap :: proc "contextless" (direction: Direction) -> (bytes: u64, ok: bool) {
	q := &g_queues[direction]
	for {
		head, filled := virtio.queue_reap(q) or_return
		if head != 0 || q.lent == 0 {
			continue
		}
		lent := q.lent
		q.lent = 0
		if direction == .Send {
			return u64(lent), true
		}
		return u64(filled) if filled <= lent else 0, true
	}
}
