# Welcome to Ragnarök

A desktop whose whole design fits in one head: **3 kinds of handles**, *11 system
calls*, and one way for programs to talk to each other.

## What to open

| Try this                                  | With      |
|-------------------------------------------|-----------|
| `voluspa_edda.pdf`                        | `read`    |
| `rfc1149_avian_ip.pdf`                    | `read`    |
| `tcpip_field_ref.pdf`                     | `read`    |
| `yule_plan.docx`                          | `read`    |
| `welcome.html`                            | `browse`  |
| `arbo_wild_hunt.webp`, `ragnarok.ico`     | `view`    |
| `raven_alpha.png`, `valknut_alpha.webp`   | `view`    |
| `horn.wav`                                | `play`    |
| `samples.zip`                             | `files`   |
| `before.txt` and `after.txt`              | `compare` |
| `mandel.wasm`                             | `wasm`    |
| `pictures.rk`                             | `shell`   |

And in a terminal, after `cd 0:/samples`:

```sh
gunzip havamal.txt.gz | head
cut -d , -f 1,4,7- runes.csv
cp before.txt 1:/bread.txt
patch 1:/bread.txt changes.patch
```
## Lists

1. Samples are read-only, so copy this file to `1:/` and open the copy in `edit`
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
