package net

import "lib:crypto/certificate"

ROOTS_MOST :: 256 // our choice: twice what there are

// The authorities whose word we take for who a server is, made by `odin run tools -- roots`.
roots :: proc "contextless" () -> []certificate.Root {
	@(static, rodata) list := #load("roots.bin")
	@(static) all: [ROOTS_MOST]certificate.Root
	@(static) count: int
	rest := Reader{data = list}
	for count == 0 || (len(rest.data) > 0 && len(rest.data) < len(list)) {
		if count == len(all) {
			break
		}
		all[count] = {subject = take_sized(&rest, 2), key = take_sized(&rest, 2)}
		count += 1
	}
	return all[:count]
}
