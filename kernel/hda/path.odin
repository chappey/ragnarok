#+private
// Finds and sets up a path from an output pin of a codec to a converter. The number of verbs is bounded, even if a codec
// returns invalid data.
package hda

NODES :: 128 // a node has a 7 bit number. [spec:hda-1.0a#p130] (7.1.2)
LINKS_MOST :: 32 // our choice: inputs of one widget; the rest are ignored

// [spec:hda-1.0a#p143] (7.3.3) (verbs) and [spec:hda-1.0a#p200] (7.3.4) (parameters)
PARAMETER :: 0xF00_00
CONNECTION_SELECT :: 0x701_00
CONNECTION_ENTRIES :: 0xF02_00
POWER_STATE :: 0x705_00
STREAM_CHANNEL :: 0x706_00
PIN_CONTROL :: 0x707_00
PIN_SENSE :: 0xF09_00
EAPD_ENABLE :: 0x70C_00
CONFIG_DEFAULT :: 0xF1C_00
CONVERTER_FORMAT :: 0x2_0000
AMPLIFIER :: 0x3_0000

NODE_COUNT :: 0x04
GROUP_TYPE :: 0x05
WIDGET_CAPS :: 0x09
PIN_CAPS :: 0x0C
INPUT_AMP_CAPS :: 0x0D
LIST_LENGTH :: 0x0E
OUTPUT_AMP_CAPS :: 0x12

// Audio widget capabilities. [spec:hda-1.0a#p203] (7.3.4.6)
WIDGET_IN_AMP :: 1 << 1
WIDGET_OUT_AMP :: 1 << 2
WIDGET_AMP_OVERRIDE :: 1 << 3
WIDGET_DIGITAL :: 1 << 9
WIDGET_POWER :: 1 << 10

// Pin capabilities. [spec:hda-1.0a#p208] (7.3.4.9)
PIN_PRESENCE :: 1 << 2
PIN_HEADPHONES :: 1 << 3 // has a headphone amplifier
PIN_OUTPUT :: 1 << 4

PIN_OUT :: 1 << 6 // output enable, in the pin control. [spec:hda-1.0a#p163] (7.3.3.13)
JACK_OVERRIDE :: 1 << 8 // presence detection does not work. [spec:hda-1.0a#p179] (7.3.3.31)
SENSE_PRESENT :: 1 << 31 // [spec:hda-1.0a#p167] (7.3.3.15)

Widget_Type :: enum u32 {
	Output   = 0,
	Mixer    = 2,
	Selector = 3,
	Pin      = 4,
}

FORMAT_48K_16_STEREO :: 0x0011 // [spec:hda-1.0a#p60] (3.7.1)
ATTENUATION :: 12 * 4 // our choice: 12 dB below full, counted in steps of 0.25 dB

Path :: struct {
	key:     u32, // priority of the pin, 0 for no path
	group:   u8, // the audio function group
	count:   int,
	nodes:   [NODES]u8, // the pin first, the converter last
	picks:   [NODES]u8, // which input of nodes[i] leads to nodes[i + 1]
}

parameter :: proc "contextless" (codec: ^Codec, node: u8, id: u32) -> u32 {
	return verb_send(codec, node, PARAMETER | id)
}

widget_type :: proc "contextless" (caps: u32) -> Widget_Type {
	return Widget_Type((caps >> 20) & 0xF)
}

// Returns the range of child nodes of the root or of a function group.
// [spec:hda-1.0a#p201] (7.3.4.3)
children :: proc "contextless" (codec: ^Codec, node: u8) -> (first, end: int) {
	value := parameter(codec, node, NODE_COUNT)
	first = int((value >> 16) & 0xFF)
	end = min(first + int(value & 0xFF), NODES)
	return
}

// Reads the connection list of a widget, with ranges expanded. [spec:hda-1.0a#p130] (7.1.2) and [spec:hda-1.0a#p144] (7.3.3.3)
connections :: proc "contextless" (codec: ^Codec, node: u8, into: ^[LINKS_MOST]u8) -> (count: int) {
	length := parameter(codec, node, LIST_LENGTH)
	long := length & 0x80 != 0
	per, width := 2 if long else 4, uint(16 if long else 8)
	range_bit := u32(1) << (width - 1)
	word, previous: u32
	for i in 0 ..< int(length & 0x7F) {
		if i % per == 0 {
			word = verb_send(codec, node, CONNECTION_ENTRIES | u32(i))
		}
		entry := (word >> (uint(i % per) * width)) & (range_bit << 1 - 1)
		value := entry &~ range_bit
		first := previous + 1 if entry & range_bit != 0 && previous != 0 else value
		for v := first; v <= value && count < len(into); v += 1 {
			into[count] = u8(v) if v < NODES else 0 // 0 marks an invalid entry, as the index must stay correct
			count += 1
		}
		previous = value
	}
	return
}

// Finds the shortest path from the pin to an analog converter, through selectors and mixers. A breadth-first search that
// visits every node once.
path_find :: proc "contextless" (codec: ^Codec, first, end: int, pin: u8, path: ^Path) -> bool {
	queue, parent, pick: [NODES]u8
	queue[0] = pin
	head, tail := 0, 1
	for head < tail {
		node := queue[head]
		head += 1
		list: [LINKS_MOST]u8
		for input, index in list[:connections(codec, node, &list)] {
			if int(input) < first || int(input) >= end || input == pin || input == 0 || parent[input] != 0 {
				continue
			}
			parent[input], pick[input] = node, u8(index)
			caps := parameter(codec, input, WIDGET_CAPS)
			#partial switch widget_type(caps) {
			case .Mixer, .Selector:
				queue[tail] = input
				tail += 1
			case .Output:
				if caps & WIDGET_DIGITAL != 0 {
					continue
				}
				count := 1
				for at := input; at != pin; at = parent[at] {
					count += 1
				}
				path.count = count
				for at, i := input, count - 1; i >= 0; i -= 1 {
					path.nodes[i] = at
					if i > 0 {
						path.picks[i - 1] = pick[at]
					}
					at = parent[at]
				}
				return true
			}
		}
	}
	return false
}

// Replaces `best` if the codec has a path with a higher priority: speakers, then line out, then headphones, and then the
// order in the configuration defaults. With `jack`, only considers headphone pins with presence detection. [doc:drivers#9] (9.2)
// and 9.4
// [spec:hda-1.0a#p179] (7.3.3.31) (the default) and [spec:hda-1.0a#p208] (7.3.4.9) (pin capabilities)
route_find :: proc "contextless" (codec: ^Codec, best: ^Path, jack := false) -> (found: bool) {
	group, groups_end := children(codec, 0)
	for ; group < groups_end; group += 1 {
		if parameter(codec, u8(group), GROUP_TYPE) & 0xFF != 0x01 { // audio. [spec:hda-1.0a#p201] (7.3.4.4)
			continue
		}
		first, end := children(codec, u8(group))
		for node in first ..< end {
			caps := parameter(codec, u8(node), WIDGET_CAPS)
			if widget_type(caps) != .Pin || caps & WIDGET_DIGITAL != 0 {
				continue
			}
			pin_caps := parameter(codec, u8(node), PIN_CAPS)
			if pin_caps & PIN_OUTPUT == 0 {
				continue
			}
			config := verb_send(codec, u8(node), CONFIG_DEFAULT)
			rank: u32
			switch (config >> 20) & 0xF { // the default device
			case 1: rank = 3 // speaker
			case 0: rank = 2 // line out
			case 2: rank = 1 // headphones
			}
			if rank == 0 || config >> 30 == 1 { // nothing is connected
				continue
			}
			if jack && (rank != 1 || pin_caps & PIN_PRESENCE == 0 || config & JACK_OVERRIDE != 0) {
				continue
			}
			// The lowest association, and in it the lowest sequence, is the front pair.
			key := rank << 8 | (0xFF - config & 0xFF)
			path: Path
			if key > best.key && path_find(codec, first, end, u8(node), &path) {
				path.key, path.group = key, u8(group)
				best^ = path
				found = true
			}
		}
	}
	return
}

// Unmutes an amplifier and applies as much of the attenuation as it supports. `quarters` is in quarters of a decibel.
// Returns the rest. [spec:hda-1.0a#p147] (7.3.3.7) and [spec:hda-1.0a#p209] (7.3.4.10)
amplifier_set :: proc "contextless" (codec: ^Codec, group, node: u8, caps, id, payload: u32, quarters: int) -> int {
	amp := parameter(codec, node if caps & WIDGET_AMP_OVERRIDE != 0 else group, id)
	zero := int(amp & 0x7F) // the step that means 0 dB
	step := int((amp >> 16) & 0x7F) + 1 // in quarters of a decibel
	down := min(quarters / step, zero)
	verb_send(codec, node, AMPLIFIER | payload | 0x3000 | u32(zero - down)) // left and right, not muted
	return quarters - down * step
}

// Powers, selects and unmutes everything on the path and binds its converter to the stream.
// [spec:hda-1.0a#p143] (7.3.3) and [spec:hda-1.0a#p72] (4.5.3)
route_apply :: proc "contextless" (codec: ^Codec, path: ^Path, stream: u32) {
	verb_send(codec, path.group, POWER_STATE) // D0
	quarters := ATTENUATION
	// From the converter to the pin, so that the attenuation is applied as early as possible.
	for i := path.count - 1; i >= 0; i -= 1 {
		node := path.nodes[i]
		caps := parameter(codec, node, WIDGET_CAPS)
		type := widget_type(caps)
		if caps & WIDGET_POWER != 0 {
			verb_send(codec, node, POWER_STATE)
		}
		if i < path.count - 1 {
			if type == .Mixer { // it adds all inputs, each with its own amplifier
				if caps & WIDGET_IN_AMP != 0 && path.picks[i] < 16 {
					amplifier_set(codec, path.group, node, caps, INPUT_AMP_CAPS, 0x4000 | u32(path.picks[i]) << 8, 0)
				}
			} else {
				list: [LINKS_MOST]u8
				if connections(codec, node, &list) > 1 {
					verb_send(codec, node, CONNECTION_SELECT | u32(path.picks[i]))
				}
			}
		}
		if caps & WIDGET_OUT_AMP != 0 {
			quarters = amplifier_set(codec, path.group, node, caps, OUTPUT_AMP_CAPS, 0x8000, quarters)
		}
	}
	verb_send(codec, path.nodes[path.count - 1], CONVERTER_FORMAT | FORMAT_48K_16_STEREO)
	verb_send(codec, path.nodes[path.count - 1], STREAM_CHANNEL | stream << 4)

	pin := path.nodes[0]
	pin_caps := parameter(codec, pin, PIN_CAPS)
	headphones := (verb_send(codec, pin, CONFIG_DEFAULT) >> 20) & 0xF == 2 && pin_caps & PIN_HEADPHONES != 0
	verb_send(codec, pin, PIN_CONTROL | PIN_OUT | (1 << 7 if headphones else 0))
	if pin_caps & (1 << 16) != 0 { // an external amplifier, [spec:hda-1.0a#p169] (7.3.3.16)
		verb_send(codec, pin, EAPD_ENABLE | 1 << 1)
	}
}

// Whether something is plugged into the jack of a pin. [spec:hda-1.0a#p167] (7.3.3.15)
jack_is_plugged :: proc "contextless" (codec: ^Codec, pin: u8) -> bool {
	return verb_send(codec, pin, PIN_SENSE) & SENSE_PRESENT != 0
}

// Enables or disables the speaker pin. The headphone pin is always enabled.
speakers_enable :: proc "contextless" (codec: ^Codec, path: ^Path, on: bool) {
	verb_send(codec, path.nodes[0], PIN_CONTROL | (PIN_OUT if on else 0))
}

// Records the connected pins of a codec in g_pins.
pins_record :: proc "contextless" (codec: ^Codec) {
	vendor := parameter(codec, 0, 0x00) // [spec:hda-1.0a#p200] (7.3.4.1)
	group, groups_end := children(codec, 0)
	for ; group < groups_end; group += 1 {
		first, end := children(codec, u8(group))
		for node in first ..< end {
			if g_pin_count == PINS_MOST || widget_type(parameter(codec, u8(node), WIDGET_CAPS)) != .Pin {
				continue
			}
			config := verb_send(codec, u8(node), CONFIG_DEFAULT)
			if config >> 30 == 1 { // nothing is connected
				continue
			}
			g_pins[g_pin_count] = {codec = vendor, node = u8(node), config = config}
			g_pin_count += 1
		}
	}
}