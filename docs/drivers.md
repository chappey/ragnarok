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

- **2.1 Host:** `usb` defines `Host`, a table of procedures that a controller driver fills in: address a device, correct its packet size, mark it as a hub, carry a control transfer, open an endpoint, and ask for the next report from one. `xhci` imports `usb`, as `nvme` imports `block`.
- **2.2 Attaching:** for every port with a device the controller driver calls `usb.attach`. `usb` addresses it, reads its descriptors and picks a class driver. A hub attaches what is behind it the same way, up to the five hubs in a row that USB allows.
- **2.3 Control transfers** wait for their answer. They happen while a device is being attached, never while a report is handled.
- **2.4 Reports** do not wait. The controller driver calls `usb.report_arrived` for each finished one; the class driver reads it, pushes events to `input` and asks for the next.
- **2.5 Trust:** a descriptor is read with `Reader`. A length that does not fit ends the parse of that device and no other.

## 3 Input

- **3.1 Event:** a key going down or up, a button going down or up, or relative motion. Keys are named by their HID usage, so no layout is baked into a driver.
- **3.2 Queue:** one `Ring` for all devices. When it is full the new event is lost.
- **3.3 Text:** turning keys into characters is a separate step for whoever wants text, and holds the state of the modifiers.

## 4 Screen

- **4.1 Mode:** the one the firmware chose. It is the display's own on any current machine.
- **4.2 Cells:** the console is a grid of characters with a foreground and a background color. Its size follows from the resolution: glyphs are scaled by the height divided by 480, and at least by 1.
- **4.3 Drawing:** each cell remembers what is on the screen, and a flush draws only the cells that differ. The framebuffer is written and never read: it is write-combining, so a read is very slow.
- **4.4 Panic:** the panic screen prints through the same console, and must work with whatever state the console was in.

## 5 Partitions

- **5.1** `block` reads the GUID Partition Table of every disk once, after the drivers have started.
- **5.2** A table counts only if its signature, its sizes and both of its checksums are right. If the first copy is bad, the copy at the end of the disk is tried.
- **5.3** A partition must lie inside its disk and within the usable range the table states, or it is skipped.
- **5.4** Nothing is written, not even to repair a bad copy.
