#+vet !unused-procedures
package gpu

/*
What a program and the service with the graphics card share: a page or more with a list of orders, and room for vertices,
texels and pictures. Only one side has it at a time. The service trusts nothing here, and says no word of its own language:
there are no shaders to send, only the kinds of Shading there are. It makes no system call, so a test on a host can have both
sides. Services 96
*/
// [doc:services/96#96]

ORDERS_MOST       :: 640 // our choice: more go in a second turn
CHANNEL_BYTES     :: 9 << 20 // our choice: a picture of 1920 by 1080 comes back in one turn, and a larger one in parts
CHANNEL_DATA_MOST :: CHANNEL_BYTES - size_of(Channel)
INDICES_TURN_MOST :: 6 << 20 // our choice: 2 million triangles. A turn of one program holds up the others, and the screen

Turn :: enum u32 {
	Idle,
	Requested, // by the program
	Responded, // by the service
}

Channel :: struct #align (4096) {
	turn:       Turn,
	refused:    b32, // by the service, once and for all: there is no room for one more program
	epoch:      u32, // the same; 0 until it has looked. With another one, all that was made before is gone
	data_bytes: u32, // the same: how much of what is behind this can be used, which can be less than there is
	// The response
	error:      Error,
	done:       u32, // orders before the one that was wrong
	// The request
	count:      u32,
	orders:     [ORDERS_MOST]Order,
}
#assert(CHANNEL_DATA_MOST >= 1920 * 1080 * 4)

Order_Op :: enum u32 {
	None,
	Make_Buffer, // `kind` Vertex or Index, of `count` things
	Make_Texture, // `width`, `height`, and `levels` smaller copies. What was made has its number in `id` afterwards
	Make_Target, // of `width` and `height`, with colors unless Depth_Only, and all of it is empty
	Release,
	Write, // `count` bytes from `at` into `id`: a buffer from byte `first` on; a texture or the colors of a target from row `first` on
	Begin, // drawing into the target `id`. A Frame is at `at`
	Draw,
	End,
	Read, // `count` rows of the target `id`, from row `first` on, to `at`
}

Order_Flag :: enum u32 {
	Depth_Only, // Make_Target
	Nearest, // Make_Texture, as is the next
	Clamp,
	Keeps, // Begin: what is in the target stays
	Rows, // Begin: a color for each row is at `rows`, and `clear_color` counts for nothing
	Cull_Back, // Draw, as are all that follow
	Cull_Front,
	No_Depth_Test,
	No_Depth_Write,
	Blend,
	Wireframe,
}
Order_Flags :: bit_set[Order_Flag; u32]

// Whatever an order does not use counts for nothing. There is no union, so nothing can be read as what it is not.
Order :: struct {
	op:                Order_Op,
	flags:             Order_Flags,
	id:                u32,
	at:                u32, // from the start of the data, and a multiple of 4
	first, count:      u32,
	level:             u32, // Write to a texture
	kind:              u32, // a Buffer_Kind
	width, height:     u32,
	levels:            u32,
	rows:              u32,
	clear_color:       u32, // 0x00RRGGBB
	clear_depth:       f32,
	shadows:           u32, // Begin: the target with the picture that the sun has, or 0
	// Draw: `count` indices from `first` on
	vertices, indices: u32,
	texture:           u32, // or 0
	shading:           u32, // a Shading
	depth_bias:        f32,
	using uniforms:    Uniforms,
}

/*
The way to the service, which whoever opens a Context can give it. `call` says that it is our turn no more, and returns once
it is again. It returns false if that will never be.
*/
Link :: struct {
	channel: ^Channel, // nil: there is no card, or no service for it
	call:    proc "contextless" () -> bool,
}

channel_data :: proc "contextless" (channel: ^Channel) -> [^]u8 {
	return ([^]u8)(channel)[size_of(Channel):]
}
