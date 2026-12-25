package wm

import "lib:ipc"
import "lib:ui"

// Says once what a disk warns of, for as long as this program runs and the disk is there. Drivers 8.9
disks_look :: proc "contextless" () {
	@(static) told: [ipc.DISKS_MOST]bit_set[ipc.Disk_Advice]
	for &d, i in g_telemetry.disks {
		advice := ipc.disk_advice(d.health)
		if d.block_size == 0 {
			told[i] = {}
		} else if advice != .None && advice not_in told[i] {
			told[i] += {advice}
			title: ui.Phrase
			ui.phrase_add(&title, "Disk ")
			ui.phrase_number(&title, u64(i))
			for &p, number in g_telemetry.partitions {
				if p.block_size != 0 && int(p.disk) == i { // by the first volume, as people know it
					ui.phrase_add(&title, ", ")
					ui.phrase_number(&title, u64(number))
					ui.phrase_add(&title, ":/")
					break
				}
			}
			tell(ui.phrase_text(&title), ipc.disk_advice_text(advice), failed = true)
		}
	}
}
