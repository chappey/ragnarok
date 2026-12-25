package tests

import "core:slice"
import "core:testing"
import "../kernel/block/mbr"

// Disks without a GPT, of which only the blocks that say something are there.

MBR_BLOCKS :: 4096

Mbr_Disk :: struct {
	sectors: [64][512]u8, // the first ones, which are all that anything here reads
	reads:   int,
}

mbr_read :: proc "contextless" (user_ptr: rawptr, lba: u64, sector: ^[512]u8) -> bool {
	d := (^Mbr_Disk)(user_ptr)
	d.reads += 1
	if lba >= MBR_BLOCKS {
		d.reads = max(int) / 2 // it was never to ask for that
		return false
	}
	sector^ = d.sectors[lba] if lba < len(d.sectors) else {}
	return true
}

mbr_entry :: proc(d: ^Mbr_Disk, block, row: int, type: u8, start, blocks: u32) {
	s := &d.sectors[block]
	s[510], s[511] = 0x55, 0xAA
	e := s[446 + row * 16:][:16]
	e[4] = type
	(^[2]u32le)(&e[8])^ = {u32le(start), u32le(blocks)}
}

mbr_expect :: proc(t: ^testing.T, d: ^Mbr_Disk, kind: mbr.Kind, ranges: []mbr.Range, skipped := 0, loc := #caller_location) {
	l := new(mbr.Layout, context.temp_allocator)
	d.reads = 0
	mbr.look(l, MBR_BLOCKS, mbr_read, d)
	testing.expectf(t, l.kind == kind && slice.equal(l.ranges[:l.count], ranges) && l.skipped == skipped, "%v %v, %d skipped", l.kind, l.ranges[:l.count], l.skipped, loc = loc)
}

@(test)
mbr_finds_partitions :: proc(t: ^testing.T) {
	d := new(Mbr_Disk, context.temp_allocator)
	mbr_expect(t, d, .None, {})
	d.sectors[0][510], d.sectors[0][511] = 0x55, 0xAA
	mbr_expect(t, d, .None, {}) // a table with nothing in it

	mbr_entry(d, 0, 0, 0x0C, 100, 200)
	mbr_entry(d, 0, 1, 0x07, 300, MBR_BLOCKS - 300) // up to the end
	mbr_expect(t, d, .Table, {{100, 299}, {300, MBR_BLOCKS - 1}})
	mbr_entry(d, 0, 1, 0x07, 300, MBR_BLOCKS - 299) // and one more
	mbr_expect(t, d, .Table, {{100, 299}}, 1)
	mbr_entry(d, 0, 1, 0x07, max(u32), max(u32))
	mbr_expect(t, d, .Table, {{100, 299}}, 1)
	mbr_entry(d, 0, 1, 0x07, 0, 50) // would have the table in it
	mbr_expect(t, d, .Table, {{100, 299}}, 1)
	mbr_entry(d, 0, 1, 0x07, 150, 10) // the caller sees to it that they overlap
	mbr_expect(t, d, .Table, {{100, 299}, {150, 159}})
	mbr_entry(d, 0, 1, 0x07, 150, 0)
	mbr_expect(t, d, .Table, {{100, 299}})
	mbr_entry(d, 0, 2, 0xEE, 1, 100)
	mbr_expect(t, d, .Gpt, {})
	mbr_entry(d, 0, 2, 0, 0, 0)
	d.sectors[0][446] = 0x80
	mbr_expect(t, d, .Table, {{100, 299}})
	d.sectors[0][446] = 0x33 // code of a boot sector
	mbr_expect(t, d, .None, {})
}

@(test)
mbr_follows_extended_ones :: proc(t: ^testing.T) {
	d := new(Mbr_Disk, context.temp_allocator)
	mbr_entry(d, 0, 0, 0x0C, 100, 100)
	mbr_entry(d, 0, 1, 0x0F, 10, 60) // its tables are at 10, 30 and 20
	mbr_entry(d, 10, 0, 0x07, 1, 5)
	mbr_entry(d, 10, 1, 0x05, 20, 10)
	mbr_entry(d, 30, 0, 0x0B, 2, 38) // up to its end
	mbr_entry(d, 30, 1, 0x05, 10, 10)
	mbr_entry(d, 20, 0, 0x07, 1, 2)
	mbr_expect(t, d, .Table, {{100, 199}, {11, 15}, {32, 69}, {21, 22}})
	mbr_entry(d, 20, 1, 0x05, 0, 10) // back to the first
	mbr_expect(t, d, .Table, {{100, 199}, {11, 15}, {32, 69}, {21, 22}})
	testing.expect_value(t, d.reads, 4)
	mbr_entry(d, 30, 0, 0x0B, 2, 39)
	mbr_expect(t, d, .Table, {{100, 199}, {11, 15}, {21, 22}}, 1)
	mbr_entry(d, 10, 1, 0x05, 60, 10) // behind it
	mbr_expect(t, d, .Table, {{100, 199}, {11, 15}}, 1)
	mbr_entry(d, 10, 1, 0x05, max(u32), 10)
	mbr_expect(t, d, .Table, {{100, 199}, {11, 15}}, 1)

	// As long as there are blocks: it ends all the same
	long := new(Mbr_Long, context.temp_allocator)
	l := new(mbr.Layout, context.temp_allocator)
	mbr.look(l, 1 << 32, proc "contextless" (user_ptr: rawptr, lba: u64, sector: ^[512]u8) -> bool {
		long := (^Mbr_Long)(user_ptr)
		long.reads += 1
		sector^ = {510 = 0x55, 511 = 0xAA}
		for i in 0 ..< 4 {
			type := u8(0x0F) if lba == 0 || i == 1 else 0x07
			(^[4]u32le)(&sector[446 + i * 16])^ = {0, u32le(type), u32le(1 + 2 * i) if lba == 0 else u32le(lba * 2), 1 << 30}
		}
		return true
	}, long)
	testing.expectf(t, long.reads <= 1 + mbr.LINKS_MOST && l.count <= mbr.RANGES_MOST, "%d reads, %d found", long.reads, l.count)
}

Mbr_Long :: struct {
	reads: int,
}

@(test)
mbr_knows_volumes :: proc(t: ^testing.T) {
	d := new(Mbr_Disk, context.temp_allocator)
	whole := []mbr.Range{{0, MBR_BLOCKS - 1}}
	boot := fat_boot_sector()
	boot.jump = {0xEB, 0x58, 0x90}
	copy(d.sectors[0][:], slice.bytes_from_ptr(&boot, size_of(boot)))
	mbr_expect(t, d, .Volume, whole)
	mbr_entry(d, 0, 0, 0x0C, 100, 100) // code of it that looks like this
	mbr_expect(t, d, .Volume, whole)
	d.sectors[0][17] = 0xE0 // FAT16 has its root there, but not without a table
	d.sectors[0][446] = 0x12
	mbr_expect(t, d, .None, {})

	for size in ([]Fat_Size{{clusters = 2847, sector = 512, spc = 1, root = 224}, {clusters = 60000, sector = 512, spc = 4, root = 512}, {clusters = 5000, sector = 4096, spc = 1, root = 512}}) {
		boot = fat_small_boot(size)
		copy(d.sectors[0][:], slice.bytes_from_ptr(&boot, size_of(boot)))
		mbr_expect(t, d, .Volume, whole)
		mbr_entry(d, 0, 0, 0x06, 100, 100)
		mbr_expect(t, d, .Volume, whole)
		// The same bytes in front of a table, without what a volume begins with
		d.sectors[0][0] = 0x33
		mbr_expect(t, d, .Table, {{100, 199}})
	}
	// Code to start a machine that leaves room for such numbers, and has none
	d.sectors[0] = {0 = 0xEB, 1 = 0x63, 2 = 0x90}
	mbr_entry(d, 0, 0, 0x06, 100, 100)
	mbr_expect(t, d, .Table, {{100, 199}})

	d.sectors[0] = {}
	copy(d.sectors[0][3:], "EXFAT   ")
	d.sectors[0][510], d.sectors[0][511] = 0x55, 0xAA
	mbr_expect(t, d, .Volume, whole)
	d.sectors[0][20] = 1
	mbr_expect(t, d, .None, {})
}

@(test)
mbr_takes_no_harm :: proc(t: ^testing.T) {
	d := new(Mbr_Disk)
	l := new(mbr.Layout)
	defer {
		free(d)
		free(l)
	}
	dice: Dice
	good, chained := 0, 0
	for round in 0 ..< 50_000 {
		d^ = {}
		mbr_entry(d, 0, 0, 0x0C, 100, 100)
		mbr_entry(d, 0, 1, 0x0F, 10, 54)
		mbr_entry(d, 10, 0, 0x07, 1, 5)
		mbr_entry(d, 10, 1, 0x05, 20, 10)
		mbr_entry(d, 30, 0, 0x0B, 2, 8)
		mbr_entry(d, 30, 1, 0x05, 10, 10)
		mbr_entry(d, 20, 0, 0x07, 1, 2)
		for block in ([]int{0, 10, 20, 30}) {
			damage(&dice, d.sectors[block][446:])
		}
		mbr.look(l, MBR_BLOCKS, mbr_read, d)
		testing.expectf(t, d.reads <= 1 + mbr.LINKS_MOST, "round %d: %d reads", round, d.reads)
		for r in l.ranges[:l.count] {
			testing.expectf(t, r.first >= 1 && r.first <= r.last && r.last < MBR_BLOCKS, "round %d: %v", round, r)
		}
		good += int(l.count > 0)
		chained += int(l.link_count > 1)
	}
	testing.expectf(t, good > 5000 && chained > 5000, "%d with partitions, %d with more than one table", good, chained)
}