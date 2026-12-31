package inspect

// The tables: what structures of a fixed size consist of, and what numbers mean.

@(rodata)
g_fields := [Kind][]Field {
	.None = {}, .Root = {}, .Pe_Optional = {}, .Pe_Directories = {}, .Pe_Sections = {}, .Png_Chunk = {}, .Png_Text = {},
	.Jpeg_Segment = {}, .Jpeg_Quantization = {}, .Jpeg_Huffman = {}, .Ebml_Master = {}, .Zip_File = {}, .Zip_Local = {},
	.Zip_Central = {}, .Zip_Entry = {}, .Wasm_Section = {}, .Wasm_Item = {}, .Pdf_Entries = {}, .Pdf_Dictionary = {},
	// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#ms-dos-stub-image-only
	.Pe_Dos = {{"Signature", 2, .Characters, .None}, {"For MS-DOS", 58, .Size, .None}, {"Offset of the PE signature", 4, .Hex_Le, .None}},
	// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#coff-file-header-object-and-image
	.Pe_Coff = {
		{"Machine", 2, .Hex_Le, .Pe_Machine},
		{"NumberOfSections", 2, .Uint_Le, .None},
		{"TimeDateStamp", 4, .Unix_Le, .None},
		{"PointerToSymbolTable", 4, .Hex_Le, .None},
		{"NumberOfSymbols", 4, .Uint_Le, .None},
		{"SizeOfOptionalHeader", 2, .Uint_Le, .None},
		{"Characteristics", 2, .Hex_Le, .None},
	},
	// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#section-table-section-headers
	.Pe_Section = {
		{"Name", 8, .Characters, .None},
		{"VirtualSize", 4, .Uint_Le, .None},
		{"VirtualAddress", 4, .Hex_Le, .None},
		{"SizeOfRawData", 4, .Uint_Le, .None},
		{"PointerToRawData", 4, .Hex_Le, .None},
		{"PointerToRelocations", 4, .Hex_Le, .None},
		{"PointerToLinenumbers", 4, .Hex_Le, .None},
		{"NumberOfRelocations", 2, .Uint_Le, .None},
		{"NumberOfLinenumbers", 2, .Uint_Le, .None},
		{"Characteristics", 4, .Hex_Le, .None},
	},
	// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#optional-header-data-directories-image-only
	.Pe_Directory = {{"VirtualAddress", 4, .Hex_Le, .None}, {"Size", 4, .Uint_Le, .None}},
	// https://www.w3.org/TR/png-3/#11IHDR
	.Png_Header = {
		{"Width", 4, .Uint_Be, .None},
		{"Height", 4, .Uint_Be, .None},
		{"Bit depth", 1, .Uint_Be, .None},
		{"Color type", 1, .Uint_Be, .Png_Color},
		{"Compression method", 1, .Uint_Be, .None},
		{"Filter method", 1, .Uint_Be, .None},
		{"Interlace method", 1, .Uint_Be, .Png_Interlace},
	},
	// https://www.w3.org/TR/png-3/#11pHYs
	.Png_Physical = {{"X axis", 4, .Uint_Be, .None}, {"Y axis", 4, .Uint_Be, .None}, {"Unit", 1, .Uint_Be, .Png_Unit}},
	// https://www.w3.org/TR/png-3/#11tIME
	.Png_Time = {
		{"Year", 2, .Uint_Be, .None}, {"Month", 1, .Uint_Be, .None}, {"Day", 1, .Uint_Be, .None},
		{"Hour", 1, .Uint_Be, .None}, {"Minute", 1, .Uint_Be, .None}, {"Second", 1, .Uint_Be, .None},
	},
	// https://www.w3.org/TR/png-3/#11cHRM
	.Png_Chroma = {
		{"White point x", 4, .Uint_Be, .None}, {"White point y", 4, .Uint_Be, .None},
		{"Red x", 4, .Uint_Be, .None}, {"Red y", 4, .Uint_Be, .None},
		{"Green x", 4, .Uint_Be, .None}, {"Green y", 4, .Uint_Be, .None},
		{"Blue x", 4, .Uint_Be, .None}, {"Blue y", 4, .Uint_Be, .None},
	},
	// https://www.w3.org/TR/png-3/#acTL-chunk
	.Png_Animation = {{"num_frames", 4, .Uint_Be, .None}, {"num_plays", 4, .Uint_Be, .None}},
	// https://www.w3.org/TR/png-3/#fcTL-chunk
	.Png_Frame = {
		{"sequence_number", 4, .Uint_Be, .None},
		{"width", 4, .Uint_Be, .None},
		{"height", 4, .Uint_Be, .None},
		{"x_offset", 4, .Uint_Be, .None},
		{"y_offset", 4, .Uint_Be, .None},
		{"delay_num", 2, .Uint_Be, .None},
		{"delay_den", 2, .Uint_Be, .None},
		{"dispose_op", 1, .Uint_Be, .None},
		{"blend_op", 1, .Uint_Be, .None},
	},
	// ITU-T T.81, B.2.2 and B.2.3
	.Jpeg_Component = {{"Identifier", 1, .Uint_Be, .None}, {"Sampling factors", 1, .Halves, .None}, {"Quantization table", 1, .Uint_Be, .None}},
	.Jpeg_Selector = {{"Identifier", 1, .Uint_Be, .None}, {"DC table, AC table", 1, .Halves, .None}},
	// [spec:zip-appnote#4.3.16], [spec:zip-appnote#4.3.14] and [spec:zip-appnote#4.3.15]
	.Zip_End = {
		{"Signature", 4, .Hex_Le, .None},
		{"Number of this disk", 2, .Uint_Le, .None},
		{"Disk with the directory", 2, .Uint_Le, .None},
		{"Entries on this disk", 2, .Uint_Le, .None},
		{"Entries", 2, .Uint_Le, .None},
		{"Size of the directory", 4, .Uint_Le, .None},
		{"Offset of the directory", 4, .Hex_Le, .None},
		{"Length of the comment", 2, .Uint_Le, .None},
	},
	.Zip_End_64 = {
		{"Signature", 4, .Hex_Le, .None},
		{"Size of this record", 8, .Uint_Le, .None},
		{"Made by version", 2, .Uint_Le, .None},
		{"Version needed", 2, .Uint_Le, .None},
		{"Number of this disk", 4, .Uint_Le, .None},
		{"Disk with the directory", 4, .Uint_Le, .None},
		{"Entries on this disk", 8, .Uint_Le, .None},
		{"Entries", 8, .Uint_Le, .None},
		{"Size of the directory", 8, .Uint_Le, .None},
		{"Offset of the directory", 8, .Hex_Le, .None},
	},
	.Zip_Locator = {
		{"Signature", 4, .Hex_Le, .None},
		{"Disk with the ZIP64 end", 4, .Uint_Le, .None},
		{"Offset of the ZIP64 end", 8, .Hex_Le, .None},
		{"Number of disks", 4, .Uint_Le, .None},
	},
}

Names :: enum u8 {
	None,
	Pe_Magic,
	Pe_Machine,
	Pe_Subsystem,
	Png_Color,
	Png_Interlace,
	Png_Unit,
	Png_Intent,
	Jfif_Units,
	Zip_Method,
	Track_Type,
	Wasm_Kind,
}

Name :: struct {
	value: u64,
	name:  string,
}

@(private="file", rodata)
g_names := [Names][]Name {
	.None = {},
	// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#optional-header-image-only
	.Pe_Magic = {{0x10B, "PE32"}, {0x20B, "PE32+"}},
	// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#machine-types
	.Pe_Machine = {
		{0x8664, "x64"}, {0x14C, "Intel 386"}, {0xAA64, "ARM64"}, {0x1C0, "ARM"}, {0x1C4, "ARM Thumb-2"}, {0xEBC, "EFI byte code"},
		{0x5064, "RISC-V 64"}, {0x200, "Itanium"},
	},
	// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#windows-subsystem
	.Pe_Subsystem = {
		{1, "native"}, {2, "Windows, graphical"}, {3, "Windows, console"}, {5, "OS/2"}, {7, "POSIX"}, {9, "Windows CE"},
		{10, "EFI application"}, {11, "EFI boot driver"}, {12, "EFI run-time driver"}, {13, "EFI ROM"}, {14, "Xbox"},
		{16, "boot application"},
	},
	// https://www.w3.org/TR/png-3/#11IHDR
	.Png_Color = {{0, "gray"}, {2, "color"}, {3, "palette"}, {4, "gray, alpha"}, {6, "color, alpha"}},
	.Png_Interlace = {{0, "none"}, {1, "Adam7"}},
	// https://www.w3.org/TR/png-3/#11pHYs
	.Png_Unit = {{0, "unknown"}, {1, "meter"}},
	// https://www.w3.org/TR/png-3/#11sRGB
	.Png_Intent = {{0, "perceptual"}, {1, "relative colorimetric"}, {2, "saturation"}, {3, "absolute colorimetric"}},
	// [spec:jfif-1.02], "JPEG File Interchange Format Specification"
	.Jfif_Units = {{0, "none"}, {1, "per inch"}, {2, "per cm"}},
	// [spec:zip-appnote#4.4.5]
	.Zip_Method = {
		{0, "stored"}, {8, "deflated"}, {9, "Deflate64"}, {12, "BZIP2"}, {14, "LZMA"}, {93, "Zstandard"}, {95, "XZ"}, {98, "PPMd"},
		{99, "encrypted"},
	},
	// RFC 9559, 5.1.4.1.3
	.Track_Type = {
		{1, "video"}, {2, "audio"}, {3, "complex"}, {16, "logo"}, {17, "subtitle"}, {18, "buttons"}, {32, "control"}, {33, "metadata"},
	},
	// https://webassembly.github.io/spec/core/binary/modules.html#binary-import
	.Wasm_Kind = {{0, "function"}, {1, "table"}, {2, "memory"}, {3, "global"}, {4, "tag"}},
}

name_of :: proc "contextless" (names: Names, value: u64) -> string {
	for entry in g_names[names] {
		if entry.value == value {
			return entry.name
		}
	}
	return ""
}
