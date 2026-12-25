package conform_js

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	SetErrorMode :: proc(mode: u32) -> u32 ---
}

// Without the report that Windows makes of each crash, which takes a second. The mode is this process's own.
// https://learn.microsoft.com/en-us/windows/win32/api/errhandlingapi/nf-errhandlingapi-seterrormode
crash_quietly :: proc() {
	SEM_FAILCRITICALERRORS :: 0x0001
	SEM_NOGPFAULTERRORBOX  :: 0x0002
	SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX)
}
