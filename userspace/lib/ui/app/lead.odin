#+vet !unused-procedures
package app

import "lib:encoding/hex"
import "lib:ipc"
import "lib:strings"

/*
Leading the user to something outside of the program, for which it needs no right: an address of the web, which they see
and agree to before `browse` opens it, or a file or folder, which `files` shows. The program does not learn what comes of
it. Only right after a key or a click in the window, as with choose_open. Services 5.31, Security 3.35
*/

// False if it is no address of the web, is too long, or would not show as what it is. What is not ASCII is written as
// %XX, but not in the name of a host.
address_open :: proc "contextless" (address: string) -> bool {
	bytes: [ipc.LEAD_BYTES]u8
	count := 0
	for i in 0 ..< len(address) {
		c := address[i]
		coded := c <= ' ' || c > '~' || strings.contains_byte("\"<>\\^`{|}", c)
		if count + (3 if coded else 1) > len(bytes) {
			return false
		}
		if !coded {
			bytes[count] = c
			count += 1
			continue
		}
		bytes[count], bytes[count + 1], bytes[count + 2] = '%', hex.digit(c >> 4, true), hex.digit(c, true)
		count += 3
	}
	return ipc.lead(.Address, string(bytes[:count]))
}

// Shows a file or folder in `files`, by its path below what we were given or have taken with chosen_take. "": that itself
place_show :: proc {
	folder_show,
	files_show,
}

folder_show :: proc "contextless" (f: ^Folder, path := "") -> bool {
	bytes: [2 * ipc.PATH_BYTES_MOST + 24]u8
	count := len(folder_path(f, bytes[:]))
	if path != "" && f.root_count > 0 {
		count += copy(bytes[count:], "/")
	}
	count += copy(bytes[count:], path)
	return ipc.lead(.Place, string(bytes[:count]))
}

// The same by the connection of one of g_folders
files_show :: proc "contextless" (files: ^ipc.Files, path := "") -> bool {
	for &f in g_folders[:g_folder_count] {
		if &f.files == files {
			return folder_show(&f, path)
		}
	}
	return false
}