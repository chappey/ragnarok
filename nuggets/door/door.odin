/*
All that a nugget can ask of the kernel. Everything else goes through the memory it shares, whose
address is the argument of its nugget_main. Foundations 13
*/
package door

@(link_prefix="door_")
foreign {
	// Returns once the signal has been raised, if only by the end of whoever raises it, or when the
	// kernel's clock reaches `until` in microseconds; 0 is never.
	wait  :: proc "c" (handle: u32, until: u64 = 0) ---
	raise :: proc "c" (handle: u32) ---
}
