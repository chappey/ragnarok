package uefi

// https://uefi.org/specs/UEFI/2.11/07_Services_Boot_Services.html#efi-boot-services-allocatepages
CONVENTIONAL_MEMORY :: u32(7)

Status :: distinct uintptr
Handle :: distinct rawptr

SUCCESS     :: Status(0)
UNSUPPORTED :: Status(1 << 63 | 3) // https://uefi.org/specs/UEFI/2.11/Apx_D_Status_Codes.html

GUID :: struct {
	data1: u32,
	data2: u16,
	data3: u16,
	data4: [8]u8,
}
#assert(size_of(GUID) == 16)

// https://uefi.org/specs/UEFI/2.11/12_Protocols_Console_Support.html#efi-graphics-output-protocol
GRAPHICS_OUTPUT_PROTOCOL_GUID :: GUID{
	0x9042a9de, 0x23dc, 0x4a38,
	{0x96, 0xfb, 0x7a, 0xde, 0xd0, 0x80, 0x51, 0x6a},
}

// https://uefi.org/specs/UEFI/2.11/09_Protocols_EFI_Loaded_Image.html#efi-loaded-image-protocol
LOADED_IMAGE_PROTOCOL_GUID :: GUID{
	0x5B1B31A1, 0x9562, 0x11D2,
	{0x8E, 0x3F, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B},
}

// https://uefi.org/specs/UEFI/2.11/10_Protocols_Device_Path_Protocol.html#efi-device-path-protocol
DEVICE_PATH_PROTOCOL_GUID :: GUID{
	0x09576E91, 0x6D3F, 0x11D2,
	{0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B},
}

// The header of a device path node. Its data follows.
// https://uefi.org/specs/UEFI/2.11/10_Protocols_Device_Path_Protocol.html#generic-device-path-node-structure
Path_Node :: struct {
	type, subtype: u8,
	length:        [2]u8, // of the whole node, little-endian
}
#assert(size_of(Path_Node) == 4)

PATH_END       :: u8(0x7F)
PATH_MESSAGING :: u8(3)
// https://uefi.org/specs/UEFI/2.11/10_Protocols_Device_Path_Protocol.html#usb-device-paths and the two after it
PATH_USB       :: u8(5)
PATH_USB_CLASS :: u8(15)
PATH_USB_WWID  :: u8(16)

// https://uefi.org/specs/UEFI/2.11/10_Protocols_Device_Path_Protocol.html#hard-drive-media-device-path
Path_Hard_Drive :: struct #packed {
	node:           Path_Node,
	number:         u32,
	start, size:    u64,
	signature:      GUID,
	format:         u8,
	signature_type: u8,
}
#assert(offset_of(Path_Hard_Drive, signature) == 24)
#assert(size_of(Path_Hard_Drive) == 42)

PATH_MEDIA      :: u8(4)
PATH_HARD_DRIVE :: u8(1)
SIGNATURE_GUID  :: u8(2) // the signature is a GPT partition GUID

// https://uefi.org/specs/UEFI/2.11/04_EFI_System_Table.html#industry-standard-configuration-tables
ACPI_20_TABLE_GUID :: GUID{
	0x8868E871, 0xE4F1, 0x11D3,
	{0xBC, 0x22, 0x00, 0x80, 0xC7, 0x3C, 0x88, 0x81},
}

ACPI_10_TABLE_GUID :: GUID{
	0xEB9D2D30, 0x2D88, 0x11D3,
	{0x9A, 0x16, 0x00, 0x90, 0x27, 0x3F, 0xC1, 0x4D},
}

// https://uefi.org/specs/UEFI/2.11/04_EFI_System_Table.html#efi-table-header
Table_Header :: struct {
	signature:   u64,
	revision:    u32,
	header_size: u32,
	crc32:       u32,
	reserved:    u32,
}
#assert(size_of(Table_Header) == 24)

// https://uefi.org/specs/UEFI/2.11/07_Services_Boot_Services.html#efi-boot-services-getmemorymap
Memory_Descriptor :: struct {
	type:           u32,
	_pad:           u32,
	physical_start: u64,
	virtual_start:  u64,
	number_of_pages: u64,
	attribute:      u64,
}
#assert(size_of(Memory_Descriptor) == 40)

// https://uefi.org/specs/UEFI/2.11/12_Protocols_Console_Support.html#efi-graphics-output-protocol
GOP_Mode_Info :: struct {
	version:               u32,
	horizontal_resolution: u32,
	vertical_resolution:   u32,
	pixel_format:          u32,
	pixel_info:            [4]u32,
	pixels_per_scan_line:  u32,
}

GOP_Mode :: struct {
	max_mode:          u32,
	mode:              u32,
	info:              ^GOP_Mode_Info,
	size_of_info:      uintptr,
	frame_buffer_base: u64,
	frame_buffer_size: uintptr,
}

GOP :: struct {
	query_mode: rawptr,
	set_mode:   rawptr,
	blt:        rawptr,
	mode:       ^GOP_Mode,
}

Get_Memory_Map :: #type proc "c" (
	memory_map_size: ^uintptr,
	memory_map:      rawptr,
	map_key:         ^uintptr,
	descriptor_size: ^uintptr,
	descriptor_ver:  ^u32,
) -> Status

Exit_Boot_Services :: #type proc "c" (
	image_handle: Handle,
	map_key:      uintptr,
) -> Status

Locate_Protocol :: #type proc "c" (
	protocol:     ^GUID,
	registration: rawptr,
	iface:        ^rawptr,
) -> Status

Handle_Protocol :: #type proc "c" (
	handle:   Handle,
	protocol: ^GUID,
	iface:    ^rawptr,
) -> Status

// https://uefi.org/specs/UEFI/2.11/09_Protocols_EFI_Loaded_Image.html#efi-loaded-image-protocol
Loaded_Image :: struct {
	revision:          u32,
	_pad0:             u32,
	parent_handle:     Handle,
	system_table:      ^System_Table,
	device_handle:     Handle,
	file_path:         rawptr,
	reserved:          rawptr,
	load_options_size: u32,
	_pad1:             u32,
	load_options:      rawptr,
	image_base:        u64,
	image_size:        u64,
}

// https://uefi.org/specs/UEFI/2.11/04_EFI_System_Table.html#efi-configuration-table
Configuration_Table :: struct {
	vendor_guid:  GUID,
	vendor_table: rawptr,
}

// https://uefi.org/specs/UEFI/2.11/04_EFI_System_Table.html#efi-boot-services-table
// Only the services in use have names. The list ends after the last of them.
Boot_Services :: struct {
	hdr:                Table_Header,
	_:                  [4]rawptr, // task priorities, and pages
	get_memory_map:     Get_Memory_Map,
	_:                  [11]rawptr, // pools, events, and installing protocols
	handle_protocol:    Handle_Protocol,
	_:                  [9]rawptr, // finding handles, and images
	exit_boot_services: Exit_Boot_Services,
	_:                  [10]rawptr, // time, drivers, and opening protocols
	locate_protocol:    Locate_Protocol,
}
#assert(offset_of(Boot_Services, get_memory_map) == 56)
#assert(offset_of(Boot_Services, handle_protocol) == 152)
#assert(offset_of(Boot_Services, exit_boot_services) == 232)
#assert(offset_of(Boot_Services, locate_protocol) == 320)

// https://uefi.org/specs/UEFI/2.11/12_Protocols_Console_Support.html#efi-simple-text-output-protocol
Text_Output :: struct {
	_:            [6]rawptr, // text, modes and colors
	clear_screen: proc "c" (this: ^Text_Output) -> Status,
}
#assert(offset_of(Text_Output, clear_screen) == 48)

// https://uefi.org/specs/UEFI/2.11/04_EFI_System_Table.html#efi-system-table-1
System_Table :: struct {
	hdr:                   Table_Header,
	firmware_vendor:       rawptr,
	firmware_revision:     u32,
	_pad:                  u32,
	console_in_handle:     Handle,
	con_in:                rawptr,
	console_out_handle:    Handle,
	con_out:               ^Text_Output,
	standard_error_handle: Handle,
	std_err:               rawptr,
	runtime_services:        rawptr,
	boot_services:           ^Boot_Services,
	number_of_table_entries: uintptr,
	configuration_table:     [^]Configuration_Table,
}
#assert(size_of(System_Table) == 120)
