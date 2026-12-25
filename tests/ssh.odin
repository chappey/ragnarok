package tests

import "core:strings"
import "core:testing"
import "lib:ssh"

// Whatever a key is called, its file is whole and leads back to the same key, or there is none.
@(test)
ssh_key_write_is_whole :: proc(t: ^testing.T) {
	key := ssh.key_new({0 = 7, 31 = 9})
	comment := strings.repeat("c", 2100, context.temp_allocator)
	bytes: [2048]u8
	longest := 0
	for count in 0 ..= 2100 {
		file := ssh.key_write(key, comment[:count], 0x12345678, bytes[:])
		if file == nil {
			continue
		}
		longest = count
		back, error := ssh.key_read(string(file))
		testing.expectf(t, error == .None && back == key, "%d bytes: %v", count, error)
	}
	testing.expect(t, longest >= 300 && longest < 2000)
}