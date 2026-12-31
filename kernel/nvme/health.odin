package nvme

import "base:intrinsics"
import "kernel:arch"
import "kernel:thread"

// The SMART / Health log of a disk. Read periodically and never waited for, as the telemetry must not block on a disk
// that does not respond. [doc:drivers#8] (8.9)

@(private)
HEALTH_US :: u64(60_000_000) // our choice: the wear changes once an hour at most, the temperature sooner

Health :: struct {
	is_known:           bool,
	is_lost:            bool, // the disk is offline. [doc:drivers#8] (8.6)
	warnings:           u8, // the bits of Critical Warning. [spec:nvme-base-2.4#5.2.13.1.3]
	degrees:            u32, // Celsius, or 0 if not reported
	spare, spare_least: u32, // percent
	used:               u32, // percent; may be more than 100
	written:            u64, // bytes
	hours:              u64,
	power_cuts:         u64,
	errors:             u64,
}

// The Get Log Page command. The admin queue must have no other command in flight.
@(private)
health_command :: proc "contextless" (c: ^Ctrl) -> SQE {
	return {
		opcode = ADMIN_GET_LOG_PAGE,
		nsid   = max(u32), // the whole controller
		prp1   = c.health_page,
		cdw10  = u32(size_of(Health_Log) / 4 - 1) << 16 | LOG_HEALTH, // 0-based, in dwords
	}
}

@(private)
health_parse :: proc "contextless" (c: ^Ctrl, ok: bool) {
	most :: proc "contextless" (count: u128) -> u64 {
		return u64(min(count, u128(max(u64))))
	}
	c.health = {}
	if !ok {
		return // the log is not supported
	}
	h := (^Health_Log)(uintptr(c.health_page))^
	c.health = {
		is_known    = true,
		warnings    = h.warnings,
		degrees     = u32(h.kelvins) - 273 if h.kelvins > 273 else 0,
		spare       = u32(h.spare),
		spare_least = u32(h.spare_least),
		used        = u32(h.used),
		written     = most(min(h.written, u128(max(u64))) * 512_000),
		hours       = most(h.hours),
		power_cuts  = most(h.power_cuts),
		errors      = most(h.errors),
	}
}

// Returns the last known health of the disk with that `driver_data`, and starts a refresh if it is due. Not ok if it is
// not an NVMe disk.
health :: proc "contextless" (driver_data: rawptr) -> (h: Health, ok: bool) {
	for &c in g_ctrls[:g_count] {
		if driver_data == &c {
			health_refresh(&c)
			return c.health, true
		}
	}
	return
}

@(private)
health_refresh :: proc "contextless" (c: ^Ctrl) {
	if intrinsics.atomic_load(&c.recovery.taken) { // a reset is running, which can take long
		return
	}
	thread.mutex_lock(&c.recovery) // a reset uses the same queue
	defer thread.mutex_unlock(&c.recovery)
	if c.lost || intrinsics.atomic_load(&c.stopping) {
		c.health = {is_lost = c.lost}
		return
	}
	now := arch.tsc_us()
	if c.health_asked {
		// Its interrupt wakes a thread of pair 0, which finds no completion and waits again.
		if cqe, done := queue_pop(&c.admin); done {
			health_parse(c, cqe.status >> 1 == 0)
			c.health_asked = false
		} else if now >= c.health_us + COMMAND_MS * 1000 {
			c.health = {} // the last values are out of date
		}
	} else if now >= c.health_us + HEALTH_US {
		cmd := health_command(c)
		queue_push(&c.admin, &cmd)
		c.health_asked, c.health_us = true, now
	}
}
