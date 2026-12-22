/*
The processor: instructions, descriptor tables, interrupt entry and the TSC.
Follows the AMD64 APM. Imports nothing, so every package may use it.
*/
package arch

@(link_prefix="arch_")
foreign {
	inb      :: proc "c" (port: u16) -> u8 ---
	outb     :: proc "c" (port: u16, val: u8) ---
	inw      :: proc "c" (port: u16) -> u16 ---
	outw     :: proc "c" (port: u16, val: u16) ---
	inl      :: proc "c" (port: u16) -> u32 ---
	outl     :: proc "c" (port: u16, val: u32) ---
	cli               :: proc "c" () ---
	sti               :: proc "c" () ---
	rdtsc             :: proc "c" () -> u64 ---
	read_cr2          :: proc "c" () -> u64 ---
	load_gdt          :: proc "c" () ---
	load_idt          :: proc "c" (idtr: rawptr) ---
	get_isr_stub      :: proc "c" (vec: u64) -> u64 ---
	get_irq0_stub     :: proc "c" () -> u64 ---
	get_spurious_stub :: proc "c" () -> u64 ---
	hlt               :: proc "c" () ---
	pause    :: proc "c" () ---
	mfence   :: proc "c" () ---
	reboot   :: proc "c" () ---
	poweroff :: proc "c" () ---
}
