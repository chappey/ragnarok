# Contributing

How a change gets into this repository. How code should look is in [docs/coding-style.md](docs/coding-style.md).

## Before Each Commit

1. `odin run meta -- check` compiles every package with all vet flags, for both hosts, and checks that every document citation leads somewhere (Services 90.5) and that fonts and data tables have a `LICENSE` beside them.
2. `odin run meta -- self-test` builds the system, boots it in QEMU on 1 core and on 8, and has it go through the scripts in `meta/self-test`. `self_test.odin` there says what a script can do.
3. `odin run meta -- run --ephemeral` boots it for you. Use what you changed.

The archived unit tests and conformance suites are in a separate repository, `ragnarok-tests`. Test deeper changes there or in a scratch folder.

If a change makes a document wrong, fix the document in the same commit.

## Reviewing a Package

1. Read all of it, code and comments.
2. Check each citation against the specification: the section, and the bits, offsets, and constants taken from it.
3. Look for bugs, code that nothing needs, and data laid out against its use (Foundations 2).
4. Rewrite comments that are unclear and delete those that say nothing.
5. Keep fixes, renames, and comments in separate commits. A commit that only changes comments must leave the code identical once comments are stripped.

For a driver that nothing here can run, report a suspected bug instead of fixing it blind.

## Commits

Every commit builds, boots, and makes one logical change.

```text
kernel/mm: Map every page of RAM

Explain why the change exists and what trade-off it makes, wrapped at
72 columns. The diff already shows what changed.
```

- **Subject:** `scope: Summary`, at most 72 characters, with a capitalized imperative verb and no period at the end. Use the narrowest subsystem or package prefix — e.g. `web`, `browse`, `wm`, `net`, `fs`, `kernel/mm`, `kernel/xhci`, `docs`, `meta` (joined with `+` if a change spans two scopes; use `kernel` or `userspace` only when a change spans most of it).
- **Body:** optional, after a blank line, wrapped at 72 columns. No `Signed-off-by:` trailers.
- **History:** linear. Rebase onto `master` and fast-forward, and squash fixups before that.

A hook checks the message. Enable it once per clone:

```
git config core.hooksPath .githooks
```
