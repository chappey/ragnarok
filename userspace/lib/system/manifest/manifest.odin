#+vet !unused-procedures
/*
The list of the files that the system consists of, each with its hash, and one signature over all of it.
meta/ makes it, and init loads nothing from the boot volume that is not in it. Services 21
*/
// [doc:services/21#21]
package manifest

import "../../crypto/hash"
import "../../crypto/lms"
import "../../strings"

PATH :: "programs/manifest"
FILE_BYTES_MOST :: 32 * 1024 // our choice

// The file is a signature, and behind it these.
Entry :: struct {
	digest: [32]u8, // SHA-256 of the file
	path:   [64]u8, // from the top of the volume, with zeroes behind it
}
#assert(size_of(Entry) == 96)

// Returns the entries, if the holder of the key has signed them.
open :: proc "contextless" (file: []u8, key: ^lms.Public_Key) -> (entries: []Entry, ok: bool) {
	signed := lms.signature_bytes(key) or_return
	if len(file) <= signed || (len(file) - signed) % size_of(Entry) != 0 {
		return
	}
	body := file[signed:]
	lms.verify(key, body, file[:signed]) or_return
	return ([^]Entry)(raw_data(body))[:len(body) / size_of(Entry)], true
}

// Whether a file is in the list, as it is here.
check :: proc "contextless" (entries: []Entry, path: string, data: []u8) -> bool {
	for &entry in entries {
		length := min(len(path), len(entry.path) - 1)
		// Drivers 10.3 [doc:drivers#10]
		if entry.path[length] != 0 || !strings.equal_fold(string(entry.path[:length]), path) {
			continue
		}
		h: hash.Sha256
		hash.sha256_begin(&h)
		hash.sha256_add(&h, data)
		return hash.sha256_end(&h) == entry.digest
	}
	return false
}
