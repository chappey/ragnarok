#+vet !unused-procedures
package app

import "base:intrinsics"
import "lib:draw/gpu"
import "lib:ipc"
import "lib:sys"

// The way from lib:draw/gpu to the service with the graphics card. That library knows no system calls. Services 96
// [doc:services/96#96]

@(private)
g_card, g_card_peer: sys.Handle // of the connection; 0: there is none
@(private)
g_channel: ^gpu.Channel

CARD_BEGIN_US :: 3_000_000 // our choice: how long a program waits for a service that is just starting
CARD_TURN_US  :: 20_000_000 // our choice: longer than that service waits for the card

// What gpu.open wants to know, after `open`. Empty if there is no card for us.
card_link :: proc "contextless" () -> gpu.Link {
	if g_card == 0 {
		return {}
	}
	at, error := sys.region_map(g_card, {.Read, .Write})
	if error != .None {
		return {}
	}
	g_channel = (^gpu.Channel)(at)
	end := ipc.now_us() + CARD_BEGIN_US
	woken := false
	defer if woken {
		sys.event_raise(ipc.g_start.wake) // whatever else that was for
	}
	for intrinsics.atomic_load(&g_channel.epoch) == 0 {
		if intrinsics.atomic_load(&g_channel.refused) || sys.event_wait(ipc.g_start.wake, end) == .Timeout {
			sys.region_unmap(at, u64(gpu.CHANNEL_BYTES / sys.PAGE_BYTES))
			return {}
		}
		woken = true
	}
	return {g_channel, card_call}
}

@(private)
card_call :: proc "contextless" () -> bool {
	sys.event_raise(g_card_peer)
	end := ipc.now_us() + CARD_TURN_US
	woken := false
	defer if woken {
		sys.event_raise(ipc.g_start.wake)
	}
	for intrinsics.atomic_load(&g_channel.turn) == .Requested {
		if sys.event_wait(ipc.g_start.wake, end) == .Timeout {
			return false
		}
		woken = true
	}
	return true
}
