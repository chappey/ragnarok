## 1 Shared Memory IPC: `userspace/lib/ipc`

- **1.1 Channels:** Two communicating programs share one `Region` and hold each other's wake `Event`. Shared layouts, limits, and validation helpers live in `lib:ipc`.
- **1.2 Defensive parsing:** Every external peer, disk, packet, certificate, and font is untrusted. Read shared-memory fields once into locals and bounds-check every offset, count, and length before use. Bound all loops; return errors instead of faulting.
- **1.3 Single wake event:** Each program has one wake event (aside from hardware interfaces). On wakeup, it inspects all its active channels.
- **1.4 Coordination primitives:** Request/response channels alternate ownership with a `Turn` field. Streaming rings use monotonic producer/consumer counters indexed modulo ring capacity.
- **1.5 Restart resilience:** Globals start zero or constant; when a crashed service restarts, `init` re-attaches its existing shared regions and the new instance resumes from the counters already in memory.
- **1.6 Core helpers:** `lib:fmt` provides non-allocating `bprintf` (adapted from Micro-fmt), `lib:strconv` converts decimal numbers, `lib:strings` trims and compares text, and `lib:text/utf8` and `utf16` convert characters; `lib:time` converts Unix timestamps to calendar dates and back, also at an offset from UTC, knows weekdays and the lengths of months, and writes days and times as all programs show them (39.6). `fmt.size_text` does that for sizes: `640 bytes`, `1.4 MiB`, `250 GiB`.
