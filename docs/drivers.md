# Drivers

What the packages that talk to devices owe each other. Code cites this page like a specification: `// Drivers 2.3`. The shape of the whole kernel is in [architecture.md](architecture.md), and memory and data structures are in [foundations.md](foundations.md).

## 1 Every driver

- **1.1** A driver finds its own devices through `pci` and starts each of them in `init`. A device that fails to start is logged and skipped; the boot goes on. The virtio drivers have no `init`: `kernel` calls `open`, and they take the first device of their kind.
- **1.2** It hands what it found to the package that owns the kind of device: disks to `block`, USB devices to `usb`. Nobody asks a driver what it has, except whether a virtio device is there (`is_there`).
- **1.3** Storage comes from the boot arena, sized by what the device reports, within a named limit.
- **1.4** It waits with a `thread.Event` and a deadline; the interrupt raises it (Foundations 11). Only a wait that normally takes microseconds may spin, such as a handshake with a register, and it has a limit too.

## 2 USB

Three packages, each with one job. Reports flow down this list and nothing flows back up but calls through `Host`.

| Package | Knows | Does not know |
|---|---|---|
| `xhci` | Rings, slots, contexts, doorbells | What a descriptor or a keyboard is |
| `usb` | Descriptors, requests, hubs, HID, disks | Which controller carries a transfer |
| `input` | Keys and pointer motion | USB |

- **2.1 Host:** `usb` defines `Host`, a table of procedures that a controller driver fills in: look at and reset a port, address a device, carry transfers, ask for reports, and let go of a device. `xhci` imports `usb`, as `nvme` imports `block`.
- **2.2 Ports:** one thread looks at every port that reports a change, of controllers and hubs alike. It ends the device that left, waits for the connection to settle, and starts the new one. A device that fails twice is left alone until it is unplugged. Up to five hubs may follow each other, as USB allows.
- **2.3 Transfers:** control and bulk transfers wait for their response. One runs at a time for each device, and never on the thread that handles reports. Bulk data stays inside one 64 KiB block of memory. After a bulk transfer that is not `Done`, `bulk_reset` comes before the next. If none comes in five seconds, the endpoint is stopped, moved past that transfer and used again, so only that one is lost. A disk command is then tried once more.
- **2.4 Reports** do not wait. The controller driver calls `usb.report_arrived` for each finished one; the class driver reads it, pushes events to `input` and asks for the next. Two are always asked for. If the news of one is lost, the news of the next names a later place in the ring, and both are read then. An idle keyboard says nothing, so nothing else could tell.
- **2.5 Trust:** a descriptor is read with `Reader`. A length that does not fit ends the parse of that device and no other.
- **2.6 Leaving:** first all transfers of the device fail and its held keys are let go, then its disks leave `block`, then the controller frees the slot. Only then is its memory used again.
- **2.7 Memory:** each device has two arenas (Foundations 1.1): one for rings and buffers, which the controller can write to, and one for its drivers (12.3). The number of devices is fixed at boot.
- **2.8 Commands** to the controller run one at a time, and each response names its command. If none comes in five seconds, the command is aborted and the ring goes on behind it. One that comes later matches nothing. A device that could not be started because of that is reset and started once more.

## 3 Input

- **3.1 Event:** a key going down or up, a button going down or up, relative motion, or lines of the wheel. Keys are named by their HID usage, so no layout is baked into a driver.
- **3.2 Queue:** one `Ring` for all devices. When it is full the new event is lost.
- **3.3 Text:** turning keys into characters is a separate step for whoever wants text, and holds the state of the modifiers. It is in `userspace/lib/keys`, for all programs that take text.
- **3.4 Reader:** one thread, which passes everything to the window manager (Kernel ABI 6).

## 4 Display

- **4.1 Two ways:** `virtio_gpu` drives the first virtio graphics card, without 3D. On any other machine the screen is the framebuffer of the firmware, in the mode that it chose.
- **4.2 Pictures:** the card has a copy of the picture. It gets all parts that are new, and only then is told to show them. The picture lies in one piece of memory for at most 3840 by 2160 pixels, or an eighth of the free RAM if that is less, that is kept from the start: so a new size needs no new memory. The old copy stays on the screen until the one with the new size is complete.
- **4.3 Size:** when the window on the host gets another size, the card interrupts and the kernel asks for it. The program that draws decides when to follow (Kernel ABI 6.3).
- **4.4 Pointer:** the card draws it above the picture. It has a queue of its own in the card. One thread sends both, so a move waits at most for the picture that is on its way. To hide it the card is told of no image. An empty one looks the same, but QEMU then takes the pointer for one that is shown, and lets the mouse of the host run into the edge of its screen.
- **4.5 No response:** a card that does not respond for two seconds is reset and not used again.
- **4.6 Cells:** the console is a grid of characters with a foreground and a background color. Its size follows from the resolution: glyphs are scaled by the height divided by 600, rounded, and at least by 1. It is there for a panic; otherwise the window manager has the screen.
- **4.7 Drawing:** the framebuffer is written and never read: it is write-combining, so a read is very slow.
- **4.8 Panic:** the panic screen prints through it, over whatever a program has drawn. A graphics card is reset first, which gives the screen back to the framebuffer.

## 5 Partitions

- **5.1** `block` reads the GUID Partition Table of a disk once, when the disk is registered. A partition keeps its number until its disk leaves.
- **5.2** A table counts only if its signature, its sizes and both of its checksums are right. If the first copy is bad, the copy at the end of the disk is tried.
- **5.3** A partition must lie inside its disk and within the usable range the table states, or it is skipped.
- **5.4** Nothing is written, not even to repair a bad copy.
- **5.5** Disks come and go, so everyone but the drivers holds a `Disk` handle (Foundations 4.1). A read through an old one fails. A disk leaves only after its last read has returned.

## 6 USB storage

- **6.1** Bulk-Only Transport with transparent SCSI commands, one command at a time. A disk goes to `block` like any other.
- **6.2** The only commands sent are those that ask, read, write and flush. None that formats or ejects is in the source. A write gets here only through `block.write`, so only on a partition of our own type (13).
- **6.3** Every response is checked: signature, tag, residue. A stall that cuts the data short is cleared and the status read; after a bad response or none, the device gets the reset recovery its specification describes. A command that fails is tried once more.
- **6.4** A unit that is not ready, such as a card reader without a card, is asked again every second and holds up nothing else.

## 7 HID reports

- **7.1** A device's report descriptor says where its keys, buttons and axes are. It is read once, into a small table of fields; a report is then a walk over that table.
- **7.2** This replaces the boot protocol wherever the descriptor makes sense. The boot protocol remains for a boot device whose descriptor does not.
- **7.3** Understood: the keyboard page as an array or as single bits, buttons, relative X and Y, and the wheel. Everything else is skipped by its size.
- **7.4** Nothing in a descriptor is trusted: sizes, counts, nesting and offsets have limits, and a field that would lie outside the largest report is dropped.

## 8 NVMe queues

- **8.1** Each core has a pair of queues with its own interrupt vector, sent to that core. With fewer pairs than cores, cores share them.
- **8.2** Several threads may read at once. Each command has a slot with the event its thread waits for. The interrupt raises the event of its pair, where one of the waiting threads listens; whoever finds completions hands them out, and the one that listens passes that on when it leaves.
- **8.3** Data goes straight to the caller's buffer if that is aligned for the device, and through a page of the driver if not, or if the device may not reach it (12.4). Requests are split at the controller's largest transfer.
- **8.4** If a command does not finish within 30 seconds, its controller is reset. One thread does that while the others wait. It lets nobody submit anything more, clears `CC.EN` and waits until the controller says that it has stopped. Only then do the threads get their buffers back, as it could still write to them. Then the controller starts again, with the same memory for its queues.
- **8.5** A command that a reset has ended runs once more, and fails if that ends in a reset too. A write may so reach the disk twice, which changes nothing, as its thread still waits. We assume that a reset loses nothing that was written before: NVMe names no such loss.
- **8.6** After three resets without a command that succeeded, or if the controller does not stop, its disk is out of use, and every command fails at once. It is then no longer allowed to reach memory (Bus Master in its PCI command register). For a controller that does not stop this is all there is, and QEMU cannot show whether it is enough: there a controller always stops.

## 9 Audio

- **9.1** `audio` owns the output: one stream of 48 kHz, 16 bit stereo, taken from a ring of samples that the sound service fills (Services 6). With no samples there is silence, never an old buffer.
- **9.2** `hda` looks at every HD Audio controller that has a codec, finds the path from an output pin to a converter by walking the widgets, and unmutes that path. One pin of one controller plays; which follows from the pins' default configuration: analog and connected, speakers, then line out, then headphones.
- **9.3** The walk has limits, as the graph comes from the device and may have loops.

## 10 FAT32 and exFAT

- **10.1** `fat` is a program that reads FAT32 and never writes. It asks the kernel for blocks, and gets only those of its partition (Kernel ABI 6.2).
- **10.2** Everything in the volume is untrusted. A chain ends at a cluster outside the volume, and after as many clusters as the volume has, so a loop ends too.
- **10.3** Names are matched without regard to case, long and short.
- **10.4** Each client has one file or directory open (Services 3), and reads it at any offset. The last sector of the allocation table and that of the folder being listed are kept, nothing else is cached.
- **10.5** `exfat` reads exFAT in the same way, shows names as UTF-8, and also writes (Services 3.3 to 3.5). If the main boot region is damaged it uses the backup, and writes nothing. A folder whose length is no whole number of clusters is damaged, and nothing is made in it.

## 11 Network card

- **11.1** `virtio_net` drives the first virtio network card. It moves whole frames, knows no protocol, and turns on nothing the card offers beyond its MAC address and going through the IOMMU (12).
- **11.2** The frames lie in memory shared with the network service (Services 4), 64 slots for each direction, and the card reads and writes them there. Nothing is copied. The queues themselves are the kernel's, so the service cannot point the card anywhere.
- **11.3** Two rings of slots connect them, one for each direction. The kernel keeps its own counts and its own list of which slots the card has. A count that the service wrote is only believed if it lies between them, and a length only if a frame can have it.
- **11.4** One thread moves frames both ways. The card's interrupt and the service raise the same event.

## 12 Memory for devices

- **12.1** With an AMD IOMMU a device reaches only the pages that its driver allowed, and the kernel says so in the log when it tries another. If more is tried than the IOMMU can note, the rest of that burst is lost and the log goes on. A device without a driver reaches nothing. Addresses stay the physical ones.
- **12.2** A driver takes its device's memory from `pci.dma_push`, or allows whole pages of others with `pci.dma_allow`. Both work only during boot, and nothing is ever taken back.
- **12.3** What a device can write to is never believed: no pointer, length or index of ours lies there. The state of a USB device is therefore apart from its buffers.
- **12.4** An NVMe disk writes straight into memory that `block.buffer_allow` shared with it. A USB disk always goes through the driver's own buffer, and so does any other memory with NVMe.
- **12.5** Without an IOMMU everything works the same, and a device can reach all memory. The log says so.
- **12.6** Left out: Intel's IOMMU, more than one, devices that speak in another's name, and interrupts, which any device may still send to any vector.

## 13 Writing to disks

- **13.1** The kernel writes only to partitions of its own type, 211EF76E-3128-47EE-8C92-6CD72A222131. No other system makes one, so a disk of anybody else's is safe whatever goes wrong. The check is in `block.write`, the only way to a disk's write command, and is made anew for every write.
- **13.2** NVMe and USB disks can be written to. A write of no blocks is a flush: what was written before it survives a power cut.
- **13.3** `odin run meta -- run` makes such a disk, `build/files.img`, with an empty exFAT volume, if there is none. It is never made anew (even by `clean`), so what was saved stays. `--files=<path>` takes another disk instead.
- **13.4** With `--ephemeral` QEMU keeps all that is written in a file of its own, in `build/vm-<process>/`, and the harness deletes that folder when the machine ends. The disk stays as it was, so any number of machines can start from one. Without `--files` that is `build/empty.img`, which is made once. The disk of the system is opened like that always.

## 14 Channel to the host

- **14.1** `virtio_console` drives the first virtio console, if whoever runs the machine attached one. It moves bytes, knows no protocol, and wants nothing the device offers: one port, no size, no early output. Other ports of the same device stay closed.
- **14.2** Each direction is a ring of 64 KiB in memory shared with one program, and the device reads and writes it there. Nothing is copied.
- **14.3** The device has at most one piece of each ring at a time: to receive, all that is free up to the end of the ring; to send, all that is new up to there. So bytes stay in order, and when the program reads nothing, the device gets no room and the host waits.
- **14.4** The kernel keeps its own counts, as for the network card (11.3). A count that the program wrote is only believed if it lies between them, and one of the device only if it is no more than it was lent.
- **14.5** QEMU drops what the machine sends while the host does not read and its socket is full. A program that sends much therefore has to wait for the host to say that it is keeping up (Services 24.3).
