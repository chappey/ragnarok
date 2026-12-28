package doom

import "lib:dsa"
import "lib:ipc"
import "lib:math"
import "lib:ui/game"

// The noises of the game: 8 bits, 11025 times a second, in lumps whose names begin with DS. DOOM Specs 7-2

Noise :: enum u8 {
	None,
	PISTOL, SHOTGN, PLASMA, BFG, SAWUP, SAWIDL, SAWFUL, SAWHIT, RLAUNC, RXPLOD, FIRSHT, FIRXPL,
	PSTART, PSTOP, DOROPN, DORCLS, BDOPN, BDCLS, STNMOV, SWTCHN, SWTCHX,
	PLPAIN, DMPAIN, POPAIN, SLOP, ITEMUP, WPNUP, OOF, TELEPT, NOWAY, GETPOW, ITMBK,
	POSIT1, POSIT2, POSIT3, BGSIT1, BGSIT2, SGTSIT, CACSIT, BRSSIT, CYBSIT, SPISIT,
	SKLATK, SGTATK, CLAW, PUNCH, BAREXP,
	PLDETH, PODTH1, PODTH2, PODTH3, BGDTH1, BGDTH2, SGTDTH, CACDTH, SKLDTH, BRSDTH, CYBDTH, SPIDTH,
	POSACT, BGACT, DMACT, HOOF, METAL,
}

@(rodata)
g_noise_names := [Noise]string {
	.None = "", .PISTOL = "DSPISTOL", .SHOTGN = "DSSHOTGN", .PLASMA = "DSPLASMA", .BFG = "DSBFG", .SAWUP = "DSSAWUP", .SAWIDL = "DSSAWIDL",
	.SAWFUL = "DSSAWFUL", .SAWHIT = "DSSAWHIT", .RLAUNC = "DSRLAUNC", .RXPLOD = "DSRXPLOD", .FIRSHT = "DSFIRSHT", .FIRXPL = "DSFIRXPL",
	.PSTART = "DSPSTART", .PSTOP = "DSPSTOP", .DOROPN = "DSDOROPN", .DORCLS = "DSDORCLS", .BDOPN = "DSBDOPN", .BDCLS = "DSBDCLS",
	.STNMOV = "DSSTNMOV", .SWTCHN = "DSSWTCHN", .SWTCHX = "DSSWTCHX", .PLPAIN = "DSPLPAIN", .DMPAIN = "DSDMPAIN", .POPAIN = "DSPOPAIN",
	.SLOP = "DSSLOP", .ITEMUP = "DSITEMUP", .WPNUP = "DSWPNUP", .OOF = "DSOOF", .TELEPT = "DSTELEPT", .NOWAY = "DSNOWAY", .GETPOW = "DSGETPOW",
	.ITMBK = "DSITMBK", .POSIT1 = "DSPOSIT1", .POSIT2 = "DSPOSIT2", .POSIT3 = "DSPOSIT3", .BGSIT1 = "DSBGSIT1", .BGSIT2 = "DSBGSIT2",
	.SGTSIT = "DSSGTSIT", .CACSIT = "DSCACSIT", .BRSSIT = "DSBRSSIT", .CYBSIT = "DSCYBSIT", .SPISIT = "DSSPISIT", .SKLATK = "DSSKLATK",
	.SGTATK = "DSSGTATK", .CLAW = "DSCLAW", .PUNCH = "DSPUNCH", .BAREXP = "DSBAREXP", .PLDETH = "DSPLDETH", .PODTH1 = "DSPODTH1",
	.PODTH2 = "DSPODTH2", .PODTH3 = "DSPODTH3", .BGDTH1 = "DSBGDTH1", .BGDTH2 = "DSBGDTH2", .SGTDTH = "DSSGTDTH", .CACDTH = "DSCACDTH",
	.SKLDTH = "DSSKLDTH", .BRSDTH = "DSBRSDTH", .CYBDTH = "DSCYBDTH", .SPIDTH = "DSSPIDTH", .POSACT = "DSPOSACT", .BGACT = "DSBGACT",
	.DMACT = "DSDMACT", .HOOF = "DSHOOF", .METAL = "DSMETAL",
}

@(private="file")
Noise_Header :: struct #packed {
	_, rate, count, _: u16le,
}

HEARD_WELL :: 200.0 // our choice, as is the next one
HEARD_MOST :: 1200.0

g_sounds: [Noise]game.Sound
g_noise_volume: int = 10 // of 15
g_music_volume: int = 8

sounds_open :: proc "contextless" () {
	total := 0
	for name in g_noise_names {
		if lump, ok := lump_find(&g_wad, name); ok && name != "" {
			total += len(lump.bytes)
		}
	}
	samples := ([^]i16)(ipc.memory_new(total * size_of(i16) + 1))[:total]
	for name, noise in g_noise_names {
		lump, ok := lump_find(&g_wad, name)
		if !ok || name == "" || len(lump.bytes) < size_of(Noise_Header) {
			continue
		}
		header := (^Noise_Header)(raw_data(lump.bytes))^
		data := lump.bytes[size_of(Noise_Header):]
		count := min(int(header.count), len(data))
		for c, i in data[:count] {
			samples[i] = (i16(c) - 128) << 7
		}
		g_sounds[noise] = {samples[:count], int(header.rate)}
		samples = samples[count:]
	}
}

sound_everywhere :: proc "contextless" (noise: Noise) {
	game.sound_play(g_sounds[noise], f32(g_noise_volume) / 15)
}

// The farther away, the softer, and from its side
sound_at :: proc "contextless" (noise: Noise, at: Vector2) {
	player := dsa.pool_get(&g_things, g_player.thing)
	if player == nil || noise == .None {
		return
	}
	off := at - player.at
	away := math.length(off)
	if away >= HEARD_MOST {
		return
	}
	volume := min((HEARD_MOST - away) / (HEARD_MOST - HEARD_WELL), 1) * f32(g_noise_volume) / 15
	pan := f32(0)
	if away > 16 {
		pan = -math.sin(math.angle_of(off) - player.angle) * 0.75
	}
	game.sound_play(g_sounds[noise], volume, pan)
}

sound_sector :: proc "contextless" (noise: Noise, sector: i32) {
	sound_at(noise, math.box_center(g_level.boxes[sector]))
}
