// Parses the firmware file: a header and then type-length-value records, with the sections of two firmware images.
// Another program can change the file at any time, so every number is read once and checked. For the source of the format
// see spec.odin.
package iwm

import "base:intrinsics"

FIRMWARE_BYTES_MOST :: 4 << 20 // our choice: the files have 2.4 MiB
FIRMWARE_MAGIC      :: 0x0A4C_5749
FIRMWARE_REVISION   :: 36
FIRMWARE_HEAD       :: 4 + 4 + 64 + 4 + 4 + 8

Firmware_Error :: enum u8 {
	None,
	Invalid, // or truncated
	Unsupported, // a revision, or versions of commands, that this driver does not support
	Too_Large,
}

Program :: enum u8 {
	Init, // calibrates the radio
	Regular,
}

SECTIONS_MOST :: 16

Section :: struct {
	target:   u32, // address in the memory of the card
	at, size: u32, // position in the file
}

Sections :: struct {
	count: int,
	sections: [SECTIONS_MOST]Section,
	first: int, // index of the separator after the sections of the first processor
	second: int, // index of the separator after those of the second processor
	calibrations: [2]u32,
}

Firmware :: struct {
	programs:     [Program]Sections,
	kind:         u32, // PHY configuration
	paging_bytes: u32,
}

@(private)
TLV_FLAGS        :: 18
@(private)
TLV_REGULAR      :: 19
@(private)
TLV_INIT         :: 20
@(private)
TLV_CALIBRATIONS :: 22
@(private)
TLV_PHY_CONFIG         :: 23
@(private)
TLV_API        :: 29
@(private)
TLV_CAPABILITIES    :: 30
@(private)
TLV_CHANNELS     :: 31
@(private)
TLV_PAGING       :: 32

@(private)
SEPARATOR_CPU2 :: 0xFFFF_CCCC
@(private)
SEPARATOR_PAGING :: 0xAAAA_BBBB

// These bits say which versions of the commands the firmware supports. The files for the two cards differ in one bit of
// each set, for features that this driver does not use.
@(private)
API_0     :: 0xDD9A_FFFB
@(private)
API_0_IGNORED :: 1 << 16
@(private)
API_1     :: 0x1CF
@(private)
CAPABILITIES_0 :: 0x9DDF_133F
@(private)
CAPABILITIES_0_IGNORED :: 1 << 25
@(private)
CAPABILITIES_1 :: 0x206

firmware_parse :: proc "contextless" (file: []u8) -> (f: Firmware, error: Firmware_Error) {
	if len(file) > FIRMWARE_BYTES_MOST {
		return f, .Too_Large
	}
	if len(file) < FIRMWARE_HEAD || word(file, 0) != 0 || word(file, 4) != FIRMWARE_MAGIC {
		return f, .Invalid
	}
	if word(file, 72) & 0xFF != FIRMWARE_REVISION {
		return f, .Unsupported
	}
	api, capabilities: [2]u32
	channels: u32
	for at := FIRMWARE_HEAD; len(file) - at >= 8; {
		type, size := word(file, at), word(file, at + 4)
		at += 8
		if u64(size) > u64(len(file) - at) {
			return f, .Invalid
		}
		switch type {
		case TLV_REGULAR, TLV_INIT:
			p := &f.programs[.Regular if type == TLV_REGULAR else .Init]
			if size < 4 {
				return f, .Invalid
			}
			if p.count == SECTIONS_MOST {
				return f, .Too_Large
			}
			p.sections[p.count] = {word(file, at), u32(at) + 4, size - 4}
			p.count += 1
		case TLV_PHY_CONFIG, TLV_CHANNELS, TLV_PAGING:
			if size < 4 {
				return f, .Invalid
			}
			value := word(file, at)
			switch type {
			case TLV_PHY_CONFIG:     f.kind = value
			case TLV_CHANNELS: channels = value
			case TLV_PAGING:   f.paging_bytes = value
			}
		case TLV_CALIBRATIONS:
			if size < 12 {
				return f, .Invalid
			}
			switch word(file, at) {
			case 0: f.programs[.Regular].calibrations = {word(file, at + 4), word(file, at + 8)}
			case 1: f.programs[.Init].calibrations = {word(file, at + 4), word(file, at + 8)}
			}
		case TLV_API, TLV_CAPABILITIES:
			if size < 8 {
				return f, .Invalid
			}
			set := word(file, at)
			value := word(file, at + 4)
			if set < 2 {
				if type == TLV_API {
					api[set] = value
				} else {
					capabilities[set] = value
				}
			}
		}
		at += int(min((size + 3) &~ 3, u32(len(file) - at)))
	}
	if api != {API_0, API_1} && api != {API_0 | API_0_IGNORED, API_1} ||
	   capabilities != {CAPABILITIES_0, CAPABILITIES_1} && capabilities != {CAPABILITIES_0 | CAPABILITIES_0_IGNORED, CAPABILITIES_1} ||
	   channels != CHANNELS_MOST || f.kind >> 16 & 0xF != ANTENNAS_BOTH || f.kind >> 20 & 0xF != ANTENNAS_BOTH {
		return f, .Unsupported
	}
	if f.paging_bytes == 0 || f.paging_bytes % PAGE != 0 {
		return f, .Unsupported
	}
	if f.paging_bytes > PAGING_BLOCKS * PAGING_BLOCK_BYTES {
		return f, .Too_Large
	}
	for &p in f.programs {
		if !parts_split(&p, f.paging_bytes) {
			return f, .Invalid
		}
	}
	return f, .None
}

// Finds the two separators. After the second one come the signature of the paged part, and the paged part.
@(private)
parts_split :: proc "contextless" (p: ^Sections, paging_bytes: u32) -> bool {
	p.first, p.second = -1, -1
	for part, i in p.sections[:p.count] {
		switch part.target {
		case SEPARATOR_CPU2:
			if p.first >= 0 {
				return false
			}
			p.first = i
		case SEPARATOR_PAGING:
			if p.first < 0 || p.second >= 0 {
				return false
			}
			p.second = i
		}
	}
	return p.first > 0 && p.second > p.first && p.count == p.second + 3 &&
	       p.sections[p.second + 1].size <= PAGE && p.sections[p.second + 2].size >= paging_bytes
}

@(private)
word :: proc "contextless" (file: []u8, at: int) -> u32 {
	bytes: [4]u8
	for &b, i in bytes {
		b = intrinsics.volatile_load(&file[at + i])
	}
	return transmute(u32)bytes
}
