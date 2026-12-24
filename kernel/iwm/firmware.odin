// The firmware's file: a header, and then numbered values, among them the parts of two programs for the card.
// The file is somebody else's memory: every number is read once and checked. spec.odin says where its layout is from.
package iwm

import "base:intrinsics"

FIRMWARE_BYTES_MOST :: 4 << 20 // our choice; there are 2.4 MiB
FIRMWARE_MAGIC      :: 0x0A4C_5749
FIRMWARE_REVISION   :: 36
FIRMWARE_HEAD       :: 4 + 4 + 64 + 4 + 4 + 8

Firmware_Error :: enum u8 {
	None,
	Not_Firmware, // or cut off
	Another_Kind, // its commands have other forms than those here
	Too_Large,
}

Program :: enum u8 {
	Init, // calibrates the radio
	Regular,
}

PARTS_MOST :: 16

Part :: struct {
	target:   u32, // in the card's memory
	at, size: u32, // in the file
}

Parts :: struct {
	count: int,
	parts: [PARTS_MOST]Part,
	first: int, // how many are for the first of its two processors. Then comes a mark
	second: int, // where those of the second end, with another mark
	calibrations: [2]u32,
}

Firmware :: struct {
	programs:     [Program]Parts,
	kind:         u32, // of the radio
	paging_bytes: u32,
}

@(private)
VALUE_FLAGS        :: 18
@(private)
VALUE_REGULAR      :: 19
@(private)
VALUE_INIT         :: 20
@(private)
VALUE_CALIBRATIONS :: 22
@(private)
VALUE_KIND         :: 23
@(private)
VALUE_FORMS        :: 29
@(private)
VALUE_ABILITIES    :: 30
@(private)
VALUE_CHANNELS     :: 31
@(private)
VALUE_PAGING       :: 32

@(private)
MARK_SECOND :: 0xFFFF_CCCC
@(private)
MARK_PAGING :: 0xAAAA_BBBB

// Every command has several forms, and these bits say which ones the firmware takes. The files of both cards agree in
// all but one bit each, about things that are not used here.
@(private)
FORMS_0     :: 0xDD9A_FFFB
@(private)
FORMS_0_ANY :: 1 << 16
@(private)
FORMS_1     :: 0x1CF
@(private)
ABILITIES_0 :: 0x9DDF_133F
@(private)
ABILITIES_0_ANY :: 1 << 25
@(private)
ABILITIES_1 :: 0x206

firmware_read :: proc "contextless" (file: []u8) -> (f: Firmware, error: Firmware_Error) {
	if len(file) > FIRMWARE_BYTES_MOST {
		return f, .Too_Large
	}
	if len(file) < FIRMWARE_HEAD || word(file, 0) != 0 || word(file, 4) != FIRMWARE_MAGIC {
		return f, .Not_Firmware
	}
	if word(file, 72) & 0xFF != FIRMWARE_REVISION {
		return f, .Another_Kind
	}
	forms, abilities: [2]u32
	channels: u32
	for at := FIRMWARE_HEAD; len(file) - at >= 8; {
		type, size := word(file, at), word(file, at + 4)
		at += 8
		if u64(size) > u64(len(file) - at) {
			return f, .Not_Firmware
		}
		switch type {
		case VALUE_REGULAR, VALUE_INIT:
			p := &f.programs[.Regular if type == VALUE_REGULAR else .Init]
			if size < 4 {
				return f, .Not_Firmware
			}
			if p.count == PARTS_MOST {
				return f, .Too_Large
			}
			p.parts[p.count] = {word(file, at), u32(at) + 4, size - 4}
			p.count += 1
		case VALUE_KIND, VALUE_CHANNELS, VALUE_PAGING:
			if size < 4 {
				return f, .Not_Firmware
			}
			value := word(file, at)
			switch type {
			case VALUE_KIND:     f.kind = value
			case VALUE_CHANNELS: channels = value
			case VALUE_PAGING:   f.paging_bytes = value
			}
		case VALUE_CALIBRATIONS:
			if size < 12 {
				return f, .Not_Firmware
			}
			switch word(file, at) {
			case 0: f.programs[.Regular].calibrations = {word(file, at + 4), word(file, at + 8)}
			case 1: f.programs[.Init].calibrations = {word(file, at + 4), word(file, at + 8)}
			}
		case VALUE_FORMS, VALUE_ABILITIES:
			if size < 8 {
				return f, .Not_Firmware
			}
			set := word(file, at)
			value := word(file, at + 4)
			if set < 2 {
				if type == VALUE_FORMS {
					forms[set] = value
				} else {
					abilities[set] = value
				}
			}
		}
		at += int(min((size + 3) &~ 3, u32(len(file) - at)))
	}
	if forms != {FORMS_0, FORMS_1} && forms != {FORMS_0 | FORMS_0_ANY, FORMS_1} ||
	   abilities != {ABILITIES_0, ABILITIES_1} && abilities != {ABILITIES_0 | ABILITIES_0_ANY, ABILITIES_1} ||
	   channels != CHANNELS_MOST || f.kind >> 16 & 0xF != ANTENNAS_BOTH || f.kind >> 20 & 0xF != ANTENNAS_BOTH {
		return f, .Another_Kind
	}
	if f.paging_bytes == 0 || f.paging_bytes % PAGE != 0 {
		return f, .Another_Kind
	}
	if f.paging_bytes > PAGING_BLOCKS * PAGING_BLOCK_BYTES {
		return f, .Too_Large
	}
	for &p in f.programs {
		if !parts_sort_out(&p, f.paging_bytes) {
			return f, .Not_Firmware
		}
	}
	return f, .None
}

// Finds the two marks. After the second come what proves the paged part, and that part itself.
@(private)
parts_sort_out :: proc "contextless" (p: ^Parts, paging_bytes: u32) -> bool {
	p.first, p.second = -1, -1
	for part, i in p.parts[:p.count] {
		switch part.target {
		case MARK_SECOND:
			if p.first >= 0 {
				return false
			}
			p.first = i
		case MARK_PAGING:
			if p.first < 0 || p.second >= 0 {
				return false
			}
			p.second = i
		}
	}
	return p.first > 0 && p.second > p.first && p.count == p.second + 3 &&
	       p.parts[p.second + 1].size <= PAGE && p.parts[p.second + 2].size >= paging_bytes
}

@(private)
word :: proc "contextless" (file: []u8, at: int) -> u32 {
	bytes: [4]u8
	for &b, i in bytes {
		b = intrinsics.volatile_load(&file[at + i])
	}
	return transmute(u32)bytes
}
