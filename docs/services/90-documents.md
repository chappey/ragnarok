## 90 These Documents: `userspace/utilities/doc`, `userspace/lib/system/manual`

- **90.1 Where they are:** Every system has the files of `docs/` in `0:/docs/`, some 640 KB, and `read` opens them as it does any Markdown. `docs/services/` has a file for each section, and `meta/build/docs.odin` joins them into one `services.md` there, so that `doc` and `read` need no list of them. How to set up an editor on another computer is not among them.
- **90.2 `doc`:** What is asked for comes by its section, as a comment or another document names it, or by words:

| At a prompt | What it shows |
|---|---|
| `doc` | The documents |
| `doc services` | The headings of one, with their numbers |
| `doc services 22.13`, `doc abi 4` | That point, or all of that section |
| `doc coding-style file headers` | The section with that title, for those without a number |
| `doc 22.13` | Which documents have that number |
| `doc tcp_listen`, `doc wallpaper picture` | Where all of the words are in one paragraph: a line for each, with its section, first those that have them in their title |
| `doc services wallpaper` | The same in one document |
| `doc -f security handle` | The same with the name of a document among the words |

- **90.3 On a screen** (22.13) `lib:document/markdown` reads a section and `lib:document/terminal` writes it: long lines break between words, and headings, code, and what was found have colors, and items have `•` in place of `-`. Tables have their columns below each other if they fit. Through a pipe or into a file, each paragraph is one line, for `grep` and the like.
- **90.4 What it holds:** Two pipes and the folder `docs` of the first volume that has one, to read. So whoever uses `call` of `bridge` names `0:/` in `dir`. A system without the documents says so.
- **90.5 `lib:system/manual`:** Which section a line begins (`mark_read`), and which sections a text cites (`next`), as in "Services 22.2, 22.5 and Security 3". A number alone counts only behind another one, and one without a point only if no word follows it, as "Services 3.7, 512 bytes" cites one section. It needs no system, so `meta` uses it too: `check` fails if anything in the repository cites a section that is not there, if two sections have one number, if a section is in the file of another, or if a link between documents leads nowhere. In the documents (22.13) alone is a section of the same one, so for another specification its name is there as well.
- **90.6 Left out:** Opening `read` from here, as a utility cannot start a program, and sections of other specifications.
- **90.7 `man`:** `man <name>` shows the page of a utility or an app. It is the same program as `doc`, and is given only the folder `0:/man/`. Usage, options, and what a utility needs come from the registry (22), so they are in no page. The rest is Markdown with the sections Description, Keys, Examples, Files, and See also, in this order, of which only the first has to be there: `README.md` beside the source of a program, and `man/<name>.md` there for another utility that it does, such as `userspace/utilities/tools/man/grep.md`. `meta/build/pages.odin` packs them, and `check` fails if one has another form. Without a page, or without that folder, as for `call` of `bridge` unless `dir` names `0:/`, `man` shows what the registry knows and says why there is no more. *(Trade-off: the pages are not in the programs, as many utilities share one, and a program would have to run to show its own.)*
