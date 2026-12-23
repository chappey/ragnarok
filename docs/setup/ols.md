# OLS

[OLS](https://github.com/DanielGavin/ols) is the Odin language server. Because `meta/` passes custom `-collection:` flags to the compiler, OLS needs those same two collections configured or none of our imports will resolve.

Create `ols.json` at the repository root with your local path (git ignores it because paths differ per machine):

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

Treat `odin run meta` as the source of truth; the full build runs stricter checks than OLS.
