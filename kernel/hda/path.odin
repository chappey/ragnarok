// Finds the way from an output pin of a codec to a converter and sets it up. Knows verbs and
// widgets, not the controller. A codec that answers nonsense costs a bounded number of verbs.
package hda

// Sends a verb (bits 19:0) to a node and returns the response, or 0 if there is none.
@(private)
Send :: proc "contextless" (codec: rawptr, node: u8, verb: u32) -> u32

@(private)
NODES :: 128 // a node has a 7 bit number. High Definition Audio 1.0a, 7.1.2
@(private)
LINKS_MOST :: 32 // our choice: inputs of one widget that are looked at

// High Definition Audio 1.0a, 7.3.3 (verbs) and 7.3.4 (parameters)
@(private)
PARAMETER :: 0xF00_00
@(private)
CONNECTION_SELECT :: 0x701_00
@(private)
CONNECTION_ENTRIES :: 0xF02_00
@(private)
POWER_STATE :: 0x705_00
@(private)
STREAM_CHANNEL :: 0x706_00
@(private)
PIN_CONTROL :: 0x707_00
@(private)
EAPD_ENABLE :: 0x70C_00
@(private)
CONFIG_DEFAULT :: 0xF1C_00
@(private)
CONVERTER_FORMAT :: 0x2_0000
@(private)
AMPLIFIER :: 0x3_0000

@(private)
NODE_COUNT :: 0x04
@(private)
GROUP_TYPE :: 0x05
@(private)
WIDGET_CAPS :: 0x09
@(private)
PIN_CAPS :: 0x0C
@(private)
INPUT_AMP_CAPS :: 0x0D
@(private)
LIST_LENGTH :: 0x0E
@(private)
OUTPUT_AMP_CAPS :: 0x12

// Audio widget capabilities. High Definition Audio 1.0a, 7.3.4.6
@(private)
WIDGET_IN_AMP :: 1 << 1
@(private)
WIDGET_OUT_AMP :: 1 << 2
@(private)
WIDGET_AMP_OVERRIDE :: 1 << 3
@(private)
WIDGET_DIGITAL :: 1 << 9
@(private)
WIDGET_POWER :: 1 << 10

@(private)
Widget_Type :: enum u32 {
	Output   = 0,
	Mixer    = 2,
	Selector = 3,
	Pin      = 4,
}

@(private)
FORMAT_48K_16_STEREO :: 0x0011 // High Definition Audio 1.0a, 3.7.1
@(private)
ATTENUATION :: 12 * 4 // our choice: 12 dB below full, counted in steps of 0.25 dB

@(private)
Route :: struct {
	key:     u32, // how much the pin is wanted; 0 is no route
	group:   u8, // the audio function group
	count:   int,
	nodes:   [NODES]u8, // the pin first, the converter last
	picks:   [NODES]u8, // which input of nodes[i] leads to nodes[i + 1]
}

@(private)
parameter :: proc "contextless" (send: Send, codec: rawptr, node: u8, id: u32) -> u32 {
	return send(codec, node, PARAMETER | id)
}

@(private)
widget_type :: proc "contextless" (caps: u32) -> Widget_Type {
	return Widget_Type((caps >> 20) & 0xF)
}

// The nodes that a root or function group node has below it, within the numbers there are.
// High Definition Audio 1.0a, 7.3.4.3
@(private)
children :: proc "contextless" (send: Send, codec: rawptr, node: u8) -> (first, end: int) {
	value := parameter(send, codec, node, NODE_COUNT)
	first = int((value >> 16) & 0xFF)
	end = min(first + int(value & 0xFF), NODES)
	return
}

// Reads the inputs of a widget, ranges written out. High Definition Audio 1.0a, 7.1.2 and 7.3.3.3
@(private)
connections :: proc "contextless" (send: Send, codec: rawptr, node: u8, into: ^[LINKS_MOST]u8) -> (count: int) {
	length := parameter(send, codec, node, LIST_LENGTH)
	long := length & 0x80 != 0
	per, width := 2 if long else 4, uint(16 if long else 8)
	range_bit := u32(1) << (width - 1)
	word, previous: u32
	for i in 0 ..< int(length & 0x7F) {
		if i % per == 0 {
			word = send(codec, node, CONNECTION_ENTRIES | u32(i))
		}
		entry := (word >> (uint(i % per) * width)) & (range_bit << 1 - 1)
		value := entry &~ range_bit
		first := previous + 1 if entry & range_bit != 0 && previous != 0 else value
		for v := first; v <= value && count < len(into); v += 1 {
			into[count] = u8(v) if v < NODES else 0 // it keeps its place; 0 is no widget
			count += 1
		}
		previous = value
	}
	return
}

// Looks for the shortest way from the pin through selectors and mixers to an analog converter.
// Every node is visited once, so loops end.
@(private)
path_find :: proc "contextless" (send: Send, codec: rawptr, first, end: int, pin: u8, route: ^Route) -> bool {
	queue, parent, pick: [NODES]u8
	queue[0] = pin
	head, tail := 0, 1
	for head < tail {
		node := queue[head]
		head += 1
		list: [LINKS_MOST]u8
		for input, index in list[:connections(send, codec, node, &list)] {
			if int(input) < first || int(input) >= end || input == pin || input == 0 || parent[input] != 0 {
				continue
			}
			parent[input], pick[input] = node, u8(index)
			caps := parameter(send, codec, input, WIDGET_CAPS)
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
				route.count = count
				for at, i := input, count - 1; i >= 0; i -= 1 {
					route.nodes[i] = at
					if i > 0 {
						route.picks[i - 1] = pick[at]
					}
					at = parent[at]
				}
				return true
			}
		}
	}
	return false
}

// Puts into `best` the most wanted route of the codec, if it beats the one there. Speakers come
// before line out and headphones, then the order the pins' defaults give. Drivers 9.2
// High Definition Audio 1.0a, 7.3.3.31 (the default) and 7.3.4.9 (pin capabilities)
@(private)
route_find :: proc "contextless" (send: Send, codec: rawptr, best: ^Route) -> (found: bool) {
	group, groups_end := children(send, codec, 0)
	for ; group < groups_end; group += 1 {
		if parameter(send, codec, u8(group), GROUP_TYPE) & 0xFF != 0x01 { // audio. 7.3.4.4
			continue
		}
		first, end := children(send, codec, u8(group))
		for node in first ..< end {
			caps := parameter(send, codec, u8(node), WIDGET_CAPS)
			if widget_type(caps) != .Pin || caps & WIDGET_DIGITAL != 0 ||
			   parameter(send, codec, u8(node), PIN_CAPS) & (1 << 4) == 0 { // cannot output
				continue
			}
			config := send(codec, u8(node), CONFIG_DEFAULT)
			rank: u32
			switch (config >> 20) & 0xF { // the default device
			case 1: rank = 3 // speaker
			case 0: rank = 2 // line out
			case 2: rank = 1 // headphones
			}
			if rank == 0 || config >> 30 == 1 { // nothing is connected
				continue
			}
			// The lowest association, and in it the lowest sequence, is the front pair.
			key := rank << 8 | (0xFF - config & 0xFF)
			route: Route
			if key > best.key && path_find(send, codec, first, end, u8(node), &route) {
				route.key, route.group = key, u8(group)
				best^ = route
				found = true
			}
		}
	}
	return
}

// Unmutes one amplifier with as much of `quarters` of a decibel below 0 dB as it has, and
// returns the rest. High Definition Audio 1.0a, 7.3.3.7 and 7.3.4.10
@(private)
amplifier_set :: proc "contextless" (send: Send, codec: rawptr, group, node: u8, caps, id, payload: u32, quarters: int) -> int {
	amp := parameter(send, codec, node if caps & WIDGET_AMP_OVERRIDE != 0 else group, id)
	zero := int(amp & 0x7F) // the step that means 0 dB
	step := int((amp >> 16) & 0x7F) + 1 // in quarters of a decibel
	down := min(quarters / step, zero)
	send(codec, node, AMPLIFIER | payload | 0x3000 | u32(zero - down)) // left and right, not muted
	return quarters - down * step
}

// Powers, selects and unmutes everything on the route and binds its converter to the stream.
// High Definition Audio 1.0a, 7.3.3 and 4.5.3
@(private)
route_apply :: proc "contextless" (send: Send, codec: rawptr, route: ^Route, stream: u32) {
	send(codec, route.group, POWER_STATE) // D0
	quarters := ATTENUATION
	// From the converter towards the pin, so that the attenuation is as early as it can be.
	for i := route.count - 1; i >= 0; i -= 1 {
		node := route.nodes[i]
		caps := parameter(send, codec, node, WIDGET_CAPS)
		type := widget_type(caps)
		if caps & WIDGET_POWER != 0 {
			send(codec, node, POWER_STATE)
		}
		if i < route.count - 1 {
			if type == .Mixer { // all its inputs are summed, each through an amplifier
				if caps & WIDGET_IN_AMP != 0 && route.picks[i] < 16 {
					amplifier_set(send, codec, route.group, node, caps, INPUT_AMP_CAPS, 0x4000 | u32(route.picks[i]) << 8, 0)
				}
			} else {
				list: [LINKS_MOST]u8
				if connections(send, codec, node, &list) > 1 {
					send(codec, node, CONNECTION_SELECT | u32(route.picks[i]))
				}
			}
		}
		if caps & WIDGET_OUT_AMP != 0 {
			quarters = amplifier_set(send, codec, route.group, node, caps, OUTPUT_AMP_CAPS, 0x8000, quarters)
		}
	}
	send(codec, route.nodes[route.count - 1], CONVERTER_FORMAT | FORMAT_48K_16_STEREO)
	send(codec, route.nodes[route.count - 1], STREAM_CHANNEL | stream << 4)

	pin := route.nodes[0]
	pin_caps := parameter(send, codec, pin, PIN_CAPS)
	headphones := (send(codec, pin, CONFIG_DEFAULT) >> 20) & 0xF == 2 && pin_caps & (1 << 3) != 0
	send(codec, pin, PIN_CONTROL | 1 << 6 | (1 << 7 if headphones else 0)) // out, 7.3.3.13
	if pin_caps & (1 << 16) != 0 { // an external amplifier, 7.3.3.16
		send(codec, pin, EAPD_ENABLE | 1 << 1)
	}
}
