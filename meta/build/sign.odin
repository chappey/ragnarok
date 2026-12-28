package build

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "../../userspace/lib/crypto/hash"
import "../../userspace/lib/crypto/lms"
import "../../userspace/lib/system/manifest"
import "../disk"
import "../host"

// Signs the files of the system. One key is for the builds of this computer: init has its public half in it, so a new key
// each time would mean a new kernel each time. It has 32 signatures, and then there is another. The key that stays is for
// machines that take a new system later. A leaf that has signed two messages lets anybody sign a third, so the file says
// which leaves are used up before one is. NIST SP 800-208, 8.1; Services 21

KEY_NAME    :: "lms.key"
KEY_FILE    :: "build/" + KEY_NAME
KEY_NEXT    :: ".new" // behind its path: made by whoever takes a leaf, so there is only one at a time
BUILD_KEY_FILE :: host.CACHE_DIR + "/build.key"
PUBLIC_FILE :: host.CACHE_DIR + "/lms.pub" // for init

Signing_Key :: struct #packed {
	public: lms.Public_Key, // its root is worked out from the rest
	seed:   [lms.N]u8,
	leaf:   u32be, // the first that has not signed
}

key_generate :: proc(tree_type: u32be) -> (key: Signing_Key) {
	key.public = {tree_type = tree_type, ots_type = lms.OTS_W4}
	crypto.rand_bytes(key.public.id[:])
	crypto.rand_bytes(key.seed[:])
	key.public.root = tree_make(&key)[1]
	return
}

// The key of this build: KEY_FILE or BUILD_KEY_FILE. Its public half goes to where init takes it from.
key_open :: proc(path: string) -> (key: Signing_Key) {
	if os.exists(path) {
		key = key_read(path)
	} else if path == KEY_FILE {
		host.fail("there is no %s; 'keygen' makes it", path)
	}
	if path == BUILD_KEY_FILE && (key == {} || key_is_used_up(&key)) {
		key = key_generate(lms.TREE_H5)
		key_write(key_lock(path), &key, path)
	}
	key_check_left(&key, path)
	host.write_file(PUBLIC_FILE, mem.ptr_to_bytes(&key.public))
	return
}

key_read :: proc(path: string) -> (key: Signing_Key) {
	data := host.read_file(path)
	if len(data) != size_of(key) {
		host.fail("%s is not a key", path)
	}
	copy(mem.ptr_to_bytes(&key), data)
	mem.zero_explicit(raw_data(data), len(data))
	if _, _, ok := lms.parameters(&key.public); !ok {
		host.fail("%s is not a key", path)
	}
	return
}

key_is_used_up :: proc(key: ^Signing_Key) -> bool {
	_, height, _ := lms.parameters(&key.public)
	return u32(key.leaf) >> height != 0
}

key_check_left :: proc(key: ^Signing_Key, path: string) {
	if key_is_used_up(key) {
		host.fail("all %d signatures of %s are used up; make another key", u32(key.leaf), path)
	}
}

// Makes a key that stays, for 1024 builds.
key_make :: proc() {
	if os.exists(KEY_FILE) {
		host.fail("%s is there already", KEY_FILE)
	}
	key := key_generate(lms.TREE_H10)
	key_write(key_lock(KEY_FILE), &key, KEY_FILE)
	fmt.printfln("Wrote %s. Keep it secret, and never bring back an older copy: that would sign twice with one leaf", KEY_FILE)
}

key_lock :: proc(path: string) -> ^os.File {
	next := strings.concatenate({path, KEY_NEXT})
	f, err := os.open(next, os.O_WRONLY | os.O_CREATE | os.O_EXCL, {.Read_User, .Write_User})
	if err != nil {
		host.fail("cannot make %s: %v. If no other build is running, delete it", next, err)
	}
	return f
}

// Replaces the key file in one step, once the new one is on the disk.
key_write :: proc(f: ^os.File, key: ^Signing_Key, path: string) {
	n, err := os.write(f, mem.ptr_to_bytes(key))
	if err == nil {
		err = os.sync(f)
	}
	if close := os.close(f); err == nil {
		err = close
	}
	if err == nil && n == size_of(key^) {
		err = os.rename(strings.concatenate({path, KEY_NEXT}), path)
	}
	if err != nil || n != size_of(key^) {
		host.fail("cannot write %s: %v", path, err)
	}
}

// Takes the next leaf. It counts as used from here on, whatever happens to the build.
leaf_take :: proc(key: ^Signing_Key, path: string) {
	f := key_lock(path)
	now := key_read(path)
	if now.public != key.public || key_is_used_up(&now) {
		os.close(f)
		os.remove(strings.concatenate({path, KEY_NEXT}))
		key_check_left(&now, path)
		host.fail("%s has changed during the build", path)
	}
	key^ = now
	now.leaf += 1
	key_write(f, &now, path)
}

// https://www.rfc-editor.org/rfc/rfc8554.html#appendix-A
secret :: proc(key: ^Signing_Key, leaf: u32, i: int) -> lms.Digest {
	step := [1]u8{0xFF}
	return lms.hash_of(&key.public.id, leaf, u16(i), step[:], key.seed[:])
}

// All nodes, the top at 1. https://www.rfc-editor.org/rfc/rfc8554.html#section-4.3 and 5.3
tree_make :: proc(key: ^Signing_Key) -> []lms.Digest {
	id := &key.public.id
	ots, height, _ := lms.parameters(&key.public)
	leaves := u32(1) << height
	tree := make([]lms.Digest, 2 * leaves)
	for leaf in 0 ..< leaves {
		ends: hash.Sha256
		lms.hash_begin(&ends, id, leaf, lms.OTS_PUBLIC)
		for i in 0 ..< ots.chains {
			end := lms.chain(id, leaf, i, 0, 1 << ots.width - 1, secret(key, leaf, i))
			hash.sha256_add(&ends, end[:])
		}
		public := hash.sha256_end(&ends)
		tree[leaves + leaf] = lms.hash_of(id, leaves + leaf, lms.LEAF, public[:])
	}
	for node := leaves - 1; node > 0; node -= 1 {
		tree[node] = lms.hash_of(id, node, lms.INNER, tree[2 * node][:], tree[2 * node + 1][:])
	}
	return tree
}

// Signs with the leaf that the key names. https://www.rfc-editor.org/rfc/rfc8554.html#section-4.5 and 5.4.1
sign :: proc(key: ^Signing_Key, message: []u8) -> []u8 {
	id, leaf := &key.public.id, u32(key.leaf)
	ots, height, _ := lms.parameters(&key.public)
	tree := tree_make(key)
	if tree[1] != key.public.root {
		host.fail("the signing key is damaged")
	}
	randomizer: lms.Digest
	crypto.rand_bytes(randomizer[:])
	digits := lms.message_digits(ots, id, leaf, randomizer[:], message)

	signature: [dynamic]u8
	number_add(&signature, key.leaf)
	number_add(&signature, key.public.ots_type)
	append(&signature, ..randomizer[:])
	for i in 0 ..< ots.chains {
		value := lms.chain(id, leaf, i, 0, lms.digit(&digits, i, ots.width), secret(key, leaf, i))
		append(&signature, ..value[:])
	}
	number_add(&signature, key.public.tree_type)
	for node := leaf | 1 << height; node > 1; node /= 2 {
		append(&signature, ..tree[node ~ 1][:])
	}
	return signature[:]
}

number_add :: proc(to: ^[dynamic]u8, number: u32be) {
	bytes := transmute([4]u8)number
	append(to, ..bytes[:])
}

// The list of all files below some folders of the image, signed. The key has done its work then.
manifest_make :: proc(key: ^Signing_Key, key_path: string, folders: []disk.Node) -> []u8 {
	entries: [dynamic]manifest.Entry
	entries_add(&entries, folders, "")
	body := mem.slice_to_bytes(entries[:])
	leaf_take(key, key_path)
	file: [dynamic]u8
	append(&file, ..sign(key, body))
	append(&file, ..body)
	mem.zero_explicit(&key.seed, size_of(key.seed))
	if _, ok := manifest.open(file[:], &key.public); !ok || len(file) > manifest.FILE_BYTES_MOST {
		host.fail("the list of files is not as init wants it")
	}
	return file[:]
}

entries_add :: proc(entries: ^[dynamic]manifest.Entry, nodes: []disk.Node, folder: string) {
	for node in nodes {
		path := fmt.tprintf("%s%s", folder, node.name)
		if node.children != nil {
			entries_add(entries, node.children, fmt.tprintf("%s/", path))
			continue
		}
		entry: manifest.Entry
		if len(path) >= len(entry.path) {
			host.fail("the path %s is too long for the list of files", path)
		}
		copy(entry.path[:], path)
		h: hash.Sha256
		hash.sha256_begin(&h)
		hash.sha256_add(&h, node.data)
		entry.digest = hash.sha256_end(&h)
		append(entries, entry)
	}
}
