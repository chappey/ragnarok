package meta

import "core:fmt"
import "core:os"
import "core:strings"
import "build"
import "host"
import self_test "self-test"
import "vm"

// The one harness: odin run meta -- <command>

MESH_NAME :: "mesh" // kept by clean

USAGE :: `Commands:
  build [<target>...] [--sign] [--firmware=<path>]
             build the kernel and a bootable disk image (the default), but only what has changed; or only some
             programs, or 'kernel', and no image
             All commands that build also take:
    --fast          compile without much optimizing: the whole system in a few seconds. It runs slower
    --release       optimize for speed, which is what they do if nothing is said, but for 'debug'
    --debug         for a debugger: lines in the kernel, and a build/programs/<name>.sym with them for each program
    -j<n>           compile so many at once, or --jobs=<n>; if not: one less than there are processors, up to 8
    --rebuild       build all of it anew, or --force
    --all           also the programs that are put away
  check      have the compiler look at everything, also at meta/ for Windows and Linux, without building
  later      list what the libraries leave out for now, and when it will be needed
  self-test  build the system, boot it on 1 core and on 8, and have it go through the scripts in meta/self-test
    --script=<name> [--cores=<n>]
                    only that one, with what was built last
  usb        make build/usb.img, to be written to a USB stick as it is; it has the system and a
             disk for files, and a machine that starts from it leaves its own disks alone
    --wifi-ssid=<name> [--wifi-pass-file=<path>]
                    the wireless network to connect to. With - the passphrase is asked for; --wifi-pass=<passphrase>
                    works too, but stays in the history of the shell
    --no-puppet-key leave out the key that lets this computer drive the machine. Without a network as well there is
                    nothing secret in the image, and both are set up on the screen of the machine
    --firmware=<path>
                    of the wireless card, if it is not at build/firmware/iwlwifi-8265-36.ucode
  usb --list show the disks on USB, and how to write the image to one; it never writes to any itself
  app <dir>  build the program in a folder, as build/programs/<name of the folder>.exe
  run        boot in QEMU, full screen (Ctrl+Alt+F toggles)
  debug      boot paused, waiting for a debugger on port 1234
             Behind these two:
    --rpc[=port]    let programs on this computer drive the machine, at 47110 or that port; auto finds a free one
    --files=<path>  use that disk instead of build/files.img, and make it if there is none
    --sign          sign with build/lms.key, so that 'meta/ota -- deploy' can replace the system in that machine
    --memory=<size> such as 256M or 4G. If not said, 2G
    --cores=<n>     if not 4
    --screens=<n>   monitors, or their sizes, such as 1920x1080+1024x768
    --no-net        no network card
    --gpu           a graphics card that draws in 3D, on the one of this computer
    --clock=<time>  what its clock says at the start, in UTC, such as 2026-03-29T00:59:30. With a network card it may
                    soon be set right again
    --disk=<name>[,size=64M][,volumes=ours+exfat+fat][,table=mbr][,free=<size>][,rate=<size>][,nvme][,warns=<n>]
                    one more disk on USB, up to 4, made for this machine only: with these volumes side by side, of
                    which only ours can be written to; with a file on those that leaves only so much free; and no
                    faster than so many bytes a second. One with warns= is on NVMe and says that it is ill: 1 no spare
                    blocks, 2 too hot, 4 failing, 8 takes no writes, 16 a cache without power
    --disk=<path>[,rate=<size>][,nvme]
                    a disk that is there. It is written to, or copied first with --ephemeral
             Behind run only:
    --ephemeral     run what was built last, and forget all that is written to the disks;
                    any number of these can run at once, each with a port of its own
    --forward=<port>
                    let programs on this computer connect to that port of the machine
    --headless      no window and no sound; COM1 is here, where 'halt' powers off
  keygen     make the signing key that stays, build/lms.key: for 'usb', 'deploy' and --sign. All else is
             signed with a key for just that build, as this one has only 1024 signatures
  clean      delete all in build/ but the keys, the firmware and files.img
  --reset-files
             delete build/files.img WITH ALL FILES ON IT, and make a new, empty one

Other tools:
  odin run meta/ota -- help   remote RPC, pairing, OTA deploy, and mesh networking
  odin run meta/gen -- help   one-time table generators (roots, unicode, zones, names, euc-kr, big5, jis)
`

main :: proc() {
	context.allocator = context.temp_allocator // short-lived process: never free
	if err := os.set_working_directory(#directory + "/.."); err != nil {
		host.fail("cannot enter the repository root: %v", err)
	}
	os.make_directory_all(host.CACHE_DIR)
	os.make_directory_all(build.PROGRAMS_DIR)
	host.g_own_path = host.step_aside()

	command := os.args[1] if len(os.args) > 1 else "build"
	rest := os.args[min(len(os.args), 2):]
	switch command {
	case "build":
		build_command(rest)
	case "--reset-files":
		vm.files_image_reset()
	case "usb":
		build.usb_image_make(rest)
	case "app":
		build.app_build(rest)
	case "run":
		o := vm.options_read(rest)
		vm.run(o, vm.headless(o) if o.headless else vm.window(o, {"-full-screen", "-serial", "none"}))
	case "debug":
		vm.debug(vm.options_read(rest, builds = true, profile = .Debug))
	case "check":
		build.check(rest)
	case "later":
		build.later_list()
	case "self-test":
		self_test.self_test(rest)
	case "keygen":
		build.key_make()
	case "clean":
		clean()
	case "help":
		fmt.print(USAGE)
	case:
		host.fail("unknown command '%s'. 'help' lists them", command)
	}
}

build_command :: proc(args: []string) {
	o, rest := build.options_take(args)
	signs := false
	firmware := ""
	targets: [dynamic]string
	for arg in rest {
		name, value := host.option_split(arg)
		switch {
		case arg == "--sign":                     signs = true
		case name == "--firmware" && value != "": firmware = value
		case strings.has_prefix(arg, "-"):        host.fail("unknown option '%s'. 'help' lists them", arg)
		case:                                     append(&targets, arg)
		}
	}
	if len(targets) > 0 {
		if signs || firmware != "" {
			host.fail("--sign and --firmware are for the image, which has all targets in it")
		}
		build.targets_build(o, targets[:])
		fmt.printfln("%s is as it was; 'build' without names packs it", build.SYSTEM_IMAGE)
		return
	}
	build.system_build(o, signs, firmware)
}

clean :: proc() {
	files, err := os.read_all_directory_by_path(host.BUILD_DIR, context.allocator)
	for file in files {
		if err != nil {
			break
		}
		switch {
		case file.name == build.KEY_NAME, file.name == build.PUPPET_NAME, file.name == MESH_NAME, file.name == "firmware",
			file.name == "files.img":
			continue
		case file.name == "cache":
			cached, cache_err := os.read_all_directory_by_path(file.fullpath, context.allocator)
			err = cache_err
			for entry in cached {
				if err == nil && !strings.has_prefix(entry.name, "meta-") { // this program, perhaps
					err = os.remove_all(entry.fullpath)
				}
			}
		case:
			err = os.remove_all(file.fullpath)
		}
	}
	if err != nil {
		host.fail("cannot clean build: %v", err)
	}
}
