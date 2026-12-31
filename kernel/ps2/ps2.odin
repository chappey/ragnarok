/*
The PS/2 keyboard and pointing device, as built into laptops, behind an 8042 controller. Drivers 15

Follows the IBM PS/2 Hardware Interface Technical Reference, Common Interfaces, October 1990: the chapters on the
keyboard and auxiliary device controller, and on keyboards.
https://www.mirrorservice.org/sites/www.bitsavers.org/pdf/ibm/pc/ps2/84F9735_PS2_Hardware_Interface_Technical_Reference_Common_Interfaces_Oct90.pdf
For the pointing device: https://users.utcluj.ro/~baruch/sie/labor/PS2/PS-2_Mouse_Interface.htm
Not supported: keyboard LEDs, passwords, and touchpad features beyond a mouse.
*/
// [doc:drivers#15]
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
OUTPUT_FULL :: u8(1) << 0 // a byte to read
@(private)
INPUT_FULL  :: u8(1) << 1 // it has not read the last byte
@(private)
FROM_SECOND :: u8(1) << 5 // the byte to read is from the pointing device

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
TRANSLATE        :: u8(1) << 6 // scan codes to set 1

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
BYTES_MOST  :: 64 // our choice: more at once means that nothing is behind the port
@(private)
PACKET_US   :: u64(100_000) // our choice: a longer gap starts a new packet

@(private)
g_arrived:  thread.Event
@(private)
g_keyboard: Keyboard
@(private)
g_mouse:    Mouse

// Runs in its own thread, as absent or slow devices take a while to time out.
init :: proc "contextless" () {
	if !acpi.g_has_8042 || arch.inb(COMMAND) == 0xFF { // a floating bus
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

// Each device is configured with the other one disabled, so that its data is not mistaken for a response.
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
	g_keyboard.set_2 = config & TRANSLATE == 0 // a type 2 controller cannot translate. Page 10

	command(FIRST_ENABLE) or_return
	first := device_command(SET_DEFAULTS, false) && device_command(ENABLE, false)
	command(FIRST_DISABLE) or_return

	command(SECOND_ENABLE) or_return
	second := device_command(SET_DEFAULTS, true)
	if second {
		// After these three rates a mouse with a wheel changes its ID to 3 and sends 4-byte packets.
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

// Sends a byte to a device and waits for its acknowledgement.
@(private)
device_command :: proc "contextless" (byte: u8, second: bool) -> bool {
	if second {
		command(WRITE_TO_SECOND) or_return
	}
	data_write(byte) or_return
	for _ in 0 ..< 4 { // skips data that was already in transit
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
	scrolls:   bool, // the middle button is held to scroll, so its release is not a click
	way:       [2]int, // movement since the button went down, or not yet turned into lines; right and up
}

@(private)
MIDDLE       :: u8(1) << 2
@(private)
SCROLL_BEGIN :: 6 // our choice, as is the next: a click moves it less
@(private)
SCROLL_LINE  :: 12 // movement per line

// "Movement Data Packet", and "Mouse Extensions" for the fourth byte
@(private)
mouse_decode :: proc "contextless" (m: ^Mouse, byte: u8, now: u64) {
	if now - m.last_us > PACKET_US {
		m.count = 0
	}
	m.last_us = now
	if m.count == 0 && byte & 0x08 == 0 { // always set in the first byte, so this one is not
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
	if p[0] & 0xC0 != 0 { // overflow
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

// Moving with the middle button held scrolls, as a pointing stick has no wheel. So a click is only known, and
// reported, on release.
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
