# Helix

[Helix](https://helix-editor.com) ships with Odin support and launches `ols` automatically when `ols` is on your `PATH`. If you already set up `ols.json` ([ols.md](ols.md)), nothing else is needed.

To configure `ols` inside Helix instead, add `.helix/languages.toml` at the repository root (already git-ignored):

```toml
[language-server.ols.config]
checker_args = "-target:freestanding_amd64_win64 -no-entry-point -vet -strict-style"
collections = [
	{ name = "kernel", path = "/path/to/ragnarok/kernel" },
	{ name = "lib", path = "/path/to/ragnarok/userspace/lib" },
]
```

Run `hx --health odin` to confirm Helix picked up the server.
