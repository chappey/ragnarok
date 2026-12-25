#+vet !unused-procedures
package synth

import "lib:fmt"
import "lib:ini"

// What an instrument sounds like: a number for each of the parameters below, so programs can show, change and save all of them
// the same way. A voice reads them all the time, so a change is heard in a note that sounds already.

NAME_BYTES :: 32 // our choice

Patch :: struct {
	name:       [NAME_BYTES]u8,
	name_count: int,
	values:     [Param]i32,
}

Param :: enum u8 {
	Wave_A, Wave_B, Mix, Tune, Fine, Width, Bend,
	Attack, Decay, Sustain, Release,
	Filter, Cutoff, Resonance, Sweep, Follow,
	Tone_Attack, Tone_Decay, Tone_Sustain,
	Drop, Drop_Time, Vibrato, Vibrato_Rate, Glide, Solo,
	Octave, Volume, Pan, Chorus, Echo, Room,
}

Wave :: enum i32 {
	Sine,
	Triangle,
	Saw,
	Pulse,
	Noise,
}

Filter :: enum i32 {
	Off,
	Low, // what is below the cutoff passes
	Band,
	High,
}

Param_Info :: struct {
	key:       string, // in files
	label:     string,
	unit:      string,
	low, high: i32,
	start:     i32,
	curved:    bool, // a control should give small numbers more room
	names:     []string, // it is one of these, from 0 on
}

@(private="file", rodata)
g_wave_names := [?]string{"sine", "triangle", "saw", "pulse", "noise"}
@(private="file", rodata)
g_filter_names := [?]string{"off", "low", "band", "high"}
@(private="file", rodata)
g_solo_names := [?]string{"chords", "solo"}

param_info :: proc "contextless" (param: Param) -> (info: Param_Info) {
	switch param {
	case .Wave_A:       return {"wave_a", "Wave A", "", 0, 4, 2, false, g_wave_names[:]}
	case .Wave_B:       return {"wave_b", "Wave B", "", 0, 4, 2, false, g_wave_names[:]}
	case .Mix:          return {"mix", "Mix A : B", "%", 0, 100, 0, false, nil}
	case .Tune:         return {"tune", "Tune B", "st", -24, 24, 0, false, nil}
	case .Fine:         return {"fine", "Fine B", "ct", -100, 100, 0, false, nil}
	case .Width:        return {"width", "Pulse width", "%", 5, 50, 50, false, nil}
	case .Bend:         return {"bend", "B bends A", "%", 0, 100, 0, false, nil} // only heard if A is a sine
	case .Attack:       return {"attack", "Attack", "ms", 1, 4000, 2, true, nil}
	case .Decay:        return {"decay", "Decay", "ms", 5, 8000, 500, true, nil}
	case .Sustain:      return {"sustain", "Sustain", "%", 0, 100, 70, false, nil}
	case .Release:      return {"release", "Release", "ms", 5, 8000, 200, true, nil}
	case .Filter:       return {"filter", "Filter", "", 0, 3, 0, false, g_filter_names[:]}
	case .Cutoff:       return {"cutoff", "Cutoff", "Hz", 20, 18_000, 18_000, true, nil}
	case .Resonance:    return {"resonance", "Resonance", "%", 0, 100, 10, false, nil}
	case .Sweep:        return {"sweep", "Sweep", "%", -100, 100, 0, false, nil} // of the cutoff by the envelope below, 100: 6 octaves
	case .Follow:       return {"follow", "Follow key", "%", 0, 100, 0, false, nil}
	case .Tone_Attack:  return {"tone_attack", "Attack", "ms", 1, 4000, 1, true, nil}
	case .Tone_Decay:   return {"tone_decay", "Decay", "ms", 5, 8000, 300, true, nil}
	case .Tone_Sustain: return {"tone_sustain", "Sustain", "%", 0, 100, 100, false, nil}
	case .Drop:         return {"drop", "Drop", "st", -48, 48, 0, false, nil} // it begins so much higher
	case .Drop_Time:    return {"drop_time", "Drop time", "ms", 5, 2000, 60, true, nil}
	case .Vibrato:      return {"vibrato", "Vibrato", "ct", 0, 100, 0, false, nil}
	case .Vibrato_Rate: return {"vibrato_rate", "Speed", "dHz", 1, 120, 55, false, nil} // in tenths of a hertz
	case .Glide:        return {"glide", "Glide", "ms", 0, 1000, 0, true, nil}
	case .Solo:         return {"solo", "Voices", "", 0, 1, 0, false, g_solo_names[:]}
	case .Octave:       return {"octave", "Octave", "", -3, 3, 0, false, nil}
	case .Volume:       return {"volume", "Volume", "%", 0, 100, 70, false, nil}
	case .Pan:          return {"pan", "Pan", "%", -100, 100, 0, false, nil}
	case .Chorus:       return {"chorus", "Chorus", "%", 0, 100, 0, false, nil}
	case .Echo:         return {"echo", "Echo", "%", 0, 100, 0, false, nil}
	case .Room:         return {"room", "Room", "%", 0, 100, 0, false, nil}
	}
	return
}

// A plain saw
patch_default :: proc "contextless" () -> (p: Patch) {
	patch_name_set(&p, "New")
	for &value, param in p.values {
		value = param_info(param).start
	}
	return
}

patch_name :: proc "contextless" (p: ^Patch) -> string {
	return string(p.name[:clamp(p.name_count, 0, NAME_BYTES)])
}

// What does not fit is cut off between two characters.
patch_name_set :: proc "contextless" (p: ^Patch, name: string) {
	p.name_count = len(fmt.bprintf(p.name[:], "%s", name))
}

param_set :: proc "contextless" (p: ^Patch, param: Param, value: i32) {
	info := param_info(param)
	p.values[param] = clamp(value, info.low, info.high)
}

// "440 Hz", or the name of a wave
param_text :: proc "contextless" (p: ^Patch, param: Param, into: []u8) -> string {
	info, value := param_info(param), p.values[param]
	if value >= 0 && int(value) < len(info.names) {
		return info.names[value]
	}
	if param == .Vibrato_Rate {
		return fmt.bprintf(into, "%i.%i Hz", value / 10, value % 10)
	}
	return fmt.bprintf(into, "%i%s%s", value, "" if info.unit == "%" || info.unit == "" else " ", info.unit)
}

// Under the title `section`, all of it.
patch_write :: proc "contextless" (w: ^ini.Writer, section: string, p: ^Patch) -> ini.Error {
	if error := ini.put(w, section, "name", patch_name(p)); error != .None {
		return error
	}
	for value, param in p.values {
		info, text := param_info(param), [16]u8{}
		written := info.names[value] if value >= 0 && int(value) < len(info.names) else fmt.bprintf(text[:], "%i", value)
		if error := ini.put(w, section, info.key, written); error != .None {
			return error
		}
	}
	return .None
}

// Takes one line of a file. False if it is none of a patch. A number that is out of bounds becomes the nearest that is not.
patch_read :: proc "contextless" (p: ^Patch, key, value: string) -> bool {
	if key == "name" {
		patch_name_set(p, value)
		return true
	}
	for param in Param {
		info := param_info(param)
		if info.key != key {
			continue
		}
		for name, i in info.names {
			if name == value {
				p.values[param] = i32(i)
				return true
			}
		}
		number, ok := ini.parse_i64(value)
		if ok {
			param_set(p, param, i32(clamp(number, -1 << 30, 1 << 30)))
		}
		return ok
	}
	return false
}