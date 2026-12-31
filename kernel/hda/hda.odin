/*
The HD Audio driver: picks the best output pin among the codecs of all controllers and plays the
samples of `audio` there. Follows High Definition Audio 1.0a. Call init once. Drivers 9
*/
// [spec:hda-1.0a], [doc:drivers#9]
package hda

import "kernel:arch"
import "kernel:audio"
import "kernel:log"
import "kernel:memory"
import "kernel:pci"
import "kernel:thread"

@(private)
RESET_MS :: 100 // our choice: for every register wait; they take microseconds
@(private)
VERB_US :: 10_000 // our choice: a codec responds in the next frame, 21 microseconds
@(private)
VERBS_MOST :: 4096 // our choice: several times what a large codec needs

@(private)
PERIOD_BYTES :: memory.PAGE_SIZE // 21 ms
@(private)
PERIODS :: 4
@(private)
BUFFER_BYTES :: PERIODS * PERIOD_BYTES
@(private)
IDLE_PERIODS :: 16 // our choice: silent periods before the stream stops, a third of a second
@(private)
STUCK_US :: 1_000_000 // our choice: a stream without progress is given up
@(private)
JACK_MS :: 300 // our choice: how often the headphone jack is polled
@(private)
STREAM_TAG :: 1 // [spec:hda-1.0a#p45] (3.3.35): 0 means unused

@(private)
Controller :: struct {
	device:    ^pci.Device,
	registers: u64,
	corb:      [^]u32,
	rirb:      u64, // entries of a response and its source
	entries:   u32, // of each ring
	written:   u32, // index of the last command
	read:      u32, // index of the last response read
}

@(private)
Codec :: struct {
	controller: ^Controller,
	address:    u32,
	verbs:      int,
	lost:       bool, // it did not respond, so it gets no more verbs
}

@(private)
Output :: struct {
	device: ^pci.Device,
	codec:  u32,
	path:   Path,
}

// Headphone detection: the codec to poll, and the paths of both outputs
@(private)
Jack :: struct {
	controller: Controller,
	codec:      Codec,
	speakers:   Path,
	headphones: Path,
}

// A connected pin, for display
Pin :: struct {
	codec:  u32, // vendor and device
	node:   u8,
	config: u32, // configuration default: location and device. [spec:hda-1.0a#p179] (7.3.3.31)
	plays:  bool, // it is in use as an output
}

PINS_MOST :: 32 // our choice
g_pins: [PINS_MOST]Pin
g_pin_count: int

@(private)
g_interrupt: thread.Event // from the stream
@(private)
g_rings: u64 // a page for both rings, used by one controller at a time
@(private)
g_stream: u64 // the registers of the output stream
@(private)
g_frames: [^]audio.Frame // the cyclic buffer
@(private)
g_list: [^]Buffer_Descriptor // one for each period
@(private)
g_jack: Jack

init :: proc "contextless" () {
	best: Output
	for &dev in pci.g_devs {
		if dev.class != 0x04 || dev.subclass != 0x03 {
			continue
		}
		c: Controller
		codecs := controller_start(&c, &dev)
		for address in u32(0) ..< 15 {
			if codecs & (1 << address) == 0 {
				continue
			}
			codec := Codec{controller = &c, address = address}
			pins_record(&codec)
			if route_find(&codec, &best.path) {
				best.device, best.codec = &dev, address
			}
		}
		if codecs != 0 {
			rings_stop(&c)
		}
	}
	if best.path.key != 0 {
		output_open(&best)
	}
}

// Resets the controller, starts its rings and returns a bitmap of its codecs.
// [spec:hda-1.0a#p63] (4.2) to [spec:hda-1.0a#p64] (4.4) and [spec:hda-1.0a#p97] (5.5.1)
@(private)
controller_start :: proc "contextless" (c: ^Controller, dev: ^pci.Device) -> (codecs: u32) {
	c.device = dev
	c.registers = pci.bar_map(dev, 0)
	if c.registers == 0 || !memory.is_mapped(c.registers, STREAMS) {
		return
	}
	pci.device_enable(dev, "hda")
	pci.no_snoop_disable(dev) // our buffers are cached, so its DMA must snoop
	capabilities := arch.mmio_read16(c.registers + GCAP)
	streams := u64(capabilities >> 12 + (capabilities >> 8) & 0xF + (capabilities >> 3) & 0x1F)
	if !memory.is_mapped(c.registers, STREAMS + streams * STREAM_STRIDE) {
		log.line("WARN", "HDA: invalid controller registers")
		return
	}
	if capabilities & 1 == 0 { // [spec:hda-1.0a#p30] (3.3.2) (64OK): buffers may be above 4 GiB
		log.line("WARN", "HDA: the controller has no 64-bit addresses")
		return
	}

	// All DMA must be stopped before a reset. [spec:hda-1.0a#p32] (3.3.7)
	if !rings_stop(c) {
		return
	}
	for i in 0 ..< streams {
		stream := c.registers + STREAMS + i * STREAM_STRIDE
		arch.mmio_write32(stream + SD_CTL, 0)
		if !log.mmio_wait32("HDA stream stop", stream + SD_CTL, SD_RUN, 0, RESET_MS) {
			return
		}
	}
	arch.mmio_write16(c.registers + STATESTS, 0x7FFF) // clear it, as it keeps its value over the reset
	arch.mmio_write32(c.registers + GCTL, 0)
	if !log.mmio_wait32("HDA reset", c.registers + GCTL, 1, 0, RESET_MS) {
		return
	}
	thread.sleep_ms(1) // the link stays in reset for at least 100 us, [spec:hda-1.0a#p98] (5.5.1.2)
	arch.mmio_write32(c.registers + GCTL, 1)
	if !log.mmio_wait32("HDA start", c.registers + GCTL, 1, 1, RESET_MS) {
		return
	}
	thread.sleep_ms(1) // codecs report within 521 us, [spec:hda-1.0a#p64] (4.3)
	codecs = u32(arch.mmio_read16(c.registers + STATESTS) & 0x7FFF)
	if codecs == 0 {
		log.line("INFO", "HDA: a controller without a codec")
		return
	}
	if !rings_start(c) {
		return 0
	}
	return
}

// [spec:hda-1.0a#p66] (4.4.1.3)
@(private)
rings_stop :: proc "contextless" (c: ^Controller) -> bool {
	arch.mmio_write8(c.registers + CORBCTL, 0)
	arch.mmio_write8(c.registers + RIRBCTL, 0)
	return log.mmio_wait32("HDA command ring stop", c.registers + CORBCTL, 1 << 1, 0, RESET_MS) &&
	       log.mmio_wait32("HDA response ring stop", c.registers + RIRBCTL, 1 << 1, 0, RESET_MS)
}

// [spec:hda-1.0a#p66] (4.4.1.3) and [spec:hda-1.0a#p70] (4.4.2.2)
@(private)
rings_start :: proc "contextless" (c: ^Controller) -> bool {
	if g_rings == 0 {
		g_rings = memory.boot_push_pages(1) // reused for the next controller
	}
	pci.dma_map(c.device, g_rings, memory.PAGE_SIZE)
	// Use the largest size that both rings support: 256, 16 or 2 entries. [spec:hda-1.0a#p40] (3.3.24) and [spec:hda-1.0a#p43] (3.3.31)
	sizes := arch.mmio_read8(c.registers + CORBSIZE) & arch.mmio_read8(c.registers + RIRBSIZE)
	size: u8 = 2 if sizes & 0x40 != 0 else 1 if sizes & 0x20 != 0 else 0
	c.entries = 256 if size == 2 else 16 if size == 1 else 2
	c.corb = ([^]u32)(uintptr(g_rings))
	c.rirb = g_rings + 2048
	c.written, c.read = 0, 0

	arch.mmio_write8(c.registers + CORBSIZE, size)
	arch.mmio_write32(c.registers + CORBLBASE, u32(g_rings))
	arch.mmio_write32(c.registers + CORBUBASE, u32(g_rings >> 32))
	// The bit should read 1 once the pointer is reset, but not every controller does that, so continue after 100 us.
	arch.mmio_write16(c.registers + CORBRP, 1 << 15)
	for end := arch.tsc_us() + 100; arch.mmio_read16(c.registers + CORBRP) >> 15 == 0 && arch.tsc_us() < end; {
		arch.pause()
	}
	arch.mmio_write16(c.registers + CORBRP, 0)
	arch.mmio_write16(c.registers + CORBWP, 0)

	arch.mmio_write8(c.registers + RIRBSIZE, size)
	arch.mmio_write32(c.registers + RIRBLBASE, u32(c.rirb))
	arch.mmio_write32(c.registers + RIRBUBASE, u32(c.rirb >> 32))
	arch.mmio_write16(c.registers + RIRBWP, 1 << 15) // reset
	arch.mmio_write16(c.registers + RINTCNT, 1)

	// Responses are polled, so the controller interrupt stays off. RINTCTL is still set and its flag cleared, as some
	// controllers stop processing commands otherwise.
	arch.mmio_write8(c.registers + CORBCTL, 1 << 1)
	arch.mmio_write8(c.registers + RIRBCTL, 1 << 1 | 1 << 0)
	return log.mmio_wait32("HDA command ring start", c.registers + CORBCTL, 1 << 1, 1 << 1, RESET_MS) &&
	       log.mmio_wait32("HDA response ring start", c.registers + RIRBCTL, 1 << 1, 1 << 1, RESET_MS)
}

// Sends a verb (bits 19:0) to a node and polls for the response. Returns 0 on a timeout, and from then on for that
// codec. [spec:hda-1.0a#p59] (3.7), [spec:hda-1.0a#p67] (4.4.1.4) and [spec:hda-1.0a#p68] (4.4.2)
@(private)
verb_send :: proc "contextless" (k: ^Codec, node: u8, verb: u32) -> u32 {
	c := k.controller
	if k.lost || k.verbs == VERBS_MOST {
		return 0
	}
	k.verbs += 1
	mask := c.entries - 1
	c.written = (c.written + 1) & mask
	c.corb[c.written] = k.address << 28 | u32(node) << 20 | verb
	arch.mfence()
	arch.mmio_write16(c.registers + CORBWP, u16(c.written))

	end := arch.tsc_us() + VERB_US
	for {
		is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
		for c.read != u32(arch.mmio_read16(c.registers + RIRBWP)) & mask {
			c.read = (c.read + 1) & mask
			response := arch.mmio_read32(c.rirb + u64(c.read) * 8)
			from := arch.mmio_read32(c.rirb + u64(c.read) * 8 + 4)
			arch.mmio_write8(c.registers + RIRBSTS, 1 << 2 | 1 << 0)
			if from & 0x1F == k.address { // from this codec, and solicited
				return response
			}
		}
		if is_late {
			break
		}
		arch.pause()
	}
	log.line("WARN", "HDA: a codec does not respond")
	k.lost = true
	return 0
}

// Sets up the chosen path and its stream, and starts the threads.
@(private)
output_open :: proc "contextless" (out: ^Output) {
	c := &g_jack.controller
	if controller_start(c, out.device) & (1 << out.codec) == 0 {
		return
	}
	capabilities := arch.mmio_read16(c.registers + GCAP)
	inputs := u64((capabilities >> 8) & 0xF)
	if capabilities >> 12 == 0 {
		log.line("WARN", "HDA: no output stream")
		return
	}
	vector := thread.vector_alloc("HDA", &g_interrupt)
	if !pci.message_enable(out.device, vector) {
		log.line("WARN", "HDA: no MSI or MSI-X")
		return
	}

	codec := &g_jack.codec
	codec^ = {controller = c, address = out.codec}
	vendor := parameter(codec, 0, 0x00) // [spec:hda-1.0a#p200] (7.3.4.1)
	route_apply(codec, &out.path, STREAM_TAG)
	// Several converters may play one stream. [spec:hda-1.0a#p21] (2.2)
	has_jack := out.path.key >> 8 > 1 && route_find(codec, &g_jack.headphones, jack = true)
	if has_jack {
		g_jack.speakers = out.path
		route_apply(codec, &g_jack.headphones, STREAM_TAG)
	} else {
		rings_stop(c) // no more verbs
	}
	if codec.lost {
		return
	}
	for &pin in g_pins[:g_pin_count] {
		pin.plays = pin.codec == vendor && (pin.node == out.path.nodes[0] || (has_jack && pin.node == g_jack.headphones.nodes[0]))
	}

	g_stream = c.registers + STREAMS + inputs * STREAM_STRIDE // the first output stream
	buffer := pci.dma_alloc(c.device, PERIODS)
	g_frames = ([^]audio.Frame)(uintptr(buffer))
	g_list = ([^]Buffer_Descriptor)(uintptr(pci.dma_alloc(c.device, 1))) // [spec:hda-1.0a#p57] (3.6.2)
	for i in 0 ..< PERIODS {
		g_list[i] = {address = buffer + u64(i) * PERIOD_BYTES, length = PERIOD_BYTES, flags = 1}
	}
	arch.mmio_write32(c.registers + INTCTL, 1 << 31 | 1 << uint(inputs)) // [spec:hda-1.0a#p36] (3.3.14)

	audio.open()
	thread.start("audio", run, .Urgent)
	if has_jack {
		thread.start("audio jack", jack_run)
	}

	log.line("INFO", "Audio: codec ", log.Hex(vendor), ", pin ", u64(out.path.nodes[0]), ", converter ", u64(out.path.nodes[out.path.count - 1]))
}

/*
Turns the speakers off while headphones are connected. It polls, as unsolicited responses need the controller
interrupt, which shares its vector with the stream.
*/
@(private)
jack_run :: proc "contextless" () -> ! {
	codec := &g_jack.codec
	used := false
	for !codec.lost {
		codec.verbs = 0 // that limit is only for walking a codec
		now := jack_is_plugged(codec, g_jack.headphones.nodes[0])
		if now != used && !codec.lost {
			used = now
			speakers_enable(codec, &g_jack.speakers, !used)
			log.line("INFO", "Audio: headphones connected" if used else "Audio: headphones disconnected")
		}
		thread.sleep_ms(JACK_MS)
	}
	log.line("WARN", "Audio: headphone detection stopped")
	never: thread.Event
	for {
		thread.wait(&never)
	}
}

// Resets the stream to the start of the buffer, and sets its registers again.
// [spec:hda-1.0a#p45] (3.3.35) (SRST) and [spec:hda-1.0a#p72] (4.5.3)
@(private)
stream_prepare :: proc "contextless" () -> bool {
	arch.mmio_write32(g_stream + SD_CTL, SD_RESET)
	if !log.mmio_wait32("HDA stream reset", g_stream + SD_CTL, SD_RESET, SD_RESET, RESET_MS) {
		return false
	}
	arch.mmio_write32(g_stream + SD_CTL, 0)
	if !log.mmio_wait32("HDA stream reset", g_stream + SD_CTL, SD_RESET, 0, RESET_MS) {
		return false
	}
	list := u64(uintptr(g_list))
	arch.mmio_write32(g_stream + SD_CBL, BUFFER_BYTES)
	arch.mmio_write16(g_stream + SD_LVI, PERIODS - 1)
	arch.mmio_write16(g_stream + SD_FMT, FORMAT_48K_16_STEREO)
	arch.mmio_write32(g_stream + SD_BDPL, u32(list))
	arch.mmio_write32(g_stream + SD_BDPU, u32(list >> 32))
	return true
}

/*
Keeps the cyclic buffer filled while there are samples. It starts with silence, which gives the producer
time to get ahead. Each period that has been played is filled again.
High Definition Audio 1.0a, 4.5.4 and 4.5.6
*/
// [spec:hda-1.0a#p73] (4.5.4), [spec:hda-1.0a#p73] (4.5.6)
@(private)
run :: proc "contextless" () -> ! {
	CONTROL :: STREAM_TAG << 20 | SD_INTERRUPT_ON_COMPLETION | SD_RUN
	frames := PERIOD_BYTES / size_of(audio.Frame)
	for {
		audio.wait_readable()
		if !stream_prepare() {
			break
		}
		for i in 0 ..< BUFFER_BYTES / size_of(audio.Frame) {
			g_frames[i] = {}
		}
		arch.mfence()
		arch.mmio_write32(g_stream + SD_CTL, CONTROL)

		next, silent := 0, 0
		moved := arch.tsc_us()
		for silent < IDLE_PERIODS && arch.tsc_us() - moved < STUCK_US {
			thread.wait(&g_interrupt, moved + STUCK_US)
			// Clear the status before reading the position. Write it as a byte, [spec:hda-1.0a#p73] (4.5.6): with a 32-bit write, QEMU stores the
			// ones instead of clearing the bits, and the interrupt never ends.
			arch.mmio_write8(g_stream + SD_STS, SD_STATUS_ALL)
			// A period is free once the position has passed it. The interrupt may come earlier, by the length of the FIFO;
			// then the next interrupt handles the period. [spec:hda-1.0a#p47] (3.3.36) and [spec:hda-1.0a#p48] (3.3.37)
			playing := int(arch.mmio_read32(g_stream + SD_LPIB) % BUFFER_BYTES / PERIOD_BYTES)
			for next != playing {
				period := g_frames[next * frames:][:frames]
				taken := audio.read(period)
				for &frame in period[taken:] {
					frame = {}
				}
				silent = silent + 1 if taken == 0 else 0
				next = (next + 1) % PERIODS
				moved = arch.tsc_us()
			}
		}
		stuck := silent < IDLE_PERIODS
		arch.mmio_write32(g_stream + SD_CTL, STREAM_TAG << 20)
		log.mmio_wait32("HDA stream stop", g_stream + SD_CTL, SD_RUN, 0, RESET_MS)
		if stuck {
			break
		}
	}
	log.line("WARN", "Audio: the stream stalled")
	audio.close()
}
