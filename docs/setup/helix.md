# Helix

[Helix](https://helix-editor.com) knows Odin and starts `ols` by itself if it is on the `PATH`. Give `ols` its collections as in [ols.md](ols.md), and nothing else is needed.

To keep the settings with the editor instead, put them in `.helix/languages.toml` at the root of the repository. Git ignores that folder.

```toml
[language-server.ols.config]
checker_args = "-target:freestanding_amd64_win64 -no-entry-point -vet -strict-style"
collections = [
	{ name = "kernel", path = "/path/to/ragnarok/kernel" },
	{ name = "lib", path = "/path/to/ragnarok/userspace/lib" },
]
```

`hx --health odin` says whether the server was found.
