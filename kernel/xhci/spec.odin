#+private
package xhci

// xHCI 1.2, 6.4.6
TRB_NORMAL          :: u32(1)
TRB_SETUP_STAGE     :: u32(2)
TRB_DATA_STAGE      :: u32(3)
TRB_STATUS_STAGE    :: u32(4)
TRB_LINK            :: u32(6)
TRB_ENABLE_SLOT     :: u32(9)
TRB_ADDRESS_DEVICE  :: u32(11)
TRB_CONFIGURE_EP    :: u32(12)
TRB_EVALUATE_CTX    :: u32(13)
TRB_TRANSFER_EVENT  :: u32(32)
TRB_CMD_COMPLETION  :: u32(33)

// xHCI 1.2, 4.11.1
TRB :: struct #packed {
	param:   u64,
	status:  u32,
	control: u32,
}
#assert(size_of(TRB) == 16)

// xHCI 1.2, 6.5
ERST_Entry :: struct #packed {
	ring_base: u64,
	ring_size: u32,
	reserved:  u32,
}
#assert(size_of(ERST_Entry) == 16)

// HID Usage Tables 1.7, 10: usage IDs 0x00 to 0x38 as US QWERTY ASCII
g_hid_normal := [64]u8{
	0,   0,   0,   0,   'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l',
	'm', 'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z', '1', '2',
	'3', '4', '5', '6', '7', '8', '9', '0', '\n', 0x1B, 0x08, '\t', ' ', '-', '=', '[',
	']', '\\', 0,  ';', '\'', '`', ',', '.', '/', 0,   0,   0,   0,   0,   0,   0,
}

g_hid_shift := [64]u8{
	0,   0,   0,   0,   'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L',
	'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', '!', '@',
	'#', '$', '%', '^', '&', '*', '(', ')', '\n', 0x1B, 0x08, '\t', ' ', '_', '+', '{',
	'}', '|', 0,   ':', '"',  '~', '<', '>', '?', 0,   0,   0,   0,   0,   0,   0,
}
