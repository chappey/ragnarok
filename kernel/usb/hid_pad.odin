#+private
package usb

// Game pads. HID numbers the buttons and axes of a pad but does not say where they are. This file maps them to the
// common layout of kernel:input. Pads that are not HID devices are not supported. [doc:drivers#7] (7.5)

import "kernel:input"

STICK_STEPS :: 64 // our choice: steps to each side, coarse enough to hide jitter
STICK_UNIT  :: 511 // units of input.Stick per step

VENDOR_SONY   :: 0x054C
VENDOR_8BITDO :: 0x2DC8

// The state of a pad in one report, numbered as in HID. Axes range from -STICK_STEPS to STICK_STEPS.
Pad_Values :: struct {
	buttons: u32, // button 1 in the lowest bit
	axes:    [Axis]i8,
	ways:    bit_set[input.Pad_Button; u32], // directions of the hat switch
	valid:   bool,
}

Axis :: enum u8 { // [spec:hid-usage-1.7#p39] (4.2), in their order, and [spec:hid-usage-1.7#p63] (5.3)
	X, Y, Z, Rx, Ry, Rz,
	Accelerator, Brake,
}

// Which axes are the sticks and triggers of a pad
Pad_Kind :: struct {
	right:    [2]Axis,
	triggers: [2]Axis,
	buttons:  u16, // the highest button number
}

Pad_State :: struct {
	buttons: bit_set[input.Pad_Button; u32],
	sticks:  [2][2]i16,
}

// Buttons by number. No standard defines the order; these are the orders that pads use.
@(private="file", rodata)
BUTTONS_PLAIN := [?]input.Pad_Button {
	.South, .East, .West, .North, .Shoulder_Left, .Shoulder_Right, .Select, .Start, .Stick_Left, .Stick_Right, .Home,
}
@(private="file", rodata)
BUTTONS_SPACED := [?]input.Pad_Button { // numbered for six buttons on the right, as on wireless Xbox pads
	.South, .East, .None, .West, .North, .None, .Shoulder_Left, .Shoulder_Right, .Trigger_Left, .Trigger_Right,
	.Select, .Start, .Home, .Stick_Left, .Stick_Right,
}
@(private="file", rodata)
BUTTONS_LETTERS := [?]input.Pad_Button { // the same letters in the Nintendo positions: A is on the right
	.East, .South, .None, .North, .West, .None, .Shoulder_Left, .Shoulder_Right, .Trigger_Left, .Trigger_Right,
	.Select, .Start, .Home, .Stick_Left, .Stick_Right,
}
@(private="file", rodata)
BUTTONS_SONY := [?]input.Pad_Button {
	.West, .South, .East, .North, .Shoulder_Left, .Shoulder_Right, .Trigger_Left, .Trigger_Right,
	.Select, .Start, .Stick_Left, .Stick_Right, .Home,
}

// Finds the right stick. The left one is always X and Y, but the other two pairs vary. The triggers often have a
// different number of bits than the sticks. If all are equal, the right stick is Z and Rz.
pad_kind :: proc "contextless" (layout: ^Layout) -> (kind: Pad_Kind) {
	bits: [Axis]u8
	for field in layout.fields[:layout.field_count] {
		if !field.pad {
			continue
		}
		if field.page == PAGE_BUTTON {
			kind.buttons = max(kind.buttons, field.last)
			continue
		}
		for axis in Axis {
			if page, usage := axis_usage(axis); page == field.page && usage >= field.first && usage <= field.last {
				bits[axis] = field.size
			}
		}
	}
	if bits == {} && kind.buttons == 0 {
		return // no pad
	}
	has_z := bits[.Z] != 0 && bits[.Rz] != 0
	has_r := bits[.Rx] != 0 && bits[.Ry] != 0
	if has_z && !(has_r && bits[.Z] != bits[.X] && bits[.Rx] == bits[.X]) {
		kind.right, kind.triggers = {.Z, .Rz}, {.Rx, .Ry}
	} else {
		kind.right, kind.triggers = {.Rx, .Ry}, {.Z, .Rz}
	}
	if bits[.Accelerator] != 0 && bits[.Brake] != 0 {
		kind.triggers = {.Brake, .Accelerator}
	} else if bits[kind.triggers.x] == 0 || bits[kind.triggers.y] == 0 {
		kind.triggers = {} // no triggers, as X is the left stick
	}
	return
}

axis_usage :: proc "contextless" (axis: Axis) -> (page, usage: u16) {
	#partial switch axis {
	case .Accelerator: return PAGE_SIMULATION, USAGE_ACCELERATOR
	case .Brake:       return PAGE_SIMULATION, USAGE_BRAKE
	}
	return PAGE_DESKTOP, USAGE_X + u16(axis)
}

// Adds one element of a report to the state of a pad.
pad_value :: proc "contextless" (pad: ^Pad_Values, field: ^Field, usage, value: i64) {
	pad.valid = true
	if field.page == PAGE_BUTTON {
		if usage >= 1 && usage <= 32 && (value != 0 || field.array) {
			pad.buttons |= 1 << uint(usage - 1)
		}
		return
	}
	span := field.high - field.low
	if span <= 0 {
		return
	}
	if field.page == PAGE_DESKTOP && usage == i64(USAGE_HAT) {
		if value < field.low || value > field.high { // a null value: not pressed. [spec:hid-1.11#p39] (6.2.2.5)
			return
		}
		// Directions are numbered clockwise from the top. [spec:hid-usage-1.7#p39] (4.2)
		way := (value - field.low) * 8 / (span + 1)
		if way == 7 || way <= 1 { pad.ways += {.Pad_Up} }
		if way >= 1 && way <= 3 { pad.ways += {.Pad_Right} }
		if way >= 3 && way <= 5 { pad.ways += {.Pad_Down} }
		if way >= 5 { pad.ways += {.Pad_Left} }
		return
	}
	for axis in Axis {
		if page, wanted := axis_usage(axis); page == field.page && i64(wanted) == usage {
			at := clamp(value, field.low, field.high) - field.low
			pad.axes[axis] = i8((at * 2 * STICK_STEPS + span / 2) / span - STICK_STEPS)
		}
	}
}

pad_state :: proc "contextless" (pad: Pad_Values, kind: Pad_Kind, vendor: u16) -> (state: Pad_State) {
	names := BUTTONS_PLAIN[:]
	switch {
	case vendor == VENDOR_SONY:                         names = BUTTONS_SONY[:]
	case vendor == VENDOR_8BITDO && kind.buttons >= 15: names = BUTTONS_LETTERS[:]
	case kind.buttons >= 15:                            names = BUTTONS_SPACED[:]
	}
	state.buttons = pad.ways
	for name, i in names {
		if pad.buttons & (1 << uint(i)) != 0 {
			state.buttons += {name}
		}
	}
	if kind.triggers != {} { // they rest at the minimum, and count as pressed from a quarter of the range
		PULLED :: -STICK_STEPS + STICK_STEPS / 2
		if pad.axes[kind.triggers.x] > PULLED { state.buttons += {.Trigger_Left} }
		if pad.axes[kind.triggers.y] > PULLED { state.buttons += {.Trigger_Right} }
	}
	state.buttons -= {.None}
	state.sticks[0] = {i16(pad.axes[.X]), i16(pad.axes[.Y])} * STICK_UNIT
	state.sticks[1] = {i16(pad.axes[kind.right.x]), i16(pad.axes[kind.right.y])} * STICK_UNIT
	return
}

// Pushes the changes as input events.
pad_report :: proc "contextless" (before: ^Pad_State, now: Pad_State) {
	for button in input.Pad_Button {
		if (button in now.buttons) != (button in before.buttons) {
			input.push(input.Pad{button = button, down = button in now.buttons})
		}
	}
	for stick, i in now.sticks {
		if stick != before.sticks[i] {
			input.push(input.Stick{number = u8(i), x = stick.x, y = stick.y})
		}
	}
	before^ = now
}
