## 72 What Hardware There Is: `hw` and `userspace/lib/system/hardware`

- **72.1 What it tells:** The processor, memory, screen, and network card, each PCI device with the driver that took it, what is in each USB port, disks with their volumes, and the connectors for sound. It is the first thing to look at on a machine where something does not work.
- **72.2 Where it is from:** Telemetry only (Kernel ABI 6.4), so anything that has that can make the same report. `boot.log` (2.9) tells what went wrong.
- **72.3 `userspace/lib/system/hardware`:** Writes the report into memory of the caller, as the terminal and `bridge` both need it.
