## 68 About the Machine: `userspace/utilities/splash`

- **68.1 What it shows:** An emblem, a valknut, and beside it the version, the time since the start, tasks, screen, theme, processor, memory, programs, and network, then the 16 colors of the terminal.
- **68.2 Where it is from:** Telemetry (5.14), the screen in its `Start`, `settings.ini`, a count of the `.exe` files in `PROGRAMS`, and the network service. What cannot be found out has no line. So a program that runs it without the network or the volumes sees fewer lines, and never a guess.
- **68.3 Room:** With facts as wide as in QEMU the large emblem needs 91 columns and the small one 73. Below that there are only the facts, cut with `…`. `--small` and `--no-logo` choose.
- **68.4 Colors:** `--plain` has none, and neither has a pipe, a file, or `call` of `bridge`. The names use the theme of the terminal. Only the emblem has colors of its own.
- **68.5 Isolation:** Two pipes, telemetry, the network, and two connections that can only read. *(Trade-off: it uses the network only to ask for its state, but holds the right to all of it.)*
- **68.6 `--bench`:** Instead of the facts, how fast one processor is at what programs here do: SHA-256, copying and reading 32 MiB, and filling and blending pixels as `lib:draw` does (18.3), each for 0.2 seconds. It only touches 64 MiB of its own memory. The numbers are for comparing two machines or two builds, and other programs that run meanwhile make them smaller. There is no line for temperature or battery; the bar shows both where there are any (5.6).
