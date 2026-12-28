package doom

/*
What every kind of thing is: numbers, sizes and toughness from DOOM Specs 4-2, how it moves its frames and what it does
meanwhile from watching the game.
*/

Kind :: enum u8 {
	Player,
	Zombie, Sergeant, Imp, Demon, Spectre, Lost_Soul, Cacodemon, Baron, Spider, Cyberdemon,
	Barrel, Barrel_Burst,
	Imp_Ball, Caco_Ball, Baron_Ball, Rocket, Plasma, Plasma_Burst, Bfg_Ball, Bfg_Burst, Bfg_Glow,
	Puff, Blood, Teleport_Fog,
	Chainsaw, Shotgun, Chaingun, Launcher, Plasma_Gun, Bfg,
	Clip, Shells, Rocket_Item, Cell, Clip_Box, Shell_Box, Rocket_Box, Cell_Pack, Backpack,
	Stimpack, Medikit, Health_Bonus, Armor_Bonus, Green_Armor, Blue_Armor, Soulsphere,
	Invulnerability, Berserk, Invisibility, Radiation_Suit, Computer_Map, Light_Visor,
	Blue_Card, Yellow_Card, Red_Card, Blue_Skull, Yellow_Skull, Red_Skull,
	Tech_Pillar, Green_Pillar, Red_Pillar, Short_Green, Heart_Pillar, Short_Red, Skull_Pillar, Stalagmite,
	Gray_Tree, Brown_Tree, Floor_Lamp, Candle, Candelabra, Blue_Torch, Green_Torch, Red_Torch,
	Short_Blue_Torch, Short_Green_Torch, Short_Red_Torch, Evil_Eye, Floating_Skull,
	Hanging_1, Hanging_1_Free, Hanging_2, Hanging_2_Free, Hanging_3, Hanging_3_Free, Hanging_4, Hanging_4_Free, Hanging_5, Hanging_5_Free,
	Impaled, Impaled_Twitching, Skull_On_Pole, Five_Skulls, Skull_Pile,
	Mess, Mess_2, Blood_Pool, Dead_Player, Dead_Zombie, Dead_Sergeant, Dead_Imp, Dead_Demon, Dead_Cacodemon, Dead_Lost_Soul,
	Teleport_Target,
}

Flag :: enum u8 {
	Solid, // nobody walks through it
	Shootable,
	Item, // the player takes it by walking there
	Missile,
	No_Gravity,
	Floats, // moves up and down by itself
	Hangs, // from the ceiling
	Shadow, // hard to see and to hit
	No_Blood,
	Counts_As_Kill,
	Counts_As_Item,
	Monster,
	// These change during the game.
	Waits, // it does not move until it sees somebody, whatever it hears
	Dropped, // by a monster: half as much in it, and gone if it is crushed
	Charges, // a lost soul on its way
	Corpse,
	Was_Hit, // and fights back at once
	Has_Attacked, // and takes a few steps before it does so again
	Ghost, // walks through walls: only by cheating
	Skip, // it is in none of this skill
}
Flags :: bit_set[Flag; u32]

// What a thing does as it comes to a frame
Act :: enum u8 {
	None,
	Look,
	Chase,
	Face,
	Shoot_Pistol, Shoot_Shotgun, Shoot_Spider, Shoot_Imp, Shoot_Cacodemon, Shoot_Baron, Shoot_Rocket,
	Bite,
	Charge,
	Keep_Shooting,
	Cry, // as it is hurt
	Scream, // as it dies
	Splatter,
	Fall, // it is no obstacle any more
	Boss_Dies,
	Explode,
	Hoof, Metal, // the steps of the large ones
	Bfg_Spray,
}

// One frame of a sequence. A small letter is one that is bright in the dark.
Stage :: struct {
	letter: u8,
	ticks:  i16, // -1: for good
	act:    Act,
}

Sequence :: enum u8 {
	Stand, // again and again, as is Walk
	Walk,
	Melee,
	Shoot,
	Pain,
	Die,
	Gib, // it was hit so hard that it falls apart
}

Kind_Info :: struct {
	type:           i32, // its number in a level
	sprite:         string,
	health:         i32,
	radius, height: f32,
	mass:           i32,
	speed:          f32, // of a monster: for each time that it moves in Walk. Of a shot: for each tick
	pain_chance:    i32, // of 256
	damage:         i32, // of a shot, times 1 to 8
	flags:          Flags,
	sees, attacks:  Noise,
	cries, dies:    Noise,
	idles:          Noise,
	stages:         [Sequence][]Stage,
}

MONSTER :: Flags{.Solid, .Shootable, .Counts_As_Kill, .Monster}
FLYER   :: MONSTER + {.Floats, .No_Gravity}
SHOT    :: Flags{.Missile, .No_Gravity}
ITEM    :: Flags{.Item}
TREASURE :: Flags{.Item, .Counts_As_Item}
HANGS   :: Flags{.Hangs, .No_Gravity}

STILL     :: []Stage{{'A', -1, .None}}
STILL_LIT :: []Stage{{'a', -1, .None}}

@(rodata)
g_kinds := [Kind]Kind_Info {
	.Player = {type = 1, sprite = "PLAY", health = 100, radius = 16, height = 56, mass = 100, pain_chance = 255,
		flags = {.Solid, .Shootable}, cries = .PLPAIN, dies = .PLDETH, stages = {
		.Stand = {{'A', -1, .None}}, .Walk = {{'A', 4, .None}, {'B', 4, .None}, {'C', 4, .None}, {'D', 4, .None}},
		.Melee = nil, .Shoot = {{'E', 6, .None}, {'f', 6, .None}}, .Pain = {{'G', 4, .None}, {'G', 4, .Cry}},
		.Die = {{'H', 10, .None}, {'I', 10, .Scream}, {'J', 10, .Fall}, {'K', 10, .None}, {'L', 10, .None}, {'M', 10, .None}, {'N', -1, .None}},
		.Gib = {{'O', 5, .None}, {'P', 5, .Splatter}, {'Q', 5, .Fall}, {'R', 5, .None}, {'S', 5, .None}, {'T', 5, .None}, {'U', 5, .None}, {'V', 5, .None}, {'W', -1, .None}},
	}},
	.Zombie = {type = 3004, sprite = "POSS", health = 20, radius = 20, height = 56, mass = 100, speed = 8, pain_chance = 200,
		flags = MONSTER, sees = .POSIT1, attacks = .PISTOL, cries = .POPAIN, dies = .PODTH1, idles = .POSACT, stages = {
		.Stand = {{'A', 10, .Look}, {'B', 10, .Look}},
		.Walk = {{'A', 4, .Chase}, {'A', 4, .Chase}, {'B', 4, .Chase}, {'B', 4, .Chase}, {'C', 4, .Chase}, {'C', 4, .Chase}, {'D', 4, .Chase}, {'D', 4, .Chase}},
		.Melee = nil, .Shoot = {{'E', 10, .Face}, {'f', 8, .Shoot_Pistol}, {'E', 8, .None}}, .Pain = {{'G', 3, .None}, {'G', 3, .Cry}},
		.Die = {{'H', 5, .None}, {'I', 5, .Scream}, {'J', 5, .Fall}, {'K', 5, .None}, {'L', -1, .None}},
		.Gib = {{'M', 5, .None}, {'N', 5, .Splatter}, {'O', 5, .Fall}, {'P', 5, .None}, {'Q', 5, .None}, {'R', 5, .None}, {'S', 5, .None}, {'T', 5, .None}, {'U', -1, .None}},
	}},
	.Sergeant = {type = 9, sprite = "SPOS", health = 30, radius = 20, height = 56, mass = 100, speed = 8, pain_chance = 170,
		flags = MONSTER, sees = .POSIT2, attacks = .SHOTGN, cries = .POPAIN, dies = .PODTH2, idles = .POSACT, stages = {
		.Stand = {{'A', 10, .Look}, {'B', 10, .Look}},
		.Walk = {{'A', 3, .Chase}, {'A', 3, .Chase}, {'B', 3, .Chase}, {'B', 3, .Chase}, {'C', 3, .Chase}, {'C', 3, .Chase}, {'D', 3, .Chase}, {'D', 3, .Chase}},
		.Melee = nil, .Shoot = {{'E', 10, .Face}, {'f', 10, .Shoot_Shotgun}, {'E', 10, .None}}, .Pain = {{'G', 3, .None}, {'G', 3, .Cry}},
		.Die = {{'H', 5, .None}, {'I', 5, .Scream}, {'J', 5, .Fall}, {'K', 5, .None}, {'L', -1, .None}},
		.Gib = {{'M', 5, .None}, {'N', 5, .Splatter}, {'O', 5, .Fall}, {'P', 5, .None}, {'Q', 5, .None}, {'R', 5, .None}, {'S', 5, .None}, {'T', 5, .None}, {'U', -1, .None}},
	}},
	.Imp = {type = 3001, sprite = "TROO", health = 60, radius = 20, height = 56, mass = 100, speed = 8, pain_chance = 200,
		flags = MONSTER, sees = .BGSIT1, attacks = .CLAW, cries = .POPAIN, dies = .BGDTH1, idles = .BGACT, stages = {
		.Stand = {{'A', 10, .Look}, {'B', 10, .Look}},
		.Walk = {{'A', 3, .Chase}, {'A', 3, .Chase}, {'B', 3, .Chase}, {'B', 3, .Chase}, {'C', 3, .Chase}, {'C', 3, .Chase}, {'D', 3, .Chase}, {'D', 3, .Chase}},
		.Melee = {{'E', 8, .Face}, {'F', 8, .Face}, {'G', 6, .Shoot_Imp}}, .Shoot = {{'E', 8, .Face}, {'F', 8, .Face}, {'G', 6, .Shoot_Imp}},
		.Pain = {{'H', 2, .None}, {'H', 2, .Cry}},
		.Die = {{'I', 8, .None}, {'J', 8, .Scream}, {'K', 6, .None}, {'L', 6, .Fall}, {'M', -1, .None}},
		.Gib = {{'N', 5, .None}, {'O', 5, .Splatter}, {'P', 5, .None}, {'Q', 5, .Fall}, {'R', 5, .None}, {'S', 5, .None}, {'T', 5, .None}, {'U', -1, .None}},
	}},
	.Demon = {type = 3002, sprite = "SARG", health = 150, radius = 30, height = 56, mass = 400, speed = 10, pain_chance = 180,
		flags = MONSTER, sees = .SGTSIT, attacks = .SGTATK, cries = .DMPAIN, dies = .SGTDTH, idles = .DMACT, stages = DEMON_STAGES},
	.Spectre = {type = 58, sprite = "SARG", health = 150, radius = 30, height = 56, mass = 400, speed = 10, pain_chance = 180,
		flags = MONSTER + {.Shadow}, sees = .SGTSIT, attacks = .SGTATK, cries = .DMPAIN, dies = .SGTDTH, idles = .DMACT, stages = DEMON_STAGES},
	.Lost_Soul = {type = 3006, sprite = "SKUL", health = 100, radius = 16, height = 56, mass = 50, speed = 8, pain_chance = 256, damage = 3,
		flags = FLYER - {.Counts_As_Kill}, attacks = .SKLATK, cries = .DMPAIN, dies = .FIRXPL, idles = .DMACT, stages = {
		.Stand = {{'a', 10, .Look}, {'b', 10, .Look}}, .Walk = {{'a', 6, .Chase}, {'b', 6, .Chase}},
		.Melee = nil, .Shoot = {{'c', 10, .Face}, {'d', 4, .Charge}, {'c', 4, .None}, {'d', 4, .None}}, .Pain = {{'e', 3, .None}, {'e', 3, .Cry}},
		.Die = {{'f', 6, .None}, {'g', 6, .Scream}, {'h', 6, .None}, {'i', 6, .Fall}, {'J', 6, .None}, {'K', 6, .None}}, .Gib = nil,
	}},
	.Cacodemon = {type = 3005, sprite = "HEAD", health = 400, radius = 31, height = 56, mass = 400, speed = 8, pain_chance = 128,
		flags = FLYER, sees = .CACSIT, cries = .DMPAIN, dies = .CACDTH, idles = .DMACT, stages = {
		.Stand = {{'A', 10, .Look}}, .Walk = {{'A', 3, .Chase}},
		.Melee = nil, .Shoot = {{'B', 5, .Face}, {'C', 5, .Face}, {'d', 5, .Shoot_Cacodemon}}, .Pain = {{'E', 3, .None}, {'E', 3, .Cry}, {'F', 6, .None}},
		.Die = {{'G', 8, .None}, {'H', 8, .Scream}, {'I', 8, .None}, {'J', 8, .None}, {'K', 8, .Fall}, {'L', -1, .None}}, .Gib = nil,
	}},
	.Baron = {type = 3003, sprite = "BOSS", health = 1000, radius = 24, height = 64, mass = 1000, speed = 8, pain_chance = 50,
		flags = MONSTER, sees = .BRSSIT, attacks = .CLAW, cries = .DMPAIN, dies = .BRSDTH, idles = .DMACT, stages = {
		.Stand = {{'A', 10, .Look}, {'B', 10, .Look}},
		.Walk = {{'A', 3, .Chase}, {'A', 3, .Chase}, {'B', 3, .Chase}, {'B', 3, .Chase}, {'C', 3, .Chase}, {'C', 3, .Chase}, {'D', 3, .Chase}, {'D', 3, .Chase}},
		.Melee = {{'E', 8, .Face}, {'F', 8, .Face}, {'G', 8, .Shoot_Baron}}, .Shoot = {{'E', 8, .Face}, {'F', 8, .Face}, {'G', 8, .Shoot_Baron}},
		.Pain = {{'H', 2, .None}, {'H', 2, .Cry}},
		.Die = {{'I', 8, .None}, {'J', 8, .Scream}, {'K', 8, .None}, {'L', 8, .Fall}, {'M', 8, .None}, {'N', 8, .None}, {'O', -1, .Boss_Dies}}, .Gib = nil,
	}},
	.Spider = {type = 7, sprite = "SPID", health = 3000, radius = 128, height = 100, mass = 1000, speed = 12, pain_chance = 40,
		flags = MONSTER, sees = .SPISIT, attacks = .SHOTGN, cries = .DMPAIN, dies = .SPIDTH, idles = .DMACT, stages = {
		.Stand = {{'A', 10, .Look}, {'B', 10, .Look}},
		.Walk = {{'A', 3, .Metal}, {'A', 3, .Chase}, {'B', 3, .Chase}, {'B', 3, .Chase}, {'C', 3, .Metal}, {'C', 3, .Chase}, {'D', 3, .Chase}, {'D', 3, .Chase}, {'E', 3, .Metal}, {'E', 3, .Chase}, {'F', 3, .Chase}, {'F', 3, .Chase}},
		.Melee = nil, .Shoot = {{'a', 20, .Face}, {'g', 4, .Shoot_Spider}, {'h', 4, .Shoot_Spider}, {'h', 1, .Keep_Shooting}}, .Pain = {{'I', 3, .None}, {'I', 3, .Cry}},
		.Die = {{'J', 20, .Scream}, {'K', 10, .Fall}, {'L', 10, .None}, {'M', 10, .None}, {'N', 10, .None}, {'O', 10, .None}, {'P', 10, .None}, {'Q', 10, .None}, {'R', 10, .None}, {'S', 30, .None}, {'S', -1, .Boss_Dies}}, .Gib = nil,
	}},
	.Cyberdemon = {type = 16, sprite = "CYBR", health = 4000, radius = 40, height = 110, mass = 1000, speed = 16, pain_chance = 20,
		flags = MONSTER, sees = .CYBSIT, cries = .DMPAIN, dies = .CYBDTH, idles = .DMACT, stages = {
		.Stand = {{'A', 10, .Look}, {'B', 10, .Look}},
		.Walk = {{'A', 3, .Hoof}, {'A', 3, .Chase}, {'B', 3, .Chase}, {'B', 3, .Chase}, {'C', 3, .Chase}, {'C', 3, .Chase}, {'D', 3, .Metal}, {'D', 3, .Chase}},
		.Melee = nil, .Shoot = {{'E', 6, .Face}, {'F', 12, .Shoot_Rocket}, {'E', 12, .Face}, {'F', 12, .Shoot_Rocket}, {'E', 12, .Face}, {'F', 12, .Shoot_Rocket}}, .Pain = {{'G', 10, .Cry}},
		.Die = {{'H', 10, .None}, {'I', 10, .Scream}, {'J', 10, .None}, {'K', 10, .None}, {'L', 10, .None}, {'M', 10, .Fall}, {'N', 10, .None}, {'O', 10, .None}, {'P', 30, .None}, {'P', -1, .Boss_Dies}}, .Gib = nil,
	}},
	.Barrel = {type = 2035, sprite = "BAR1", health = 20, radius = 10, height = 42, mass = 100, flags = {.Solid, .Shootable, .No_Blood},
		stages = #partial {.Stand = {{'A', 6, .None}, {'B', 6, .None}}}},
	.Barrel_Burst = {sprite = "BEXP", radius = 10, height = 42, dies = .BAREXP,
		stages = #partial {.Stand = {{'a', 5, .None}}, .Die = {{'a', 5, .None}, {'b', 5, .Scream}, {'c', 5, .None}, {'d', 10, .Explode}, {'e', 10, .None}}}},

	.Imp_Ball = {sprite = "BAL1", radius = 6, height = 8, speed = 10, damage = 3, flags = SHOT, sees = .FIRSHT, dies = .FIRXPL, stages = BALL_STAGES},
	.Caco_Ball = {sprite = "BAL2", radius = 6, height = 8, speed = 10, damage = 5, flags = SHOT, sees = .FIRSHT, dies = .FIRXPL, stages = BALL_STAGES},
	.Baron_Ball = {sprite = "BAL7", radius = 6, height = 8, speed = 15, damage = 8, flags = SHOT, sees = .FIRSHT, dies = .FIRXPL, stages = BALL_STAGES},
	.Rocket = {sprite = "MISL", radius = 11, height = 8, speed = 20, damage = 20, flags = SHOT, sees = .RLAUNC, dies = .BAREXP,
		stages = #partial {.Stand = STILL_LIT, .Die = {{'b', 8, .Explode}, {'c', 6, .None}, {'d', 4, .None}}}},
	.Plasma = {sprite = "PLSS", radius = 13, height = 8, speed = 25, damage = 5, flags = SHOT, sees = .PLASMA, dies = .FIRXPL,
		stages = #partial {.Stand = {{'a', 6, .None}, {'b', 6, .None}}, .Die = {{'a', 4, .None}}}},
	.Plasma_Burst = {sprite = "PLSE", flags = {.No_Gravity}, stages = #partial {.Die = {{'a', 4, .None}, {'b', 4, .None}, {'c', 4, .None}, {'d', 4, .None}, {'e', 4, .None}}}},
	.Bfg_Ball = {sprite = "BFS1", radius = 13, height = 8, speed = 25, damage = 100, flags = SHOT, dies = .RXPLOD,
		stages = #partial {.Stand = {{'a', 4, .None}, {'b', 4, .None}}, .Die = {{'a', 4, .None}}}},
	.Bfg_Burst = {sprite = "BFE1", flags = {.No_Gravity}, stages = #partial {.Die = {{'a', 8, .None}, {'b', 8, .None}, {'c', 8, .Bfg_Spray}, {'d', 8, .None}, {'e', 8, .None}, {'f', 8, .None}}}},
	.Bfg_Glow = {sprite = "BFE2", flags = {.No_Gravity}, stages = #partial {.Die = {{'a', 8, .None}, {'b', 8, .None}, {'c', 8, .None}, {'d', 8, .None}}}},
	.Puff = {sprite = "PUFF", flags = {.No_Gravity}, stages = #partial {.Die = {{'a', 4, .None}, {'B', 4, .None}, {'C', 4, .None}, {'D', 4, .None}}}},
	.Blood = {sprite = "BLUD", stages = #partial {.Die = {{'C', 8, .None}, {'B', 8, .None}, {'A', 8, .None}}}},
	.Teleport_Fog = {sprite = "TFOG", flags = {.No_Gravity}, stages = #partial {.Die = {{'a', 6, .None}, {'b', 6, .None}, {'a', 6, .None}, {'b', 6, .None}, {'c', 6, .None}, {'d', 6, .None}, {'e', 6, .None}, {'f', 6, .None}, {'g', 6, .None}, {'h', 6, .None}, {'i', 6, .None}, {'j', 6, .None}}}},

	.Chainsaw = {type = 2005, sprite = "CSAW", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Shotgun = {type = 2001, sprite = "SHOT", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Chaingun = {type = 2002, sprite = "MGUN", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Launcher = {type = 2003, sprite = "LAUN", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Plasma_Gun = {type = 2004, sprite = "PLAS", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Bfg = {type = 2006, sprite = "BFUG", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Clip = {type = 2007, sprite = "CLIP", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Shells = {type = 2008, sprite = "SHEL", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Rocket_Item = {type = 2010, sprite = "ROCK", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Cell = {type = 2047, sprite = "CELL", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Clip_Box = {type = 2048, sprite = "AMMO", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Shell_Box = {type = 2049, sprite = "SBOX", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Rocket_Box = {type = 2046, sprite = "BROK", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Cell_Pack = {type = 17, sprite = "CELP", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Backpack = {type = 8, sprite = "BPAK", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Stimpack = {type = 2011, sprite = "STIM", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Medikit = {type = 2012, sprite = "MEDI", flags = ITEM, stages = #partial {.Stand = STILL}},
	.Health_Bonus = {type = 2014, sprite = "BON1", flags = TREASURE, stages = #partial {.Stand = {{'A', 6, .None}, {'B', 6, .None}, {'C', 6, .None}, {'D', 6, .None}, {'C', 6, .None}, {'B', 6, .None}}}},
	.Armor_Bonus = {type = 2015, sprite = "BON2", flags = TREASURE, stages = #partial {.Stand = {{'A', 6, .None}, {'B', 6, .None}, {'C', 6, .None}, {'D', 6, .None}, {'C', 6, .None}, {'B', 6, .None}}}},
	.Green_Armor = {type = 2018, sprite = "ARM1", flags = ITEM, stages = #partial {.Stand = {{'A', 10, .None}, {'b', 7, .None}}}},
	.Blue_Armor = {type = 2019, sprite = "ARM2", flags = ITEM, stages = #partial {.Stand = {{'A', 6, .None}, {'b', 6, .None}}}},
	.Soulsphere = {type = 2013, sprite = "SOUL", flags = TREASURE, stages = #partial {.Stand = {{'a', 6, .None}, {'b', 6, .None}, {'c', 6, .None}, {'d', 6, .None}, {'c', 6, .None}, {'b', 6, .None}}}},
	.Invulnerability = {type = 2022, sprite = "PINV", flags = TREASURE, stages = #partial {.Stand = {{'a', 6, .None}, {'b', 6, .None}, {'c', 6, .None}, {'d', 6, .None}}}},
	.Berserk = {type = 2023, sprite = "PSTR", flags = TREASURE, stages = #partial {.Stand = STILL_LIT}},
	.Invisibility = {type = 2024, sprite = "PINS", flags = TREASURE, stages = #partial {.Stand = {{'a', 6, .None}, {'b', 6, .None}, {'c', 6, .None}, {'d', 6, .None}}}},
	.Radiation_Suit = {type = 2025, sprite = "SUIT", flags = ITEM, stages = #partial {.Stand = STILL_LIT}},
	.Computer_Map = {type = 2026, sprite = "PMAP", flags = TREASURE, stages = #partial {.Stand = {{'a', 6, .None}, {'b', 6, .None}, {'c', 6, .None}, {'d', 6, .None}, {'c', 6, .None}, {'b', 6, .None}}}},
	.Light_Visor = {type = 2045, sprite = "PVIS", flags = TREASURE, stages = #partial {.Stand = {{'a', 6, .None}, {'B', 6, .None}}}},
	.Blue_Card = {type = 5, sprite = "BKEY", flags = ITEM, stages = #partial {.Stand = {{'A', 10, .None}, {'b', 10, .None}}}},
	.Yellow_Card = {type = 6, sprite = "YKEY", flags = ITEM, stages = #partial {.Stand = {{'A', 10, .None}, {'b', 10, .None}}}},
	.Red_Card = {type = 13, sprite = "RKEY", flags = ITEM, stages = #partial {.Stand = {{'A', 10, .None}, {'b', 10, .None}}}},
	.Blue_Skull = {type = 40, sprite = "BSKU", flags = ITEM, stages = #partial {.Stand = {{'A', 10, .None}, {'b', 10, .None}}}},
	.Yellow_Skull = {type = 39, sprite = "YSKU", flags = ITEM, stages = #partial {.Stand = {{'A', 10, .None}, {'b', 10, .None}}}},
	.Red_Skull = {type = 38, sprite = "RSKU", flags = ITEM, stages = #partial {.Stand = {{'A', 10, .None}, {'b', 10, .None}}}},

	.Tech_Pillar = {type = 48, sprite = "ELEC", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Green_Pillar = {type = 30, sprite = "COL1", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Red_Pillar = {type = 32, sprite = "COL3", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Short_Green = {type = 31, sprite = "COL2", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Heart_Pillar = {type = 36, sprite = "COL5", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = {{'A', 14, .None}, {'B', 14, .None}}}},
	.Short_Red = {type = 33, sprite = "COL4", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Skull_Pillar = {type = 37, sprite = "COL6", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Stalagmite = {type = 47, sprite = "SMIT", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Gray_Tree = {type = 43, sprite = "TRE1", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Brown_Tree = {type = 54, sprite = "TRE2", radius = 32, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Floor_Lamp = {type = 2028, sprite = "COLU", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL_LIT}},
	.Candle = {type = 34, sprite = "CAND", stages = #partial {.Stand = STILL_LIT}},
	.Candelabra = {type = 35, sprite = "CBRA", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL_LIT}},
	.Blue_Torch = {type = 44, sprite = "TBLU", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = FLAME}},
	.Green_Torch = {type = 45, sprite = "TGRE", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = FLAME}},
	.Red_Torch = {type = 46, sprite = "TRED", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = FLAME}},
	.Short_Blue_Torch = {type = 55, sprite = "SMBT", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = FLAME}},
	.Short_Green_Torch = {type = 56, sprite = "SMGT", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = FLAME}},
	.Short_Red_Torch = {type = 57, sprite = "SMRT", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = FLAME}},
	.Evil_Eye = {type = 41, sprite = "CEYE", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = {{'a', 6, .None}, {'b', 6, .None}, {'c', 6, .None}, {'b', 6, .None}}}},
	.Floating_Skull = {type = 42, sprite = "FSKU", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = {{'a', 6, .None}, {'b', 6, .None}, {'c', 6, .None}}}},
	.Hanging_1 = {type = 49, sprite = "GOR1", radius = 16, height = 68, flags = HANGS + {.Solid}, stages = #partial {.Stand = {{'A', 10, .None}, {'B', 15, .None}, {'C', 8, .None}, {'B', 6, .None}}}},
	.Hanging_1_Free = {type = 63, sprite = "GOR1", height = 68, flags = HANGS, stages = #partial {.Stand = {{'A', 10, .None}, {'B', 15, .None}, {'C', 8, .None}, {'B', 6, .None}}}},
	.Hanging_2 = {type = 50, sprite = "GOR2", radius = 16, height = 84, flags = HANGS + {.Solid}, stages = #partial {.Stand = STILL}},
	.Hanging_2_Free = {type = 59, sprite = "GOR2", height = 84, flags = HANGS, stages = #partial {.Stand = STILL}},
	.Hanging_3 = {type = 51, sprite = "GOR3", radius = 16, height = 84, flags = HANGS + {.Solid}, stages = #partial {.Stand = STILL}},
	.Hanging_3_Free = {type = 61, sprite = "GOR3", height = 52, flags = HANGS, stages = #partial {.Stand = STILL}},
	.Hanging_4 = {type = 52, sprite = "GOR4", radius = 16, height = 68, flags = HANGS + {.Solid}, stages = #partial {.Stand = STILL}},
	.Hanging_4_Free = {type = 60, sprite = "GOR4", height = 68, flags = HANGS, stages = #partial {.Stand = STILL}},
	.Hanging_5 = {type = 53, sprite = "GOR5", radius = 16, height = 52, flags = HANGS + {.Solid}, stages = #partial {.Stand = STILL}},
	.Hanging_5_Free = {type = 62, sprite = "GOR5", height = 52, flags = HANGS, stages = #partial {.Stand = STILL}},
	.Impaled = {type = 25, sprite = "POL1", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Impaled_Twitching = {type = 26, sprite = "POL6", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = {{'A', 6, .None}, {'B', 8, .None}}}},
	.Skull_On_Pole = {type = 27, sprite = "POL4", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Five_Skulls = {type = 28, sprite = "POL2", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = STILL}},
	.Skull_Pile = {type = 29, sprite = "POL3", radius = 16, height = 16, flags = {.Solid}, stages = #partial {.Stand = {{'a', 6, .None}, {'b', 6, .None}}}},
	.Mess = {type = 10, sprite = "PLAY", stages = #partial {.Stand = {{'W', -1, .None}}}},
	.Mess_2 = {type = 12, sprite = "PLAY", stages = #partial {.Stand = {{'W', -1, .None}}}},
	.Blood_Pool = {type = 24, sprite = "POL5", stages = #partial {.Stand = STILL}},
	.Dead_Player = {type = 15, sprite = "PLAY", stages = #partial {.Stand = {{'N', -1, .None}}}},
	.Dead_Zombie = {type = 18, sprite = "POSS", stages = #partial {.Stand = {{'L', -1, .None}}}},
	.Dead_Sergeant = {type = 19, sprite = "SPOS", stages = #partial {.Stand = {{'L', -1, .None}}}},
	.Dead_Imp = {type = 20, sprite = "TROO", stages = #partial {.Stand = {{'M', -1, .None}}}},
	.Dead_Demon = {type = 21, sprite = "SARG", stages = #partial {.Stand = {{'N', -1, .None}}}},
	.Dead_Cacodemon = {type = 22, sprite = "HEAD", stages = #partial {.Stand = {{'L', -1, .None}}}},
	.Dead_Lost_Soul = {type = 23, sprite = "SKUL", stages = #partial {.Stand = {{'K', -1, .None}}}},
	.Teleport_Target = {type = 14, sprite = "----", stages = #partial {.Stand = STILL}},
}

DEMON_STAGES :: [Sequence][]Stage {
	.Stand = {{'A', 10, .Look}, {'B', 10, .Look}},
	.Walk = {{'A', 2, .Chase}, {'A', 2, .Chase}, {'B', 2, .Chase}, {'B', 2, .Chase}, {'C', 2, .Chase}, {'C', 2, .Chase}, {'D', 2, .Chase}, {'D', 2, .Chase}},
	.Melee = {{'E', 8, .Face}, {'F', 8, .Face}, {'G', 8, .Bite}}, .Shoot = nil, .Pain = {{'H', 2, .None}, {'H', 2, .Cry}},
	.Die = {{'I', 8, .None}, {'J', 8, .Scream}, {'K', 4, .None}, {'L', 4, .Fall}, {'M', 4, .None}, {'N', -1, .None}}, .Gib = nil,
}

BALL_STAGES :: [Sequence][]Stage {
	.Stand = {{'a', 4, .None}, {'b', 4, .None}}, .Walk = nil, .Melee = nil, .Shoot = nil, .Pain = nil,
	.Die = {{'c', 6, .None}, {'d', 6, .None}, {'e', 6, .None}}, .Gib = nil,
}

FLAME :: []Stage{{'a', 4, .None}, {'b', 4, .None}, {'c', 4, .None}, {'d', 4, .None}}
