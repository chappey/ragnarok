/*
What a nugget that reads volumes and the kernel tell each other, in memory both can write at any time. Only the
one whose turn it is touches it: the kernel until it raises ASKED, the nugget until ANSWERED.
*/
package files_shared

// Handles of the nugget
ASKED    :: 1
ANSWERED :: 2

Step :: enum u32 {
	None,
	Open, // from the kernel: the file or directory at `path`
	Next, // the next entry of the open directory from the place `offset` on, which then is the place after it
	Read, // `count` bytes of the open file from `offset` on, into the start of `data`
	Create, // a file at `path`, in place of one that is there. No other question may come before its end
	Write, // add the first `count` bytes of `data` to it: FILE_BYTES, or less in the last piece
	Keep, // its end: from now on it is there. Or
	Forget, // everything is as it was
	Remove, // the file or empty directory at `path`
	Rename, // what is at `path`, to `name` in the same directory
	Make_Directory, // an empty one at `path`
	Disk, // from the nugget, any number of times: read these blocks into `data`, or write them, then ask again
	Done,
}

Error :: enum u32 {
	None,
	No_Volume, // the partition holds no volume that the nugget reads
	Not_Found, // or, after Next, the end of the directory
	Broken, // the disk failed or the volume is damaged
	Refused, // nothing can be written there or have that name
	Exists, // something has that name already
	Not_Empty,
	Full,
}

PATH_BYTES_MOST :: 1024 // our choice
NAME_BYTES_MOST :: 255 // UTF-8; a longer name is cut at a whole character when listed

FILE_BYTES   :: 64 * 1024 // where Read leaves the file
SECTOR_BYTES :: 4096 // the largest sector there is
DATA_BYTES   :: FILE_BYTES + 3 * SECTOR_BYTES // and three sectors that the nugget keeps

Shared :: struct #align (4096) {
	step:         Step,
	error:        Error,
	// The volume: what Open is asked about
	block_size:   u32,
	blocks:       u64,
	path_count:   u32,
	// Read; in the answer, count is what there was. Open and Next also use offset
	count:        u32,
	offset:       u64,
	// The answer to Open and Next; the name also goes into Rename
	size:         u64,
	is_directory: b32,
	name_count:   u32,
	// Disk
	disk_first:   u64, // blocks from the start of the partition
	disk_blocks:  u32,
	disk_into:    u32, // bytes from the start of data
	disk_ok:      b32,
	disk_write:   b32, // no blocks then mean: make what was written permanent
	date:         [6]u32, // for Create, in UTC: year, month, day, hour, minute, second

	path:         [PATH_BYTES_MOST]u8,
	name:         [NAME_BYTES_MOST]u8,
	data:         Data,
}
#assert(offset_of(Shared, data) == 4096)

// Aligned, so that a disk can write straight into it.
Data :: struct #align (4096) {
	bytes: [DATA_BYTES]u8,
}
