/*
What a nugget that reads volumes and the kernel tell each other, in memory both can write at any time. Only the
one whose turn it is touches it: the kernel until it raises ASKED, the nugget until ANSWERED.
*/
package files_shared

// Handles of the nugget
ASKED    :: 0
ANSWERED :: 1

Step :: enum u32 {
	None,
	Open, // from the kernel: the file or directory at `path`
	Next, // the next entry of the open directory
	Read, // `count` bytes of the open file from `offset` on, into the start of `data`
	Disk, // from the nugget, any number of times: read these blocks into `data`, then ask again
	Done,
}

Error :: enum u32 {
	None,
	No_Volume, // the partition holds no volume that the nugget reads
	Not_Found, // or, after Next, the end of the directory
	Broken, // the disk failed or the volume is damaged
}

PATH_BYTES_MOST :: 1024 // our choice
NAME_BYTES_MOST :: 255 // UTF-8; a longer name is cut at a whole character when listed

FILE_BYTES   :: 64 * 1024 // where Read leaves the file
SECTOR_BYTES :: 4096 // the largest sector there is
DATA_BYTES   :: FILE_BYTES + 2 * SECTOR_BYTES // and two sectors that the nugget keeps

Shared :: struct #align (4096) {
	step:         Step,
	error:        Error,
	// The volume: what Open is asked about
	block_size:   u32,
	blocks:       u64,
	path_count:   u32,
	// Read; in the answer, count is what there was
	count:        u32,
	offset:       u64,
	// The answer to Open and Next
	size:         u64,
	is_directory: b32,
	name_count:   u32,
	// Disk
	disk_first:   u64, // blocks from the start of the partition
	disk_blocks:  u32,
	disk_into:    u32, // bytes from the start of data
	disk_ok:      b32,

	path:         [PATH_BYTES_MOST]u8,
	name:         [NAME_BYTES_MOST]u8,
	data:         Data,
}
#assert(offset_of(Shared, data) == 4096)

// Aligned, so that a disk can write straight into it.
Data :: struct #align (4096) {
	bytes: [DATA_BYTES]u8,
}
