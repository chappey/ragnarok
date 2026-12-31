package wm

import "lib:ipc"
import "lib:ui"

// Says once what a disk warns of, for as long as this program runs and the disk is there. [doc:drivers#8] (8.9)
disks_look :: proc "contextless" () {
	@(static) told: [ipc.DISKS_MOST]bit_set[ipc.Disk_Advice]
	for &d, i in g_telemetry.disks {
		advice := ipc.disk_advice(&d)
		if d.block_size == 0 {
			told[i] = {}
		} else if advice != .None && advice not_in told[i] {
			told[i] += {advice}
			title := disk_title(u64(i))
			for &p, number in g_telemetry.partitions {
				if p.block_size != 0 && int(p.disk) == i { // by the first volume, as people know it
					title_volume(&title, u64(number))
					break
				}
			}
			tell(ui.phrase_text(&title), ipc.disk_advice_text(advice), failed = true)
		}
	}
}

// Says that a volume is there and not shown, as its files would else just be missing. [doc:services/02-init#2] (2.4)
volume_tell :: proc "contextless" (number: u32) {
	if number >= ipc.PARTITIONS_MOST {
		return
	}
	title := disk_title(u64(g_telemetry.partitions[number].disk))
	title_volume(&title, u64(number))
	tell(ui.phrase_text(&title), "cannot be read, so its files are not shown. Nothing on it was changed", failed = true)
}

@(private = "file")
disk_title :: proc "contextless" (disk: u64) -> (title: ui.Phrase) {
	ui.phrase_add(&title, "Disk ")
	ui.phrase_number(&title, disk)
	return
}

@(private = "file")
title_volume :: proc "contextless" (title: ^ui.Phrase, number: u64) {
	ui.phrase_add(title, ", ")
	ui.phrase_number(title, number)
	ui.phrase_add(title, ":/")
}
