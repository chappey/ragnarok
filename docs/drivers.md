# Drivers

What the packages that talk to devices owe each other. Code cites this page like a specification: `// Drivers 2.3`. The shape of the whole kernel is in [architecture.md](architecture.md), and memory and data structures are in [foundations.md](foundations.md).

## 1 Every driver

- **1.1** A driver finds its own devices through `pci` and starts each of them in `init`. A device that fails to start is logged and skipped; the boot goes on.
- **1.2** It hands what it found to the package that owns the kind of device: disks to `block`, USB devices to `usb`. Nobody asks a driver what it has.
- **1.3** Storage comes from the boot arena, sized by what the device reports, within a named limit.
- **1.4** It waits with a `thread.Signal` and a deadline; the interrupt raises it. Foundations 11 Only a wait of microseconds may spin.

## 2 USB

Three packages, each with one job. Reports flow down this list and nothing flows back up but calls through `Host`.

| Package | Knows | Does not know |
|---|---|---|
| `xhci` | Rings, slots, contexts, doorbells | What a descriptor or a keyboard is |
| `usb` | Descriptors, requests, hubs, HID | Which controller carries a transfer |
| `input` | Keys and pointer motion | USB |

- **2.1 Host:** `usb` defines `Host`, a table of procedures that a controller driver fills in: look at and reset a port, address a device, carry transfers, ask for reports, and let go of a device. `xhci` imports `usb`, as `nvme` imports `block`.
- **2.2 Ports:** one thread looks at every port that reports a change, of controllers and hubs alike. It ends the device that left, waits for the connection to settle, and starts the new one. A device that fails twice is left alone until it is unplugged. Up to five hubs may follow each other, as USB allows.
- **2.3 Transfers:** control and bulk transfers wait for their answer. One runs at a time for each device, and never on the thread that handles reports. Bulk data stays inside one 64 KiB block of memory. After a bulk transfer that is not `Done`, `bulk_reset` comes before the next. If no answer comes, the endpoint is stopped and only that transfer is lost.
- **2.4 Reports** do not wait. The controller driver calls `usb.report_arrived` for each finished one; the class driver reads it, pushes events to `input` and asks for the next.
- **2.5 Trust:** a descriptor is read with `Reader`. A length that does not fit ends the parse of that device and no other.
- **2.6 Leaving:** first all transfers of the device fail and its held keys are let go, then its disks leave `block`, then the controller frees the slot. Only then is its memory used again.
- **2.7 Memory:** each device has one arena (Foundations 1.1) for its rings, buffers and drivers. The number of devices is fixed at boot.

## 3 Input

- **3.1 Event:** a key going down or up, a button going down or up, or relative motion. Keys are named by their HID usage, so no layout is baked into a driver.
- **3.2 Queue:** one `Ring` for all devices. When it is full the new event is lost.
- **3.3 Text:** turning keys into characters is a separate step for whoever wants text, and holds the state of the modifiers. It is in `nuggets/keys`, for the monitor and programs alike.
- **3.4 Reader:** one thread, which passes everything to the desktop (Nuggets 10). Without a screen the monitor reads it.

## 4 Screen

- **4.1 Mode:** the one the firmware chose. It is the display's own on any current machine.
- **4.2 Cells:** the console is a grid of characters with a foreground and a background color. Its size follows from the resolution: glyphs are scaled by the height divided by 600, rounded, and at least by 1. With a desktop the grid is as large as the monitor's window (Nuggets 10.7).
- **4.3 Drawing:** each cell remembers what is on the screen, and a flush draws only the cells that differ. The framebuffer is written and never read: it is write-combining, so a read is very slow.
- **4.4 Panic:** the panic screen prints through the same console, and must work with whatever state the console was in.

## 5 Partitions

- **5.1** `block` reads the GUID Partition Table of a disk once, when the disk is registered. A partition keeps its number until its disk leaves.
- **5.2** A table counts only if its signature, its sizes and both of its checksums are right. If the first copy is bad, the copy at the end of the disk is tried.
- **5.3** A partition must lie inside its disk and within the usable range the table states, or it is skipped.
- **5.4** Nothing is written, not even to repair a bad copy.
- **5.5** Disks come and go, so everyone but the drivers holds a `Disk` handle (Foundations 4.1). A read through an old one fails. A disk leaves only after its last read has returned.

## 6 USB storage

- **6.1** Bulk-Only Transport with transparent SCSI commands, one command at a time. A disk goes to `block` like any other.
- **6.2** The only commands sent are those that ask and those that read. None that writes, formats or ejects is in the source.
- **6.3** Every answer is checked: signature, tag, residue. A stall that cuts the data short is cleared and the status read; after a bad answer or none, the device gets the reset recovery its specification describes. A command that fails is tried once more.
- **6.4** A unit that is not ready, such as a card reader without a card, is asked again every second and holds up nothing else.

## 7 HID reports

- **7.1** A device's report descriptor says where its keys, buttons and axes are. It is read once, into a small table of fields; a report is then a walk over that table.
- **7.2** This replaces the boot protocol wherever the descriptor makes sense. The boot protocol remains for a boot device whose descriptor does not.
- **7.3** Understood: the keyboard page as an array or as single bits, buttons, relative X and Y, and the wheel. Everything else is skipped by its size.
- **7.4** Nothing in a descriptor is trusted: sizes, counts, nesting and offsets have limits, and a field that would lie outside the largest report is dropped.

## 8 NVMe queues

- **8.1** Each core has a pair of queues with its own interrupt vector, sent to that core. With fewer pairs than cores, cores share them.
- **8.2** Several threads may read at once. Each command has a slot with the signal its thread waits for. The interrupt raises the signal of its pair, where one of the waiting threads listens; whoever finds completions hands them out, and the one that listens passes that on when it leaves.
- **8.3** Data goes straight to the caller's buffer if that is aligned for the device, and over a bounce buffer if not. Requests are split at the controller's largest transfer.
- **8.4** A command that does not finish in time takes its disk out of use. The controller is stopped first, and only then do its readers get their buffers back, as it could still write to them.

## 9 Audio

- **9.1** `audio` owns the output: one stream of 48 kHz, 16 bit stereo, taken from a ring of samples that one thread fills. With no samples there is silence, never an old buffer.
- **9.2** `hda` looks at every HD Audio controller that has a codec, finds the path from an output pin to a converter by walking the widgets, and unmutes that path. One pin of one controller plays; which follows from the pins' default configuration: analog and connected, speakers, then line out, then headphones.
- **9.3** The walk has limits, as the graph comes from the device and may have loops.
- **9.4** The monitor command `tone` plays a quiet note for a second.

## 10 FAT32 and exFAT

- **10.1** `fat` is a nugget (Foundations 13) that reads FAT32 and never writes. It asks the kernel for blocks, and gets only those of the partition it was asked about.
- **10.2** Everything in the volume is untrusted. A chain ends at a cluster outside the volume, and after as many clusters as the volume has, so a loop ends too.
- **10.3** Names are matched without regard to case, long and short. Characters that are not ASCII are shown as `?`.
- **10.4** One file or directory is open at a time. A file is read at any offset into the shared memory. The last sector of the allocation table is kept, nothing else is cached.
- **10.5** `exfat` does the same for exFAT, and shows names as UTF-8. If the main boot region is damaged it uses the backup.
- **10.6** The monitor commands `ls` and `cat` take a partition number and a path. A space in a path is typed as `*`, which no name may hold.

## 11 Network card

- **11.1** `virtio_net` drives the first virtio network card. It moves whole frames, knows no protocol, and turns on nothing the card offers beyond its MAC address and going through the IOMMU (12).
- **11.2** The frames lie in memory shared with the network nugget (Nuggets 8), 64 slots for each direction, and the card reads and writes them there. Nothing is copied. The queues themselves are the kernel's, so the nugget cannot point the card anywhere.
- **11.3** Two rings of slots connect them, one for each direction. The kernel keeps its own counts and its own list of which slots the card has. A count that the nugget wrote is only believed if it lies between them, and a length only if a frame can have it.
- **11.4** One thread moves frames both ways. The card's interrupt and the nugget raise the same signal.
- **11.5** The monitor commands `net`, `ping` and `wget` put a question to the nugget and print its answer, up to 64 KiB of it.

## 12 Memory for devices

- **12.1** With an AMD IOMMU a device reaches only the pages that its driver allowed, and the kernel says so in the log when it tries another. A device without a driver reaches nothing. Addresses stay the physical ones.
- **12.2** A driver takes its device's memory from `pci.dma_push`, or allows whole pages of others with `pci.dma_allow`. Both work only during boot, and nothing is ever taken back.
- **12.3** What a device can write to is never believed: no pointer, length or index of ours lies there. The state of a USB device is therefore apart from its buffers.
- **12.4** A disk writes straight into memory that was shared with it by `block.buffer_allow`. Any other buffer is filled by the processor, from a page of the driver's own.
- **12.5** Without an IOMMU everything works the same, and a device can reach all memory. The log says so.
- **12.6** Left out: Intel's IOMMU, more than one, devices that speak in another's name, and interrupts, which any device may still send to any vector.

## 13 Writing to disks

- **13.1** The kernel writes only to partitions of its own type, 211EF76E-3128-47EE-8C92-6CD72A222131. No other system makes one, so a disk of anybody else's is safe whatever goes wrong. The check is in `block.write`, the only way to a disk's write command, and is made anew for every write.
- **13.2** Only NVMe disks can be written to. A write of no blocks is a flush: what was written before it survives a power cut.
- **13.3** `odin run tools -- run` makes such a disk, `files.img`, with an empty exFAT volume, if there is none. It is never made anew, so what was saved stays.
- **13.4** The monitor command `wget` saves to a file if it gets a partition and a path. The file is there once all of it has arrived.
