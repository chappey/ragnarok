package tests

import "core:encoding/base64"
import "core:testing"
import "lib:mp3"

// Six frames of MPEG-2 with joint stereo, made with LAME.
@(private = "file")
MP3_FILE :: "" +
	"//M4ZAAF9Ctsa6GMAQXgAsDBQxgA4CN6oAd3d3f/iIhbgAhAQBAEAfB8H35cH4nB8Hw/lNQIYEBD+XB8/g+D4f//4Yy8ApwEJRwnB8cD4Pg+" +
	"D71Ah1coCAIHPw+qh3HLLa5sLFrQSnisRnBn//M4RA8FaJVyAMWUAArJbvABiigAjmWcNxqWVqms5zRJFPOtWRp2xersqUHZRuRXYidMujq5" +
	"VoxgxCjFTB8ecPCjArR+r1VJRaOe8So8brQuMw3G1T/6t8bV//0V/4Ivlk8JRMgCA6Ha9tex//M4RA8FPIdoAOWUAAr5mtgByzgAac+wEqwk" +
	"yypd3aNGNWNI4inqo0lQp3J9f9XX/5W2h0TXO1EGANEmeocIza+aDjY7R9/HRcnVLHP1ilf6/qR/lC38t5CqzlH7PA+xycCRPBB1K0KArP3h" +
	"//M4RBAFDIloABXlQAuZdtQAO86A/q2ZfzjmorC8Sfo9gpyIr08v7uapt/q93sOuUCPsy4CFUMMXiAXovoBN080Vl70uKzG8+NjvzSn6Fv42" +
	"f9yLMj0b7tT+zkn0CjMEuzXKgTNXrdfEg+mR//M4RBAFQKlmABWFNAt5dtAAO9SAGcntUc9qZxW7XSAL/jA4q+/+Icr7ec6f9ur40eA5NXSC" +
	"EPaDjm1CsFtdEqE53omIgd25UaNbqPf5hAb3ob/JP5D5X/O9vDXW6xKYoCCq7Zo3i4puPfG8//M4ZA8G0MtmACnqNggZUtAAOA5E94jsvedC" +
	"hZJG2GRzWWpCKG1cncfP88PC38W/2Hxb9f8o7Lu1u4Y5D1KnqHlAFBjvqye7Aubtidfyhj31nfyv+/8dfqOd39HX9ieUXFJrM+ADIjCJHegC"

// Every 101st sample from the 400th on, left and right, as FFmpeg decodes them to floating point, times 2^23.
@(private = "file")
MP3_SAMPLES := [?][2]i64 {
	{-4199, 17002}, {-4852, 12071}, {16360, 750}, {-17227, -26789}, {-56913, -55183},
	{97580, 42545}, {195584, 164059}, {787062, 2130108}, {431974, 977663}, {-1128692, -39722},
	{-1309905, 28256}, {-417253, 116688}, {-291279, 157075}, {-1495585, -2728381}, {-1293295, -2323562},
	{-397954, -55896}, {-560034, -1131224}, {-240981, -1491808}, {1072853, 1544040}, {160949, -671035},
	{546907, 2111162}, {894044, 539714}, {430321, 1777760}, {141364, 1183744}, {484619, 337411},
	{987337, 1750672}, {1058778, 369264}, {-975352, -2172054}, {-604947, -1580334}, {-122441, -570636},
	{-78529, -492070},
}

@(private = "file")
mp3_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int {
	file := (^[]u8)(user_ptr)^
	return copy(into, file[min(offset, u64(len(file))):])
}

@(test)
mp3_sounds_like_from_another_decoder :: proc(t: ^testing.T) {
	file, _ := base64.decode(MP3_FILE, allocator = context.temp_allocator)
	d := new(mp3.Decoder, context.temp_allocator)
	samples := new([mp3.SAMPLES_MOST]i64, context.temp_allocator)
	testing.expect_value(t, mp3.open(d, mp3_read, &file, u64(len(file)), samples), mp3.Error.None)
	testing.expect_value(t, [2]int{d.rate, d.channels}, [2]int{16000, 2})
	testing.expect_value(t, d.total, 3456)

	all := make([dynamic][2]i64, context.temp_allocator)
	for {
		count, status := mp3.next(d)
		if status != .Ok {
			testing.expect_value(t, status, mp3.Status.End)
			break
		}
		for i in 0 ..< count {
			append(&all, [2]i64{mp3.channel_samples(d, 0)[i], mp3.channel_samples(d, 1)[i]})
		}
	}
	testing.expect_value(t, len(all), 3456)
	for expected, n in MP3_SAMPLES {
		at := 400 + 101 * n
		off := all[at] - expected
		testing.expectf(t, max(abs(off[0]), abs(off[1])) <= 4, "sample %d is %v and not %v", at, all[at], expected)
	}

	// Going to a place gives the same samples as coming to it.
	for to := 0; to < len(all); to += 333 {
		at, count, status := mp3.seek(d, u64(to))
		testing.expect(t, status == .Ok && at < count)
		for i in at ..< count {
			testing.expect_value(t, mp3.channel_samples(d, 1)[i], all[to - at + i][1])
		}
	}
}

// Damaged and cut files end, and nothing in them makes the decoder leave its memory.
@(test)
mp3_damage_is_harmless :: proc(t: ^testing.T) {
	whole, _ := base64.decode(MP3_FILE, allocator = context.temp_allocator)
	d := new(mp3.Decoder, context.temp_allocator)
	samples := new([mp3.SAMPLES_MOST]i64, context.temp_allocator)
	dice := Dice{}
	for _ in 0 ..< 200 {
		file := make([]u8, len(whole) - roll(&dice, 200), context.temp_allocator)
		copy(file, whole)
		damage(&dice, file)
		if mp3.open(d, mp3_read, &file, u64(len(file)), samples) != .None {
			continue
		}
		calls := 0
		for calls < len(file) {
			calls += 1
			if _, status := mp3.next(d); status == .End {
				break
			}
		}
		testing.expect(t, calls < len(file), "it did not end")
		mp3.seek(d, u64(roll(&dice, 5000)))
	}
}
