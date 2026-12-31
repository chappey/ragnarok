/*
The processor: instructions, descriptor tables, interrupt entry and the TSC.
Follows the AMD64 APM. Imports nothing, so every package may use it.
*/
// [spec:amd64-apm]
package arch

@(link_prefix="arch_")
foreign {
	inb      :: proc "c" (port: u16) -> u8 ---
	outb     :: proc "c" (port: u16, val: u8) ---
	inw      :: proc "c" (port: u16) -> u16 ---
	outw     :: proc "c" (port: u16, val: u16) ---
	inl      :: proc "c" (port: u16) -> u32 ---
	config_read32     :: proc "c" (address: u64) -> u32 ---
	config_write32    :: proc "c" (address: u64, value: u32) ---
	cli               :: proc "c" () ---
	sti               :: proc "c" () ---
	interrupts_off    :: proc "c" () -> bool ---
	core              :: proc "c" () -> ^Core ---
	trap              :: proc "c" () -> ! ---
	@(private)
	start_code        :: proc "c" (label: u64) -> u64 ---
	rdtsc             :: proc "c" () -> u64 ---
	read_cr2          :: proc "c" () -> u64 ---
	read_cr0          :: proc "c" () -> u64 ---
	write_cr0         :: proc "c" (value: u64) ---
	write_cr3         :: proc "c" (value: u64) ---
	read_cr4          :: proc "c" () -> u64 ---
	write_cr4         :: proc "c" (value: u64) ---
	rdmsr             :: proc "c" (msr: u32) -> u64 ---
	wrmsr             :: proc "c" (msr: u32, value: u64) ---
	invlpg            :: proc "c" (address: u64) ---
	wbinvd            :: proc "c" () ---
	zero              :: proc "c" (start, bytes: u64) ---
	@(private)
	bytes_move        :: proc "c" (to, from: rawptr, bytes: int) ---
	cpuid             :: proc "c" (leaf, subleaf: u32, out: ^[4]u32) ---
	stack_switch      :: proc "c" (top: u64, entry: proc "c" () -> !) -> ! ---
	stack_exchange    :: proc "c" (save: ^u64, stack: u64) ---
	@(private)
	stack_begin       :: proc "c" () ---
	load_tr           :: proc "c" (selector: u16) ---
	load_gdt          :: proc "c" (gdtr: rawptr) ---
	load_idt          :: proc "c" (idtr: rawptr) ---
	program_enter     :: proc "c" (entry, stack, argument: u64) -> ! ---
	@(private)
	syscall_entry     :: proc "c" () ---
	get_isr_stub      :: proc "c" (vec: u64) -> u64 ---
	sti_hlt           :: proc "c" () ---
	hlt               :: proc "c" () ---
	pause    :: proc "c" () ---
	mfence   :: proc "c" () ---
	@(private)
	msr_fence :: proc "c" () ---
	poweroff :: proc "c" () ---
}

// Copies min(len(to), len(from)) bytes and returns that count. The slices must not overlap.
// Use it for large copies: the built-in copy ends in a runtime loop that moves one byte at a time.
bytes_copy :: proc "contextless" (to, from: []u8) -> int {
	bytes := min(len(to), len(from))
	bytes_move(raw_data(to), raw_data(from), bytes)
	return bytes
}
