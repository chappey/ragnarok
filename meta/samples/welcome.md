# Welcome to Ragnarök

A desktop whose whole design fits in one head: **3 kinds of handles**, *11 system
calls*, and one way for programs to talk to each other.

## What to open

| Try this               | With        |
|------------------------|-------------|
| `apollo11_agc.pdf`     | `read`      |
| `rfc1149_avian_ip.pdf` | `read`      |
| `tcpip_field_ref.pdf`  | `read`      |
| `welcome.html`         | `browse`    |
| `samples.zip`          | `files`     |
| `before.txt`           | `compare`   |
| `mandel.wasm`          | `wasm`      |
| `pictures.rk`          | `shell`     |

## Lists

1. Open this file in `edit`
2. Change a line, and save it with `:w`
3. Watch `read` show the change by itself

- Files are found by name, and by nothing hidden
- A program can only touch what it was given
  - `read` got this one file, to read

> Everything that a program may do, somebody has handed to it.

## Code

```odin
main :: proc() {
	fmt.println("Hellope!")
}
```

---

The end of all things is also where the next ones begin.
