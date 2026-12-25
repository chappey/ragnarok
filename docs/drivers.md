# Drivers

Contracts between device drivers and the kernel subsystems above them. Code cites sections directly (`// Drivers 2.3`). For overall kernel layout, see [architecture.md](architecture.md); for memory and data structures, see [foundations.md](foundations.md).

One caveat applies across this entire document: **every driver here has only been run under QEMU.** Writing to hardware specs catches obvious protocol mistakes, not silicon errata, firmware bugs, or odd reset timings. Treat real-hardware bring-up as unverified until it actually boots on physical machines.

## 1 Common Driver Rules

- **1.1 Discovery:** Each PCI driver scans `pci` for its own devices during `init`. A device that fails initialization logs an error and is skipped so boot continues. The virtio drivers omit `init`; `kernel` calls `open`, which claims the first matching device.
- **1.2 Registration:** Drivers register discovered hardware with the owning class subsystem (`block` for disks, `usb` for USB controllers/devices). Callers never query drivers directly, except for virtio presence checks (`is_there`).
- **1.3 Memory:** Driver storage comes from the boot arena, sized from hardware-reported capabilities clamped to an explicit upper bound.
- **1.4 Waiting:** Drivers block on a `thread.Event` with a microsecond deadline raised by the ISR (Foundations 11). Busy-spinning is only allowed for microsecond-scale register handshakes, still with an explicit time limit.

## 2 USB

Split into three decoupled layers; data flows down this table, and controller calls flow back up through `usb.Host`:

| Package | Owns | Ignorant of |
|---|---|---|
| `xhci` | Transfer/command rings, device slots, contexts, doorbells | Descriptors, keyboards, disks |
| `usb` | Descriptors, control/bulk requests, hubs, HID, mass storage | Specific host controller hardware |
| `input` | Hardware-independent key and pointer events | USB |

- **2.1 `Host` interface:** `usb` defines `Host`, a vtable of controller operations (port status/reset, addressing, transfers, interrupt reports, teardown). `xhci` imports `usb` the same way `nvme` imports `block`.
- **2.2 Hotplug and hubs:** One kernel thread processes port-change notifications for both root controllers and hubs: tears down unplugged devices, waits for debounce/settle, and enumerates new devices. A device that fails enumeration twice is ignored until physically unplugged. Hub chaining supports up to 5 tiers per the USB spec. Boot does not wait for any of this, as debounce and enumeration take a few hundred milliseconds: a device present at power-on arrives the same way as one plugged in later, and `init` waits for the system volume wherever it is (Services 21.2).
- **2.3 Control and bulk transfers:** Synchronous per device (one active at a time), never executed on the interrupt-report thread. Bulk payloads live within one 64 KiB buffer. After any non-`Done` bulk status, `bulk_reset` runs before the next transfer. A 5-second timeout halts the endpoint, advances past the wedged transfer, and fails only that request; disk commands retry once.
- **2.4 Interrupt reports:** Asynchronous. The controller calls `usb.report_arrived` per completion; the class driver parses the report, pushes events to `input`, and queues the next transfer. Two transfers stay in flight at all times so a dropped completion notification is recovered when the second arrives and advances the ring index (an idle keyboard generates no further traffic to reveal a missed completion).
- **2.5 Untrusted descriptors:** Parsed exclusively through `dsa.Reader`. Any truncated or inconsistent length aborts enumeration of that device without affecting others.
- **2.6 Removal order:** Fail all in-flight transfers and release held keys -> unregister disks from `block` -> release the controller slot. Only after all three finish is device memory reused.
- **2.7 Device arenas:** Each USB device gets two fixed arenas (Foundations 1.1): a DMA arena for controller-writable rings/buffers, and a separate arena for driver state (12.3). Device count is bounded at boot.
- **2.8 Controller commands:** Serialized one at a time, matched by command identity. A 5-second timeout aborts the command and advances the ring; late completions match nothing. If a command timeout happens during enumeration, the device resets and retries once.
- **2.9 Stuck USB 3 links:** A port whose link is inactive, in compliance mode, or saw a device it could not train with gets one warm reset, as nothing else gets it out of there. If that does not help, it is left alone until the next change.

## 3 Input

- **3.1 Events:** Key down/up, mouse button down/up, relative pointer delta, scroll wheel lines, and the buttons and sticks of game pads. Keys use raw HID usage codes so keyboard layouts stay out of the kernel.
- **3.2 Queue:** Single `Ring` shared across all input devices; if it fills, new events are dropped.
- **3.3 Key mapping:** Translating HID usages plus modifier state into characters belongs to userspace (`userspace/lib/keys`). Num Lock is on at the start, so the number pad types numbers; without it, or with Shift, its keys move. The two keys that only European keyboards have type `\` and `|` as long as there is one layout. Each window follows its own keys, so `wm` tells it with `Focus` whether Caps Lock and Num Lock are on. *(Left out: the lamps of the keyboard, which the drivers never light, so they do not show Caps Lock or Num Lock.)*
- **3.4 Forwarding:** One kernel thread drains the ring into the window manager's shared input interface (Kernel ABI 6).

## 4 Display

- **4.1 Two paths:** `virtio_gpu` drives the first 2D virtio GPU (no 3D). On machines without one, display falls back directly to the UEFI GOP framebuffer in whatever mode firmware configured.
- **4.2 Backing buffer:** The GPU keeps a host-side copy; the kernel transfers only dirty regions and then flushes. Pixel memory is allocated once upfront for up to 3840x2160 (capped at 1/8 of free RAM) so live resizes never reallocate. The old scanout stays visible until the new resolution has a complete frame.
- **4.3 Resize:** Host window resize triggers a GPU interrupt; the kernel queries the new geometry and notifies userspace via `System`, letting `wm` adopt the new size on its next frame (Kernel ABI 6.3).
- **4.4 Hardware cursor:** Rendered above the framebuffer via a dedicated GPU cursor queue. One thread services both frame flips and cursor updates, so a cursor move waits at most one in-flight frame. Hiding the cursor detaches the cursor resource rather than uploading a transparent bitmap, because QEMU treats a transparent bitmap as visible and clamps the host mouse to the window edge.
- **4.5 Hang handling:** If `virtio_gpu` does not respond within 2 seconds, it is reset and disabled for the rest of the boot.
- **4.6 Console:** Fixed-width character grid scaled by `round(height / 600)` (minimum 1x), straight into the firmware's framebuffer. Many machines have no COM1, so the kernel log is shown there from the moment the firmware is gone until `wm` gives its first picture. A full screen goes on at the top, as scrolling would mean to read the framebuffer (4.7).
- **4.7 Write-combining rule:** Framebuffer memory is mapped write-combining: write only, never read back.
- **4.8 Panic takeover:** On kernel panic, any active `virtio_gpu` is reset first so output falls back cleanly to the raw framebuffer. It shows the reason, all registers, and who called whom, as offsets into the image that `meta sym` has the names for. The callers come from the unwind tables that the compiler writes for each procedure, as there are no frame pointers.
- **4.9 Two monitors:** The first two connectors that have one show parts of the same picture, side by side from the left and all at the top. So there is one buffer, one queue of dirty rectangles, and one coordinate system, and only the driver knows which part goes where. Each connector has a cursor of its own: when the pointer crosses over, the old one is taken away first. *(Trade-off: the 3840x2160 pixels are for both together, a monitor that does not fit stays dark, and the corner below a lower one is drawn and never seen.)* The firmware's framebuffer is always one.

## 5 Partitions

- **5.1 Discovery:** `block` parses the GPT once when a disk registers, and what stands in its place on a disk without one (5.7). Partition numbers stay stable until the disk is removed.
- **5.2 Validation:** A GPT header and entry array are accepted only if signature, entry sizes, and both CRC-32 checksums match. If the primary GPT fails, the backup GPT at the end of the disk is tried, and only for reading (5.6).
- **5.3 Bounds:** Any partition extending outside the disk or outside the GPT usable LBA range is ignored.
- **5.4 Read-only parsing:** `block` never writes to disk to repair a damaged GPT copy.
- **5.5 Removal safety:** Callers hold generational `Disk` handles (Foundations 4.1). Stale handles fail immediately, and a disk's memory is not reclaimed until its last active I/O returns.
- **5.6 Doubts:** Partitions that only the backup table names, and all that share blocks with another one (also with one that 5.3 ignores), are never written, whatever their type is (13.1): another system may have given the disk a new table and forgotten the backup, and a write to one of two that overlap changes the other. The same goes for all partitions of a disk whose first block has the signature and entries of an MBR, but none of type 0xEE, which stands for the GPT: then somebody gave it an MBR later and left the GPT. Where either could be right, only reading is our choice. An empty MBR, or 0xEE beside others, changes nothing. `parts`, `settings` and the report of the machine say so. *(Trade-off: a disk of ours whose first table is damaged can only be read until something repairs it. Where there is still a protective MBR, the firmware of QEMU does so before we start; where there is none, nobody knows what the disk is now.)*
- **5.7 Disks without a GPT:** Most sticks and cards have a Master Boot Record or no table at all. If the first GPT cannot be used, the first block decides (`block/mbr`). If it is the start of a FAT32 or exFAT volume, the whole disk is that one volume; this is asked first, as such a sector and a table end in the same two bytes. If it has entries of an MBR, and none of type 0xEE, those are the partitions, with the drives in an extended partition. Only else does the backup of the GPT count: it lies at the end of the disk, where other systems may forget it when they make a new table. The type of an entry is not believed, but for 0, 0xEE and extended ones (0x05, 0x0F, 0x85): `fat` and `exfat` look at the volume anyway.
  - *Bounds:* Nothing there has a checksum. An entry that begins at block 0, reaches behind the disk, or leaves its extended partition is skipped. At most 128 tables of extended partitions are read on a disk, and none twice, so a circle ends.
  - *Only to read:* All of these have a doubt (5.6), so no write reaches them whatever else is asked. So none can be the home of the settings, and `init` never looks there for the system.
  - *(Limits: FAT12 and FAT16, as on cards of up to 2 GB, are not read. Numbers in an MBR count in blocks of the disk, so a table made for blocks of 512 bytes is wrong on a disk that has others.)*

## 6 USB Mass Storage

- **6.1 Protocol:** Bulk-Only Transport (BOT) carrying transparent SCSI commands, serialized one command at a time, registered with `block` like any NVMe disk.
- **6.2 Command set:** Inquiry/capacity, read, write, and sync/flush only; no format or eject commands exist in the codebase. Writes reach here solely through `block.write`, which enforces our partition-type guard (13).
- **6.3 Error recovery:** Every CSW validates signature, tag, and data residue. Short/stalled data phases clear the stall and fetch status; protocol errors or timeouts run the USB BOT Reset Recovery sequence. Failed commands retry once, but for 6.4.
- **6.4 Removable media:** Units reporting Not Ready (e.g., empty card readers) are polled once per second without blocking other devices. Once one is in use, a refused command that says Not Ready or Unit Attention, or does not say why, means that there may be another medium. The command is not tried again, since `block` still has the partitions of the old one and would write to the new one by them. The disk leaves, as if it were unplugged, and comes back with the size and the partitions that it has then. *(Trade-off: a disk that had to be reset may say Unit Attention too, and then its volumes leave for a second.)*

## 7 HID Reports

- **7.1 Descriptor parsing:** Each HID device's report descriptor is parsed once at attach into a flat field table; incoming reports simply walk that table.
- **7.2 Boot fallback:** Report-descriptor parsing is used whenever valid; boot-protocol devices fall back to the fixed boot report format if their descriptor fails validation.
- **7.3 Supported usages:** Keyboard array and bitmap fields, mouse buttons, relative X/Y axes, and scroll wheel. Unsupported fields are skipped by their bit width.
- **7.4 Bounds:** All item sizes, report counts, collection nesting depths, and bit offsets are clamped; fields extending past the maximum report length are dropped.
- **7.5 Game pads:** What is in a collection of a game pad or a joystick is told apart from a mouse. HID only numbers buttons and axes, so `hid_pad.odin` works out the rest: `X` and `Y` are the left stick, the right one is the pair with the same width (`Z` and `Rz`, or `Rx` and `Ry`), and the triggers are what is left, or Brake and Accelerator. Button numbers follow one of four orders, chosen by the count of buttons and, for two makers, by the vendor. Sticks are told in 64 steps to each side, so one that trembles sends little. *(Trade-off: a pad with an order of its own has some buttons in the wrong place.)* Left out: pads that are no HID devices, as wired Xbox pads and others in their mode are, pads that only report after a handshake of their own, and rumble.

## 8 NVMe

- **8.1 Queue pairs:** One submission/completion queue pair per CPU core with a core-local MSI-X vector. If the controller exposes fewer queue pairs than cores, cores share pairs.
- **8.2 Concurrency:** Multiple threads can issue I/O concurrently. Each submission slot holds the waiting thread's `Event`. The queue-pair interrupt wakes one waiter, which reaps completions for everyone and hands off listening duty when it leaves.
- **8.3 DMA path:** Transfers go zero-copy straight to the caller's buffer when aligned and IOMMU-permitted, or through a driver bounce page otherwise (12.4). Large transfers split at MDTS (controller max transfer size).
- **8.4 Timeout and reset:** A command stuck for 30 seconds triggers controller reset. One thread coordinates reset while others wait: block new submissions, clear `CC.EN`, wait for `CSTS.RDY == 0` so the controller cannot touch buffers anymore, release waiting callers, then reinitialize using the same queue memory.
- **8.5 Retries:** Commands aborted by a reset retry once; a second reset fails the command. A retried write may hit media twice while the caller is still blocked waiting. We assume a controller reset does not discard previously completed writes.
- **8.6 Give-up limit:** After 3 consecutive resets with no successful command (or if `CSTS.RDY` refuses to clear), the disk is marked dead, PCI Bus Master is cleared to stop DMA, and all future I/O fails immediately. *Honest note:* QEMU controllers always stop cleanly, so this stuck-controller path has never been tested against wedged real silicon.
- **8.7 A system on a stick:** If the firmware's path to the disk we started from has USB in it, or there is no path, NVMe controllers are not even started. The machine then belongs to another system, whose disks we neither read nor write. There is no switch to turn this off: a system that is to use the disks inside starts from one of them.
- **8.8 Before the power goes:** Power-off and reset first tell each controller to shut down (`CC.SHN`; NVMe Base 2.4, 3.6.1). No new command begins, those under way get 2 seconds, and the controller gets the time that it asks for, between 1 and 10 seconds. *(Trade-off: a broken disk can hold up power-off for that long, but a good one never counts an unsafe shutdown or loses what is in its cache.)*
- **8.9 Health:** Each controller is asked for its health log (Get Log Page; NVMe Base 2.4, 5.2.13.1.3) at the start, and then once a minute while somebody reads the telemetry: wear, spare blocks, temperature, hours, bytes written, errors, and power cuts. Nobody waits for the answer, so a disk that hangs holds up nothing; it is there the next time, and nothing is said of a disk that has not answered for 30 seconds. `disks`, `hw`, and `About` in `settings` show it. `wm` says once what a disk warns of (Services 5.17): that it is failing, takes no more writes, has few good blocks left, has used 90 % of the wear that its maker reckons with, may lose what was just written if the power goes, or is too hot or too cold. *(Limits: a disk on USB is not asked, as each adapter has its own way. QEMU never tells of wear; `warns=` (13.6) makes a disk that says it is ill.)*
## 9 Audio

- **9.1 Output format:** `audio` exposes one fixed output stream: 48 kHz, 16-bit signed stereo, fed from a ring buffer filled by the userspace `audio` mixer (Services 6). Underruns output silence rather than replaying stale samples.
- **9.2 HD Audio widget routing:** `hda` scans every HDA controller and codec, walks widget connections to locate a valid DAC-to-pin path, and unmutes it. One connected analog output pin is chosen in priority order: speakers -> line out -> headphones.
- **9.3 Loop protection:** Codec widget graphs come from hardware and are walked with explicit hop/visit bounds.
- **9.4 Headphones:** If the speakers were chosen and the same codec has a headphone jack that can tell when something is in it, both paths get the stream, and the speakers' pin is switched off while the jack is in use. The jack is asked every 300 ms. *(Trade-off: being told instead would need the controller's own interrupt, and the one message that every controller has belongs to the stream.)*
- **9.5 Sound that QEMU loses:** The sound card of QEMU (`hw/audio/hda-codec.c`) copies what it plays into a buffer of its own of 8192 bytes, 43 ms, and tries to keep that half full. If it is full when the host's side of QEMU next looks, all of it is thrown away, which is heard as a click. It looks every 10 ms, and takes only what the host's device has room for, so with a real device that happened 66 to 78 times a minute, whether anything was drawn or not. With `timer-period=1000` for `-audiodev`, in microseconds, it was 0 to 5 times a minute on a computer that was busy with other work, and what is left comes from the host holding up QEMU for more than 20 ms. *(Nothing here can help: the sound is gone after it has left our memory, where nothing was missing, so a larger buffer of ours would only add delay. `-trace hda_audio_overrun` counts it.)*

## 10 FAT32 and exFAT

- **10.1 Read-only FAT32:** `fat` runs in Ring 3, never writes (`update` does, Services 73), and accesses only the blocks of its bound partition through `block` (Kernel ABI 6.2).
- **10.2 Untrusted volumes:** Every cluster link is bounds-checked and capped at total cluster count so corrupted cluster cycles terminate cleanly.
- **10.3 Case folding:** Short and long filenames match case-insensitively.
- **10.4 Caching:** One open file or directory per client (Services 3), random-offset reads. Only the last FAT sector and active directory sector are cached; nothing else.
- **10.5 Read/write exFAT:** Same read model plus UTF-8 names and atomic whole-file writes (Services 3.3–3.5). If the main boot region is corrupt, `exfat` falls back to the backup region in read-only mode. Directories whose byte length is not a whole multiple of cluster size are treated as damaged and refuse mutations.

## 11 Network Card

- **11.1 Scope:** `card` defines what a network card driver offers. `virtio_net` drives the first virtio NIC, and `e1000e` the first Intel gigabit one if there is none (11.5), and `iwm` a wireless one (16), moving raw Ethernet frames with zero protocol parsing and no offload features enabled beyond reading the MAC address and using IOMMU-mapped DMA (12).
- **11.2 Zero-copy frames:** 64 RX and 64 TX frame buffers live in memory shared with the userspace `net` service (Services 4); the NIC DMAs directly into/out of them. Virtqueues themselves stay private in kernel memory so `net` cannot redirect DMA.
- **11.3 Untrusted ring counters:** Two slot rings connect kernel and `net`. The kernel maintains private shadow counters and slot ownership; user-written counters are validated against shadow bounds, and frame lengths are checked against valid Ethernet bounds.
- **11.4 Threading:** One kernel thread services both RX and TX; NIC interrupts and `net` both raise its single wake event.
- **11.5 Intel gigabit cards:** The 82574L, the 82540EM of many virtual machines, and the I219 of laptops and desktops, whose MAC is in the chipset. They differ in three places only: the chipset's one shares its PHY with the firmware and is asked for it first, the 82574L wants one more bit set, and the 82540EM cannot send messages and is looked at every 2 ms. The driver keeps the MAC address that is there at boot, leaves speed and duplex to the PHY, and uses one queue each way without offloads. *(Trade-off: checksums cost our processor time instead, which is little at the speed of a gigabit.)* The I219 has only been written after its datasheet and not run yet, as nothing emulates it.

## 12 DMA Isolation (IOMMU)

- **12.1 AMD IOMMU:** Where present, each PCI device can only DMA to pages explicitly mapped into its domain. Faults are logged (bursts beyond log capacity drop extra fault records rather than wedging the kernel). Devices without drivers have zero DMA access. Translations remain 1:1 physical.
- **12.2 Allocation rules:** Drivers allocate DMA memory via `pci.dma_push` or allow existing pages via `pci.dma_allow`, both at boot only; DMA mappings are never revoked at runtime.
- **12.3 Split state from buffers:** Never store kernel pointers, lengths, or indices in device-writable memory. USB device state and DMA buffers live in separate arenas.
- **12.4 Storage DMA:** NVMe DMAs directly into buffers shared via `block.buffer_allow`; USB mass storage and all other buffers bounce through driver-owned pages.
- **12.5 Fallback:** Without an AMD IOMMU, devices run with unrestricted physical DMA and the kernel logs a warning at boot.
- **12.6 Not yet implemented:** Intel VT-d (IOMMU), multiple IOMMU units, aliased/bridge PCI devices, and interrupt remapping (devices can still raise arbitrary MSI vectors).

## 13 Disk Write Guard

- **13.1 Partition GUID lock:** The kernel refuses every disk write but one (13.5) unless the target GPT partition carries Ragnarök's dedicated partition type GUID (`211EF76E-3128-47EE-8C92-6CD72A222131`). Because no other OS uses that GUID, a bug in Ragnarök cannot overwrite existing Windows/Linux/macOS partitions on a shared disk. The check runs inside `block.write` on every write call.
- **13.2 Flush:** Both NVMe and USB support writes; a zero-block write flushes the device write cache for crash consistency. A USB disk that refuses `SYNCHRONIZE CACHE` as an illegal request does not know it, as is common for sticks; it is not asked again, and its writes count as done when it says so.
- **13.3 Persistent test disk:** `odin run meta -- run` creates `build/files.img` (formatted exFAT with our partition GUID, with the samples of Services 21.8) on first run. Builds and runs add samples that are new and change nothing else, `clean` leaves it, and `--reset-files` makes it anew. Pass `--files=<path>` to use a different image. Only one VM may write to an image at a time; `meta` refuses a second, while ephemeral VMs may read it meanwhile.
- **13.4 Ephemeral VMs:** `--ephemeral` runs QEMU with `snapshot=on` and redirects QEMU's temporary snapshot files into `build/vm-<pid>/` (deleted on exit), so multiple VMs can run concurrently. Every VM, ephemeral or not, boots from its own copy of `build/ragnarok.img` in that folder, so a rebuild never has to wait for a running VM. Without `--files`, ephemeral runs attach `build/empty.img`, which has only the samples and is made again when they change. The boot system disk always opens read-only (`snapshot=on`).
- **13.5 The one exception:** `init` can bind a channel so that it also writes the partition that the machine started from, for a new system (Services 73). The kernel knows which that is from the hard drive node of the device path that the firmware gives (UEFI 2.11, 10.3.5.1), and compares GUIDs, so no other partition can ever be meant.
- **13.6 Other machines:** `run` and `test --vm` take `--memory`, `--cores`, `--screens` (how many, or their sizes), `--no-net`, and up to four of `--disk`. `--disk=stick,volumes=ours+fat,free=64K,rate=1M` makes a disk on USB (or with `nvme` there) for that machine alone, with these volumes side by side: `ours` is exFAT that Ragnarok writes to, `exfat` and `fat` are as other computers make them and thus only read (13.1); `table=mbr` gives the disk an MBR, with drives in an extended partition from the fourth volume on, and `table=none` makes one volume the whole disk (5.7); `free` fills each of `ours` but for so much, and `rate` limits the bytes a second, so that something is still being written when it is cut off; `warns=4` makes one on NVMe that says it is failing, by the bits of its health log (8.9). `--disk=<path>` takes an image that is there. Disks on NVMe get their volume numbers before those on USB, whatever order they are named in. *(Limits: QEMU keeps what a disk has taken, so `cut` in a scenario shows a write that was never sent, and not one that the cache of a real disk lost. A machine with 80 MiB starts its desktop, but has hardly room for a program; 128 MiB are enough for tools and small apps. The kernel needs 72 MiB besides what the firmware keeps, which is 7 to 8 MiB in QEMU, and with less it says so and stops.)*

## 14 Host Console Channel

- **14.1 Transport:** `virtio_console` binds to the first virtio-serial device if the host attached one: single port, raw bytes, no multiport or resize features.
- **14.2 Rings:** Two 64 KiB byte rings (RX/TX) in shared memory with the `bridge` service; zero-copy DMA.
- **14.3 Ordering and backpressure:** At most one contiguous slice per ring is queued to the device at a time (up to ring wrap). If userspace stops reading, the kernel stops posting RX buffers and the host stalls naturally.
- **14.4 Shadow validation:** Same shadow-counter rule as `virtio_net` (11.3): user counters are checked against kernel shadows, and device completion lengths are checked against posted buffer lengths.
- **14.5 QEMU socket drop workaround:** QEMU silently drops guest-to-host console bytes if the host socket buffer fills up while the host isn't reading, so `bridge` uses explicit host acknowledgements every 32 KiB (Services 24.3).

## 15 PS/2: Laptop Keyboards and Pointing Devices

- **15.1 Discovery:** Laptops still have their own keyboard and pointing devices behind the controller at ports `0x60` and `0x64`. It is left alone if the ACPI tables say that there is none (`IAPC_BOOT_ARCH`), or if the port reads as all ones.
- **15.2 Start:** In a thread of its own, so a device that does not respond delays nothing. Every byte has 50 ms. Neither the controller nor the devices are reset, as that takes up to a second and gains nothing over setting their defaults.
- **15.3 Scan codes:** The controller translates to set 1, and one that cannot leaves the keyboard at set 2. Both become HID usage codes (3.1). Repeats of a held key are dropped, as the window manager makes its own.
- **15.4 Pointing device:** Packets of three bytes, or four with a wheel. A byte that cannot begin a packet is dropped, and so is an unfinished packet after 100 ms, so that one lost byte does not turn all later ones into nonsense. *(Trade-off: a touchpad works as a mouse, without gestures, as those need the protocol of each maker.)*
- **15.5 Scrolling with the stick:** While the middle button is down, moving up or down scrolls and the pointer stays where it is, as the stick of a ThinkPad is meant to be used. If it hardly moved, letting go is a click. *(Trade-off: so that click only comes when the button goes up, and nothing can be dragged with it. Moving sideways does nothing, as no program here scrolls that way.)*

## 16 Wireless Card: `iwm`

- **16.1 Which:** Intel's Wireless-AC 8260 and 8265. Intel publishes no datasheet for them, so the registers and messages follow OpenBSD's driver, which has a free license. *(Trade-off: where that one does something without a reason, so do we.)* The driver has only been written and not run on a card yet, as nothing emulates one; everything above it was tried with another driver in its place that carries the same frames.
- **16.2 Firmware:** The card does nothing without a file from Intel, which is not ours to pass on (Services 71.3). `init` checks it against the signed list like a program, and copies it into a region that the kernel gave it for that. The kernel reads it as untrusted anyway: every part has to fit into it and into the card. The region stays, as the card is started again with it if it stops. The 8260 needs another file than the 8265, given to `meta` with `--firmware=`, under the same name on the disk.
- **16.3 Start and messages:** The firmware runs twice: once to measure the radio, and then for good with what that found. Commands and frames go through two queues, answers and frames come back through one, and the card can only write to memory that was allowed for it (12). A card that does not answer for 5 seconds is started again, and after 5 failures left alone.
- **16.4 What crosses to `net`:** Frames of 802.11 as they are, with their channel and strength, and four requests: scan, with or without a name (16.8), join, associated, leave. Joining, keys, and encryption are Ring 3's work (Services 74). The kernel sees no passphrase and no key.
- **16.5 Rates:** Those of 802.11a and g. It takes a slower one after frames that were not acknowledged, and tries a faster one again after many that were.
- **16.6 One card at a time:** The cable is used if there is one, and else the radio. At the start a cable has 4 seconds to be found. After that the radio takes over when the cable has been gone for 3 seconds, and the cable when it has been there for 1. The card that is not used is stopped: it has no slots, no DMA, and no interrupts, and a wired one is only asked twice a second whether it has a cable. For a change the kernel stops one card, raises `switches`, and waits up to a second until `net` has read all frames of it and says with `switches_seen` that it sends no more, as the frames of the two are not alike. Then `net` has another network, with a new address. *(Trade-off: connections end with a change, but `net` never has two networks to choose from.)* Only the wired cards of 11.5 can be started again, so with a virtio card nothing changes while the machine runs.
- **16.7 Left out:** 802.11n and ac, encryption by the card, Bluetooth, and saving power beyond what the firmware does by itself. Other cards.
- **16.8 Hidden networks:** One that hides its name only tells it to who asks for it by that name. So a scan can have one, and the card then sends a request with it on every channel where the rules allow sending, in place of only listening. While the card is in a network it only listens.

## 17 First Start on a Real Machine: the ThinkPad T480

This is the machine whose devices the drivers of 11.5, 15, and 16 were written for. Nothing of it has been tried there yet, so expect to need the log.

1. **Firmware of the wireless card:** On its Linux, copy `/lib/firmware/iwlwifi-8265-36.ucode` to `build/firmware/iwlwifi-8265-36.ucode` here. Fedora has it compressed: `xz -dc /lib/firmware/iwlwifi-8265-36.ucode.xz > iwlwifi-8265-36.ucode`.
2. **The stick:** `odin run meta -- usb --wifi-ssid=<name> --wifi-pass-file=-` asks for the passphrase and makes `build/usb.img`. With `--no-puppet-key` alone there is nothing secret in it, and both are set up on the machine with `> setup` in the launcher (Services 40.8). Write it to a USB stick as it is, for example with Rufus in DD mode or `dd`. **That deletes all that is on the stick, so look twice which disk it is.** Otherwise the stick holds the passphrase and the key for remote control, both readable.
3. **BIOS setup** (`F1` at the start): turn Secure Boot off, and leave USB boot and UEFI on. Then press `F12` at the start and choose the stick.
4. **The disk inside** is not used: started from USB, the kernel does not touch NVMe disks at all (8.7).
5. **Wireless:** The machine joins the network by itself. The icon at the top right shows the address when the pointer is over it, and `wifi status` and `net` in a terminal (`Super+Q`) say more. With a cable in, that is used instead, also if it comes later (16.6). For a network that hides its name, `n` in the card of the icon takes it.
6. **From this computer,** on the same network: `odin run meta -- rpc --host=<ip> screenshot t480.png`, and `windows`, `input`, or `log` (Services 24.12). A new build goes there with `odin run meta -- deploy --host=<ip> --reboot` (Services 73).
7. **If something is missing:** `hw` tells which driver took which device, and `1:/boot.log` on the stick what went wrong, also if the screen stayed black. `1:/boot.prev.log` is of the start before.

## 18 Power, Temperature, and Batteries

- **18.1 Power-off:** By ACPI S5, whose values are found in the DSDT by their bytes, as there is no interpreter for AML. Events that would wake the machine at once are cleared first. The ports of virtual machines are only tried if the tables do not describe S5, as on a real chipset they belong to anything. Disks go first (8.8).
- **18.2 Reset:** By the register that the FADT names, then port `0xCF9`, then the keyboard controller if there is one, and at last a triple fault, which no processor survives.
- **18.3 Temperature:** The first core, the hottest place, and the limit of Intel processors, at the start in the kernel log. `Telemetry` has the hottest place whenever somebody asks. AMD keeps its sensors in the chipset, by model, and those are not read. If the firmware has the thermal interrupt for itself, to run the fans, it keeps it.
- **18.4 Batteries:** Whether each is there and whether it charges, at the start in the log, and in `Telemetry` as it was at most 30 seconds ago, there also with how full it is. For that one byte of the controller is written, which chooses the battery that it shows; nothing else is ever written there. *(Trade-off: which byte says so is up to AML, which we cannot run, so only the layout of the H8 controllers in ThinkPads is known. With any other the log says that the state is unknown.)*
- **18.5 Left out:** Sleep and fans. No virtual machine has a sensor or an embedded controller, so 18.3 and 18.4 have not been seen working yet.
