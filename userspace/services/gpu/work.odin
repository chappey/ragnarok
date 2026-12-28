package gpu_service

import "lib:ipc"

/*
What goes to the card in one turn: commands for the kernel, the words that some of them submit, and what is moved to and
from resources. When any of the three is full it is sent, and the next begins. All words are made here and in setup.odin.

The words are those of virgl, which QEMU hands to virglrenderer: https://gitlab.freedesktop.org/virgl/virglrenderer,
src/virgl_protocol.h. What they set stays set from one Submit to the next.
*/

Work :: struct {
	card:     ^ipc.Gpu_Card,
	data:     [^]u8,
	most:     int, // bytes of it. The kernel says how many there are, as a small machine has fewer
	send:     proc "contextless" () -> bool, // gives the turn to the kernel, and returns when it is ours again
	commands: int,
	words:    int,
	sealed:   int, // words before this are in a command
	staged:   int, // bytes of `data`
	failed:   bool, // the card has forgotten everything, or is about to. Nothing helps but to begin anew
}

work_send :: proc "contextless" (w: ^Work) -> bool {
	work_seal(w)
	if w.commands > 0 && !w.failed {
		w.card.count = u32(w.commands)
		w.failed = !w.send()
	}
	w.commands, w.words, w.sealed, w.staged = 0, 0, 0, 0
	return !w.failed
}

// What was written so far becomes a command, so that what comes next is done after it.
work_seal :: proc "contextless" (w: ^Work) {
	if w.words > w.sealed {
		w.card.commands[w.commands] = {op = .Submit, at = u64(w.sealed), count = u32(w.words - w.sealed)}
		w.commands += 1
		w.sealed = w.words
	}
}

work_command :: proc "contextless" (w: ^Work, c: ipc.Gpu_Command) {
	if w.commands + 2 >= ipc.GPU_COMMANDS_MOST { // one for the words before it, and one stays free for work_seal
		work_send(w)
	}
	work_seal(w)
	w.card.commands[w.commands] = c
	w.commands += 1
}

// Room for so many bytes that go to a resource, or come from one, with the one command after this. It may send what is
// there, and that command then never does: or else the room would be given away before it was used.
work_stage :: proc "contextless" (w: ^Work, bytes: int) -> (at: int, ok: bool) {
	if bytes < 0 || bytes > w.most {
		return
	}
	if w.staged + bytes > w.most || w.commands + 6 >= ipc.GPU_COMMANDS_MOST {
		work_send(w)
	}
	at = w.staged
	w.staged = min((w.staged + bytes + 63) &~ 63, w.most)
	return at, true
}

// Before a group of words that belong together
work_room :: proc "contextless" (w: ^Work, words: int) {
	if w.words + words > ipc.GPU_WORDS_MOST {
		work_send(w)
	}
}

// One command of virgl. Its first word says how many follow.
put :: proc "contextless" (w: ^Work, command: Virgl, object: Object, words: ..u32) {
	put_word(w, u32(command) | u32(object) << 8 | u32(len(words)) << 16)
	for word in words {
		put_word(w, word)
	}
}

put_word :: #force_inline proc "contextless" (w: ^Work, word: u32) {
	w.card.words.words[w.words] = word
	w.words += 1
}

bits :: #force_inline proc "contextless" (x: f32) -> u32 {
	return transmute(u32)x
}

Virgl :: enum u32 {
	Create_Object         = 1,
	Bind_Object           = 2,
	Destroy_Object        = 3,
	Set_Viewport          = 4,
	Set_Framebuffer       = 5,
	Set_Vertex_Buffers    = 6,
	Clear                 = 7,
	Draw                  = 8,
	Set_Sampler_Views     = 10,
	Set_Index_Buffer      = 11,
	Set_Constants         = 12,
	Bind_Sampler_States   = 18,
	Bind_Shader           = 31,
}

Object :: enum u32 {
	None            = 0,
	Blend           = 1,
	Rasterizer      = 2,
	Depth           = 3,
	Shader          = 4,
	Vertex_Elements = 5,
	Sampler_View    = 6,
	Sampler_State   = 7,
	Surface         = 8,
}

VERTEX_STAGE   :: 0
FRAGMENT_STAGE :: 1
