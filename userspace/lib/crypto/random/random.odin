#+vet !unused-procedures
/*
Random bytes for keys and nonces: ChaCha20 with a key seeded from RDRAND. Each batch replaces the key, so the state in memory
does not reveal earlier output. Services 12.6
*/
// [doc:services/12#12]
package random

import "base:intrinsics"
import "../cipher"
import "../hash"
import "../secret"

SEED_WORDS :: 8 // our choice: 512 bits from RDRAND, for a key of 256
TRIES_MOST :: 10 // our choice. Intel SDM vol. 1, 7.3.17.1 wants a limit, as a broken generator never answers

@(private)
KEY_BYTES :: size_of([8]u32)

// One block for the next key and the rest for the caller, sized as in https://blog.cr.yp.to/20170723-random.html
@(private)
BATCH_BYTES :: 768

@(private)
g_key: [8]u32
@(private)
g_is_seeded: bool

// False if the processor gives no random numbers. Then `into` must not be used: there is nothing else to seed from.
fill :: proc "contextless" (into: []u8) -> bool {
	if !g_is_seeded {
		seed() or_return
	}
	batch: [BATCH_BYTES]u8
	defer secret.wipe(&batch)
	for into := into; len(into) > 0; {
		batch = {}
		cipher.chacha_xor(&g_key, 0, {}, batch[:]) // the nonce can stay, as no key is used twice
		intrinsics.mem_copy_non_overlapping(&g_key, &batch, KEY_BYTES)
		into = into[copy(into, batch[KEY_BYTES:]):]
	}
	return true
}

// The time stamp counter does not count as entropy. It only gives two programs different keys if RDRAND is broken and repeats.
@(private)
seed :: proc "contextless" () -> bool {
	words: [SEED_WORDS + 1]u64
	defer secret.wipe(&words)
	for &word in words[:SEED_WORDS] {
		word = processor_random() or_return
	}
	words[SEED_WORDS] = u64(intrinsics.read_cycle_counter())
	h: hash.Sha256
	defer secret.wipe(&h)
	hash.sha256_begin(&h)
	hash.sha256_add(&h, ([^]u8)(&words)[:size_of(words)])
	g_key = transmute([8]u32)hash.sha256_end(&h)
	g_is_seeded = true
	return true
}

@(private, default_calling_convention = "none")
foreign _ {
	@(link_name = "llvm.x86.rdrand.64")
	rdrand_64 :: proc() -> (u64, u32) ---
}

// [spec:amd64-apm] vol. 3, RDRAND. The kernel does not start without it.
@(private, enable_target_feature = "rdrnd")
processor_random :: proc "contextless" () -> (value: u64, ok: bool) {
	for _ in 0 ..< TRIES_MOST {
		if number, carry := rdrand_64(); carry != 0 {
			return number, true
		}
		intrinsics.cpu_relax()
	}
	return
}
