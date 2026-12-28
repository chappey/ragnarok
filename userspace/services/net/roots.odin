package net

import "lib:crypto/certificate"

ROOTS_MOST :: 256 // our choice: twice what there are

// The authorities whose word we take for who a server is, made by `odin run meta/gen -- roots`. They are taken
// apart once.
roots :: proc "contextless" () -> []certificate.Root {
	@(static, rodata) list := #load("roots.bin")
	@(static) all: [ROOTS_MOST]certificate.Root
	@(static) count: int
	if count == 0 {
		rest := Reader{data = list}
		for len(rest.data) > 0 && count < len(all) {
			all[count] = {subject = take_sized(&rest, 2), key = take_sized(&rest, 2)}
			count += 1
		}
	}
	return all[:count]
}
