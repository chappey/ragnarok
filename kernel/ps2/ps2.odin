/*
The keyboard and the pointing device of a laptop, behind the controller that the PC has had since the PS/2. What they
do goes to `input`, as from USB. Drivers 15

Follows the IBM PS/2 Hardware Interface Technical Reference, Common Interfaces, October 1990: the chapters on the
keyboard and auxiliary device controller, and on keyboards.
https://www.mirrorservice.org/sites/www.bitsavers.org/pdf/ibm/pc/ps2/84F9735_PS2_Hardware_Interface_Technical_Reference_Common_Interfaces_Oct90.pdf
For the pointing device: https://users.utcluj.ro/~baruch/sie/labor/PS2/PS-2_Mouse_Interface.htm
Not done: the lights of the keyboard, passwords, and what touchpads can do beyond being a mouse.
*/
package ps2

import "kernel:acpi"
import "kernel:arch"
import "kernel:input"
import "kernel:interrupt"
import "kernel:log"
import "kernel:thread"

@(private)
DATA    :: u16(0x60)
@(private)
COMMAND :: u16(0x64) // read: the status

// The status. Page 6
@(private)
OUTPUT_FULL :: u8(1) << 0 // there is something for us
@(private)
INPUT_FULL  :: u8(1) << 1 // it has not read what we wrote
@(private)
FROM_SECOND :: u8(1) << 5 // what is there is from the pointing device

// Commands to the controller. Pages 9 to 13
@(private)
READ_CONFIG     :: u8(0x20)
@(private)
WRITE_CONFIG    :: u8(0x60)
@(private)
SECOND_DISABLE  :: u8(0xA7)
@(private)
SECOND_ENABLE   :: u8(0xA8)
@(private)
FIRST_DISABLE   :: u8(0xAD)
@(private)
FIRST_ENABLE    :: u8(0xAE)
@(private)
WRITE_TO_SECOND :: u8(0xD4)

// Its command byte. Page 10
@(private)
FIRST_INTERRUPT  :: u8(1) << 0
@(private)
SECOND_INTERRUPT :: u8(1) << 1
@(private)
FIRST_OFF        :: u8(1) << 4
@(private)
SECOND_OFF       :: u8(1) << 5
@(private)
TRANSLATE        :: u8(1) << 6 // what the keyboard sends, to scan code set 1

// Commands to the devices
@(private)
SET_RATE     :: u8(0xF3)
@(private)
READ_ID      :: u8(0xF2)
@(private)
ENABLE       :: u8(0xF4)
@(private)
SET_DEFAULTS :: u8(0xF6)
@(private)
ACKNOWLEDGED :: u8(0xFA)

@(private)
WAIT_MS     :: 50 // our choice, for one byte; a device has 25 ms to respond
@(private)
BYTES_MOST  :: 64 // our choice: more in one go is no device, but a port that nothing is behind
@(private)
PACKET_US   :: u64(100_000) // our choice: what comes later is not of the same packet

@(private)
g_arrived:  thread.Event
@(private)
g_keyboard: Keyboard
@(private)
g_mouse:    Mouse

// Does not wait for the devices, which can take a while, or not be there.
init :: proc "contextless" () {
	if !acpi.g_has_8042 || arch.inb(COMMAND) == 0xFF { // nothing drives the bus
		return
	}
	thread.start("ps2", run)
}

@(private)
run :: proc "contextless" () -> ! {
	if !controller_start() {
		log.line("WARN", "PS/2: the controller does not respond")
		for {
			thread.wait(&g_arrived)
		}
	}
	for {
		for _ in 0 ..< BYTES_MOST {
			status := arch.inb(COMMAND)
			if status & OUTPUT_FULL == 0 {
				break
			}
			byte := arch.inb(DATA)
			if status & FROM_SECOND != 0 {
				mouse_decode(&g_mouse, byte, arch.tsc_us())
			} else {
				keyboard_decode(&g_keyboard, byte)
			}
		}
		thread.wait(&g_arrived)
	}
}

// Both are off while we talk to one of them, so that what the other one sends is not taken for a response.
@(private)
controller_start :: proc "contextless" () -> bool {
	command(FIRST_DISABLE) or_return
	command(SECOND_DISABLE) or_return
	for _ in 0 ..< BYTES_MOST {
		if arch.inb(COMMAND) & OUTPUT_FULL == 0 {
			break
		}
		arch.inb(DATA)
	}
	config := config_read() or_return
	config = config &~ (FIRST_INTERRUPT | SECOND_INTERRUPT) | TRANSLATE | FIRST_OFF | SECOND_OFF
	config_write(config) or_return
	config = config_read() or_return
	g_keyboard.set_2 = config & TRANSLATE == 0 // a controller of type 2 cannot. Page 10

	command(FIRST_ENABLE) or_return
	first := device_command(SET_DEFAULTS, false) && device_command(ENABLE, false)
	command(FIRST_DISABLE) or_return

	command(SECOND_ENABLE) or_return
	second := device_command(SET_DEFAULTS, true)
	if second {
		// One with a wheel says so after these three rates, and then sends four bytes instead of three.
		for rate in ([3]u8{200, 100, 80}) {
			if device_command(SET_RATE, true) {
				device_command(rate, true)
			}
		}
		if device_command(READ_ID, true) {
			id, _ := data_read()
			g_mouse.has_wheel = id == 3
		}
		device_command(SET_RATE, true)
		device_command(100, true)
		second = device_command(ENABLE, true)
	}

	config = config &~ (FIRST_OFF | SECOND_OFF)
	vector := thread.vector_alloc("PS/2", &g_arrived)
	if interrupt.line_route(1, vector) {
		config |= FIRST_INTERRUPT
	}
	if !second {
		config |= SECOND_OFF
	} else if interrupt.line_route(12, vector) {
		config |= SECOND_INTERRUPT
	}
	config_write(config) or_return
	log.line("INFO", "PS/2: keyboard ", "yes" if first else "no", ", pointing device ", ("with a wheel" if g_mouse.has_wheel else "yes") if second else "no")
	return true
}

@(private)
config_read :: proc "contextless" () -> (config: u8, ok: bool) {
	command(READ_CONFIG) or_return
	return data_read()
}

@(private)
config_write :: proc "contextless" (config: u8) -> bool {
	return command(WRITE_CONFIG) && data_write(config)
}

@(private)
command :: proc "contextless" (code: u8) -> bool {
	status_wait(INPUT_FULL, 0) or_return
	arch.outb(COMMAND, code)
	return true
}

@(private)
data_write :: proc "contextless" (byte: u8) -> bool {
	status_wait(INPUT_FULL, 0) or_return
	arch.outb(DATA, byte)
	return true
}

@(private)
data_read :: proc "contextless" () -> (byte: u8, ok: bool) {
	status_wait(OUTPUT_FULL, OUTPUT_FULL) or_return
	return arch.inb(DATA), true
}

// Sends a byte to one of the devices, and waits until it says that it has it.
@(private)
device_command :: proc "contextless" (byte: u8, second: bool) -> bool {
	if second {
		command(WRITE_TO_SECOND) or_return
	}
	data_write(byte) or_return
	for _ in 0 ..< 4 { // something from before can still be on its way
		response := data_read() or_return
		if response == ACKNOWLEDGED {
			return true
		}
	}
	return false
}

@(private)
status_wait :: proc "contextless" (mask, want: u8) -> bool {
	end := arch.tsc_us() + WAIT_MS * 1000
	for {
		is_late := arch.tsc_us() >= end // before the read, as in log.mmio_wait32
		if arch.inb(COMMAND) & mask == want {
			return true
		}
		if is_late {
			return false
		}
		thread.sleep_ms(1)
	}
}

@(private)
Mouse :: struct {
	has_wheel: bool,
	packet:    [4]u8,
	count:     int,
	last_us:   u64, // when its last byte came
	buttons:   u8,
	scrolls:   bool, // the middle button is down, and is no click any more
	way:       [2]int, // since it went down, or that has not become a line yet; right and up
}

@(private)
MIDDLE       :: u8(1) << 2
@(private)
SCROLL_BEGIN :: 6 // our choice, as is the next: a hand that only clicks moves it less
@(private)
SCROLL_LINE  :: 12 // of its way for each line

// "Movement Data Packet", and "Mouse Extensions" for the fourth byte
@(private)
mouse_decode :: proc "contextless" (m: ^Mouse, byte: u8, now: u64) {
	if now - m.last_us > PACKET_US {
		m.count = 0
	}
	m.last_us = now
	if m.count == 0 && byte & 0x08 == 0 { // always set in the first one: we are in the middle of a packet
		return
	}
	m.packet[m.count] = byte
	m.count += 1
	if m.count < (4 if m.has_wheel else 3) {
		return
	}
	m.count = 0

	p := m.packet
	buttons := p[0] & 7 // left, right and middle, as USB numbers them too
	for i in u8(0) ..< 2 {
		if (buttons ~ m.buttons) & (1 << i) != 0 {
			input.push(input.Button{number = i + 1, down = buttons & (1 << i) != 0})
		}
	}
	x := i16(p[1]) - (256 if p[0] & 0x10 != 0 else 0)
	y := i16(p[2]) - (256 if p[0] & 0x20 != 0 else 0) // up
	if p[0] & 0xC0 != 0 { // it went further than it can say
		x, y = 0, 0
	}
	if (buttons | m.buttons) & MIDDLE != 0 {
		middle_button_update(m, buttons & MIDDLE != 0, {int(x), int(y)})
	} else if x != 0 || y != 0 {
		input.push(input.Motion{x = x, y = -y})
	}
	m.buttons = buttons
	if lines := i16(i8(p[3])); m.has_wheel && lines != 0 {
		input.push(input.Wheel{lines = -lines})
	}
}

// While the middle button is down moving scrolls, and the pointer stays where it is, as a stick between the keys has no
// wheel. So whether it is a click is only known when the button goes up.
@(private)
middle_button_update :: proc "contextless" (m: ^Mouse, down: bool, by: [2]int) {
	if m.buttons & MIDDLE == 0 {
		m.scrolls, m.way = false, {}
	}
	m.way += by
	if !m.scrolls && max(abs(m.way.x), abs(m.way.y)) > SCROLL_BEGIN {
		m.scrolls, m.way = true, {}
	}
	if m.scrolls {
		if lines := m.way.y / SCROLL_LINE; lines != 0 {
			m.way.y -= lines * SCROLL_LINE
			input.push(input.Wheel{lines = i16(lines)})
		}
	} else if !down {
		input.push(input.Button{number = 3, down = true})
		input.push(input.Button{number = 3, down = false})
	}
}
