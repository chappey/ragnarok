package build

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strings"
import "core:time"
import "../../userspace/lib/system/manual"
import "../disk"
import "../host"

// The system volume: what is on it, and its image.

// Builds the whole system, and packs it.
system_build :: proc(o: Options, signs: bool, firmware := "") {
	key_path := KEY_FILE if signs else BUILD_KEY_FILE
	key := key_open(key_path)
	targets_build(o)
	image_build(&key, key_path, o, firmware_tree(firmware) if firmware != "" else nil)
}

// Packs what was built, unless that is what the image has already. `key` is the one that init was built with.
image_build :: proc(key: ^Signing_Key, key_path: string, o: Options, firmware: []disk.Node = nil) {
	began := time.tick_now()
	files := system_files(firmware, o)
	s: Sources
	parts: [dynamic]string
	append(&parts, string(hex.encode(host.read_file(PUBLIC_FILE))))
	nodes_name(files, "", &parts)
	inputs := digest_behind(&s, package_files(&s, "meta"), ..parts[:]) // how it is packed counts too
	STAMP :: host.CACHE_DIR + "/ragnarok.img.stamp"
	if !o.rebuild && stamp_fits(STAMP, inputs, {SYSTEM_IMAGE}) {
		fmt.printfln("  image   %s  up to date", SYSTEM_IMAGE)
		return
	}
	// Under another name first, so that nobody ever finds half of one.
	NEW :: SYSTEM_IMAGE + ".new"
	disk.write_image(NEW, system_sign(files, key, key_path))
	if err := os.rename(NEW, SYSTEM_IMAGE); err != nil {
		host.fail("cannot replace %s: %v (is it open?)", SYSTEM_IMAGE, err)
	}
	stamp_write(STAMP, inputs, {SYSTEM_IMAGE})
	fmt.printfln("  image   %s  [%.1fs]", SYSTEM_IMAGE, time.duration_seconds(time.tick_since(began)))
}

nodes_name :: proc(nodes: []disk.Node, folder: string, parts: ^[dynamic]string) {
	for node in nodes {
		path := fmt.tprintf("%s/%s", folder, node.name)
		if node.children != nil {
			nodes_name(node.children, path, parts)
			continue
		}
		digest := digest_of(node.data)
		append(parts, path, string(hex.encode(digest[:])))
	}
}

// All files of the volume that the machine starts from, but for their signed list: what is in base/ as it is, and what is
// made or lies elsewhere. `firmware` is for devices that have none of their own, or nil.
system_files :: proc(firmware: []disk.Node, o: Options) -> []disk.Node {
	programs: [dynamic]disk.Node
	for name in programs_of(o)[EMBEDDED:] {
		append(&programs, disk.Node{name = fmt.tprintf("%s.exe", name), data = host.read_file(program_exe(name))})
	}
	append(&programs,
		disk.Node{name = "font.ttf", data = host.read_file("userspace/lib/draw/font/JetBrainsMono-Regular.ttf")},
		disk.Node{name = "sans.ttf", data = host.read_file("userspace/lib/draw/font/LiberationSans-Regular.ttf")},
		disk.Node{name = "serif.ttf", data = host.read_file("userspace/lib/draw/font/LiberationSerif-Regular.ttf")},
		disk.Node{name = "sansbold.ttf", data = host.read_file("userspace/lib/draw/font/LiberationSans-Bold.ttf")},
		disk.Node{name = "serifbld.ttf", data = host.read_file("userspace/lib/draw/font/LiberationSerif-Bold.ttf")},
	)
	documents: [dynamic]disk.Node
	for name in manual.documents {
		append(&documents, disk.Node{name = fmt.tprintf("%s.md", strings.to_lower(name)), data = document_read(name)})
	}
	names: [dynamic]disk.Node
	for name in host.concat(programs_of(o), {KERNEL}) {
		append(&names, disk.Node{name = fmt.tprintf("%s.sym", name), data = host.read_file(symbols_path(name))})
	}
	tree: [dynamic]disk.Node
	append(&tree, disk.Node{name = "programs", children = programs[:]}) // first, for system_sign
	for node in folder_nodes("base") {
		if !is_license(node.name) { // which comes with the others
			append(&tree, node)
		}
	}
	append(&tree, disk.Node{name = "licenses", children = licenses_nodes()})
	append(&tree, disk.Node{name = "docs", children = documents[:]}, disk.Node{name = "man", children = pages_nodes(o)}, disk.Node{name = "symbols", children = names[:]})
	if firmware != nil {
		append(&tree, disk.Node{name = "firmware", children = firmware})
	}
	boot := slice.clone([]disk.Node{{name = "BOOTX64.EFI", data = host.read_file(EFI)}})
	append(&tree, disk.Node{name = "EFI", children = slice.clone([]disk.Node{{name = "BOOT", children = boot}})})
	return tree[:]
}

// Every LICENSE of the repository, called after its folder or what follows LICENSE-, as the terms of fonts and tables ask
// for: these are inside of our programs.
licenses_nodes :: proc() -> []disk.Node {
	add_below :: proc(folder: string, nodes: ^[dynamic]disk.Node) {
		infos, err := os.read_all_directory_by_path(folder, context.allocator)
		if err != nil {
			host.fail("cannot read %s: %v", folder, err)
		}
		slice.sort_by(infos, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
		for info in infos {
			path := fmt.tprintf("%s/%s", folder, info.name)
			if info.type == .Directory {
				add_below(path, nodes)
			} else if is_license(info.name) {
				about := strings.trim_prefix(info.name, "LICENSE-") if info.name != "LICENSE" else slashpath.base(folder, false)
				name := fmt.tprintf("%s.txt", strings.to_lower(about))
				for node in nodes {
					if node.name == name {
						host.fail("two licenses would be called %s: %s is one", name, path)
					}
				}
				append(nodes, disk.Node{name = name, data = host.read_file(path)})
			}
		}
	}
	nodes: [dynamic]disk.Node
	append(&nodes, disk.Node{name = "ragnarok.txt", data = host.read_file("LICENSE")})
	for folder in ([?]string{"base", "kernel", "userspace"}) {
		add_below(folder, &nodes)
	}
	return nodes[:]
}

is_license :: proc(name: string) -> bool {
	return name == "LICENSE" || strings.has_prefix(name, "LICENSE-")
}

// What is in a folder of this computer, by name, so that the same files give the same image.
folder_nodes :: proc(folder: string) -> []disk.Node {
	infos, err := os.read_all_directory_by_path(folder, context.allocator)
	if err != nil {
		host.fail("cannot read %s: %v", folder, err)
	}
	slice.sort_by(infos, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	nodes := make([]disk.Node, len(infos))
	for info, i in infos {
		path := fmt.tprintf("%s/%s", folder, info.name)
		nodes[i] = {name = info.name}
		if info.type == .Directory {
			nodes[i].children = folder_nodes(path)
		} else {
			nodes[i].data = host.read_file(path)
		}
	}
	return nodes
}

// Adds the signed list of all files to the programs.
system_sign :: proc(files: []disk.Node, key: ^Signing_Key, key_path: string) -> []disk.Node {
	tree := slice.clone(files)
	programs: [dynamic]disk.Node
	append(&programs, ..files[0].children)
	append(&programs, disk.Node{name = "manifest", data = manifest_make(key, key_path, files)})
	tree[0].children = programs[:]
	return tree
}
