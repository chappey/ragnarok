# OLS

[OLS](https://github.com/DanielGavin/ols) is the language server for Odin. It has to know the two collections that `meta/` passes to the compiler, or it finds none of our packages.

Put this in `ols.json` at the root of the repository, with your own path. Git ignores the file, as the path differs for everyone.

```json
{
	"$schema": "https://raw.githubusercontent.com/DanielGavin/ols/master/misc/ols.schema.json",
	"collections": [
		{ "name": "kernel", "path": "/path/to/ragnarok/kernel" },
		{ "name": "lib", "path": "/path/to/ragnarok/userspace/lib" }
	],
	"checker_args": "-target:freestanding_amd64_win64 -no-entry-point -vet -strict-style"
}
```

`odin run meta` has the last word: it checks more than the editor does.
