package inspect

import "lib:fmt"

// Matroska and WebM files: elements within elements. RFC 8794 has their form, and RFC 9559 what they are.

@(private="file")
EBML :: 0x1A45DFA3
@(private="file")
SEGMENT :: 0x18538067
@(private="file")
CLUSTER :: 0x1F43B675

@(private="file")
Type :: enum u8 { // RFC 8794, 7
	Binary,
	Master,
	Uint,
	Int,
	Float,
	Text,
	Date,
	Block, // RFC 9559, 10
	Id, // of an element
	Place, // from the start of what is in the Segment. RFC 9559, 16
	Track,
}

@(private="file")
Element :: struct {
	id:   u32,
	type: Type,
	name: string,
}

// By their numbers. RFC 8794, 11.2 and 11.3, and RFC 9559, 5.1
@(private="file", rodata)
g_elements := [?]Element {
	{0x80, .Master, "ChapterDisplay"}, {0x83, .Track, "TrackType"}, {0x85, .Text, "ChapString"},
	{0x86, .Text, "CodecID"}, {0x88, .Uint, "FlagDefault"}, {0x91, .Uint, "ChapterTimeStart"},
	{0x92, .Uint, "ChapterTimeEnd"}, {0x96, .Uint, "CueRefTime"}, {0x98, .Uint, "ChapterFlagHidden"},
	{0x9A, .Uint, "FlagInterlaced"}, {0x9B, .Uint, "BlockDuration"}, {0x9C, .Uint, "FlagLacing"},
	{0x9D, .Uint, "FieldOrder"}, {0x9F, .Uint, "Channels"}, {0xA0, .Master, "BlockGroup"}, {0xA1, .Block, "Block"},
	{0xA3, .Block, "SimpleBlock"}, {0xA4, .Binary, "CodecState"}, {0xA5, .Binary, "BlockAdditional"},
	{0xA6, .Master, "BlockMore"}, {0xA7, .Uint, "Position"}, {0xAB, .Uint, "PrevSize"}, {0xAE, .Master, "TrackEntry"},
	{0xB0, .Uint, "PixelWidth"}, {0xB2, .Uint, "CueDuration"}, {0xB3, .Uint, "CueTime"},
	{0xB5, .Float, "SamplingFrequency"}, {0xB6, .Master, "ChapterAtom"}, {0xB7, .Master, "CueTrackPositions"},
	{0xB9, .Uint, "FlagEnabled"}, {0xBA, .Uint, "PixelHeight"}, {0xBB, .Master, "CuePoint"},
	{0xBF, .Binary, "CRC-32"}, {0xD7, .Uint, "TrackNumber"}, {0xDB, .Master, "CueReference"},
	{0xE0, .Master, "Video"}, {0xE1, .Master, "Audio"}, {0xE2, .Master, "TrackOperation"},
	{0xE3, .Master, "TrackCombinePlanes"}, {0xE4, .Master, "TrackPlane"}, {0xE5, .Uint, "TrackPlaneUID"},
	{0xE6, .Uint, "TrackPlaneType"}, {0xE7, .Uint, "Timestamp"}, {0xE9, .Master, "TrackJoinBlocks"},
	{0xEA, .Uint, "CueCodecState"}, {0xEC, .Binary, "Void"}, {0xED, .Uint, "TrackJoinUID"},
	{0xEE, .Uint, "BlockAddID"}, {0xF0, .Uint, "CueRelativePosition"}, {0xF1, .Place, "CueClusterPosition"},
	{0xF7, .Uint, "CueTrack"}, {0xFA, .Uint, "ReferencePriority"}, {0xFB, .Int, "ReferenceBlock"},
	{0x41A4, .Text, "BlockAddIDName"}, {0x41E4, .Master, "BlockAdditionMapping"}, {0x41E7, .Uint, "BlockAddIDType"},
	{0x41ED, .Binary, "BlockAddIDExtraData"}, {0x41F0, .Uint, "BlockAddIDValue"}, {0x4254, .Uint, "ContentCompAlgo"},
	{0x4255, .Binary, "ContentCompSettings"}, {0x4281, .Master, "DocTypeExtension"}, {0x4282, .Text, "DocType"},
	{0x4283, .Text, "DocTypeExtensionName"}, {0x4284, .Uint, "DocTypeExtensionVersion"},
	{0x4285, .Uint, "DocTypeReadVersion"}, {0x4286, .Uint, "EBMLVersion"}, {0x4287, .Uint, "DocTypeVersion"},
	{0x42F2, .Uint, "EBMLMaxIDLength"}, {0x42F3, .Uint, "EBMLMaxSizeLength"}, {0x42F7, .Uint, "EBMLReadVersion"},
	{0x437C, .Text, "ChapLanguage"}, {0x437D, .Text, "ChapLanguageBCP47"}, {0x437E, .Text, "ChapCountry"},
	{0x4444, .Binary, "SegmentFamily"}, {0x4461, .Date, "DateUTC"}, {0x447A, .Text, "TagLanguage"},
	{0x447B, .Text, "TagLanguageBCP47"}, {0x4484, .Uint, "TagDefault"}, {0x4485, .Binary, "TagBinary"},
	{0x4487, .Text, "TagString"}, {0x4489, .Float, "Duration"}, {0x450D, .Binary, "ChapProcessPrivate"},
	{0x45A3, .Text, "TagName"}, {0x45B9, .Master, "EditionEntry"}, {0x45BC, .Uint, "EditionUID"},
	{0x45DB, .Uint, "EditionFlagDefault"}, {0x45DD, .Uint, "EditionFlagOrdered"}, {0x465C, .Binary, "FileData"},
	{0x4660, .Text, "FileMediaType"}, {0x466E, .Text, "FileName"}, {0x467E, .Text, "FileDescription"},
	{0x46AE, .Uint, "FileUID"}, {0x47E1, .Uint, "ContentEncAlgo"}, {0x47E2, .Binary, "ContentEncKeyID"},
	{0x47E7, .Master, "ContentEncAESSettings"}, {0x47E8, .Uint, "AESSettingsCipherMode"},
	{0x4D80, .Text, "MuxingApp"}, {0x4DBB, .Master, "Seek"}, {0x5031, .Uint, "ContentEncodingOrder"},
	{0x5032, .Uint, "ContentEncodingScope"}, {0x5033, .Uint, "ContentEncodingType"},
	{0x5034, .Master, "ContentCompression"}, {0x5035, .Master, "ContentEncryption"}, {0x536E, .Text, "Name"},
	{0x5378, .Uint, "CueBlockNumber"}, {0x53AB, .Id, "SeekID"}, {0x53AC, .Place, "SeekPosition"},
	{0x53B8, .Uint, "StereoMode"}, {0x53B9, .Uint, "OldStereoMode"}, {0x53C0, .Uint, "AlphaMode"},
	{0x54AA, .Uint, "PixelCropBottom"}, {0x54B0, .Uint, "DisplayWidth"}, {0x54B2, .Uint, "DisplayUnit"},
	{0x54BA, .Uint, "DisplayHeight"}, {0x54BB, .Uint, "PixelCropTop"}, {0x54CC, .Uint, "PixelCropLeft"},
	{0x54DD, .Uint, "PixelCropRight"}, {0x55AA, .Uint, "FlagForced"}, {0x55AB, .Uint, "FlagHearingImpaired"},
	{0x55AC, .Uint, "FlagVisualImpaired"}, {0x55AD, .Uint, "FlagTextDescriptions"}, {0x55AE, .Uint, "FlagOriginal"},
	{0x55AF, .Uint, "FlagCommentary"}, {0x55B0, .Master, "Colour"}, {0x55B1, .Uint, "MatrixCoefficients"},
	{0x55B2, .Uint, "BitsPerChannel"}, {0x55B3, .Uint, "ChromaSubsamplingHorz"},
	{0x55B4, .Uint, "ChromaSubsamplingVert"}, {0x55B5, .Uint, "CbSubsamplingHorz"},
	{0x55B6, .Uint, "CbSubsamplingVert"}, {0x55B7, .Uint, "ChromaSitingHorz"}, {0x55B8, .Uint, "ChromaSitingVert"},
	{0x55BA, .Uint, "TransferCharacteristics"}, {0x55BB, .Uint, "Primaries"}, {0x55BC, .Uint, "MaxCLL"},
	{0x55BD, .Uint, "MaxFALL"}, {0x55D0, .Master, "MasteringMetadata"}, {0x55D1, .Float, "PrimaryRChromaticityX"},
	{0x55D2, .Float, "PrimaryRChromaticityY"}, {0x55D3, .Float, "PrimaryGChromaticityX"},
	{0x55D4, .Float, "PrimaryGChromaticityY"}, {0x55D5, .Float, "PrimaryBChromaticityX"},
	{0x55D6, .Float, "PrimaryBChromaticityY"}, {0x55D7, .Float, "WhitePointChromaticityX"},
	{0x55D8, .Float, "WhitePointChromaticityY"}, {0x55D9, .Float, "LuminanceMax"}, {0x55DA, .Float, "LuminanceMin"},
	{0x55EE, .Uint, "MaxBlockAdditionID"}, {0x5654, .Text, "ChapterStringUID"}, {0x56AA, .Uint, "CodecDelay"},
	{0x56BB, .Uint, "SeekPreRoll"}, {0x5741, .Text, "WritingApp"}, {0x61A7, .Master, "AttachedFile"},
	{0x6240, .Master, "ContentEncoding"}, {0x6264, .Uint, "BitDepth"}, {0x63A2, .Binary, "CodecPrivate"},
	{0x63C0, .Master, "Targets"}, {0x63C3, .Uint, "ChapterPhysicalEquiv"}, {0x63C4, .Uint, "TagChapterUID"},
	{0x63C5, .Uint, "TagTrackUID"}, {0x63C6, .Uint, "TagAttachmentUID"}, {0x63C9, .Uint, "TagEditionUID"},
	{0x63CA, .Text, "TargetType"}, {0x6624, .Master, "TrackTranslate"}, {0x66A5, .Binary, "TrackTranslateTrackID"},
	{0x66BF, .Uint, "TrackTranslateCodec"}, {0x66FC, .Uint, "TrackTranslateEditionUID"},
	{0x67C8, .Master, "SimpleTag"}, {0x68CA, .Uint, "TargetTypeValue"}, {0x6911, .Master, "ChapProcessCommand"},
	{0x6922, .Uint, "ChapProcessTime"}, {0x6924, .Master, "ChapterTranslate"}, {0x6933, .Binary, "ChapProcessData"},
	{0x6944, .Master, "ChapProcess"}, {0x6955, .Uint, "ChapProcessCodecID"}, {0x69A5, .Binary, "ChapterTranslateID"},
	{0x69BF, .Uint, "ChapterTranslateCodec"}, {0x69FC, .Uint, "ChapterTranslateEditionUID"},
	{0x6D80, .Master, "ContentEncodings"}, {0x6E67, .Binary, "ChapterSegmentUUID"},
	{0x6EBC, .Uint, "ChapterSegmentEditionUID"}, {0x7373, .Master, "Tag"}, {0x7384, .Text, "SegmentFilename"},
	{0x73A4, .Binary, "SegmentUUID"}, {0x73C4, .Uint, "ChapterUID"}, {0x73C5, .Uint, "TrackUID"},
	{0x7446, .Uint, "AttachmentLink"}, {0x75A1, .Master, "BlockAdditions"}, {0x75A2, .Int, "DiscardPadding"},
	{0x7670, .Master, "Projection"}, {0x7671, .Uint, "ProjectionType"}, {0x7672, .Binary, "ProjectionPrivate"},
	{0x7673, .Float, "ProjectionPoseYaw"}, {0x7674, .Float, "ProjectionPosePitch"},
	{0x7675, .Float, "ProjectionPoseRoll"}, {0x78B5, .Float, "OutputSamplingFrequency"}, {0x7BA9, .Text, "Title"},
	{0x22B59C, .Text, "Language"}, {0x22B59D, .Text, "LanguageBCP47"}, {0x23314F, .Float, "TrackTimestampScale"},
	{0x234E7A, .Uint, "DefaultDecodedFieldDuration"}, {0x23E383, .Uint, "DefaultDuration"},
	{0x258688, .Text, "CodecName"}, {0x2AD7B1, .Uint, "TimestampScale"}, {0x2EB524, .Binary, "UncompressedFourCC"},
	{0x3C83AB, .Text, "PrevFilename"}, {0x3CB923, .Binary, "PrevUUID"}, {0x3E83BB, .Text, "NextFilename"},
	{0x3EB923, .Binary, "NextUUID"}, {0x1043A770, .Master, "Chapters"}, {0x114D9B74, .Master, "SeekHead"},
	{0x1254C367, .Master, "Tags"}, {0x1549A966, .Master, "Info"}, {0x1654AE6B, .Master, "Tracks"},
	{0x18538067, .Master, "Segment"}, {0x1941A469, .Master, "Attachments"}, {0x1A45DFA3, .Master, "EBML"},
	{0x1C53BB6B, .Master, "Cues"}, {0x1F43B675, .Master, "Cluster"},
}

@(private="file")
element_of :: proc "contextless" (id: u32) -> Element {
	low, high := 0, len(g_elements)
	for low < high {
		middle := (low + high) / 2
		if g_elements[middle].id < id {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return g_elements[low] if low < len(g_elements) && g_elements[low].id == id else {id, .Binary, "Unknown element"}
}

// Those that stand in the Segment itself, or in nothing. A Cluster that does not say its size ends in front of one.
// RFC 9559, 4.5 and 5.1
@(private="file")
is_outer :: proc "contextless" (id: u32) -> bool {
	switch id {
	case EBML, SEGMENT, CLUSTER, 0x114D9B74, 0x1549A966, 0x1654AE6B, 0x1C53BB6B, 0x1941A469, 0x1043A770, 0x1254C367: return true
	}
	return false
}

// The number and the size in front of an element. RFC 8794, 4 to 6
@(private="file")
head_read :: proc "contextless" (at: int) -> (id: u32, head, size: int, known, ok: bool) {
	number :: proc "contextless" (b: []u8, keep: bool) -> (value: u64, width: int) {
		if len(b) == 0 || b[0] == 0 {
			return
		}
		width = 1
		for b[0] << uint(width - 1) & 0x80 == 0 {
			width += 1
		}
		if width > len(b) {
			return 0, 0
		}
		value = u64(b[0]) if keep else u64(b[0]) & (0xFF >> uint(width))
		for c in b[1:width] {
			value = value << 8 | u64(c)
		}
		return
	}
	b: [12]u8
	bytes := b[:bytes_get(at, b[:])]
	name, name_width := number(bytes, keep = true)
	if name_width == 0 || name_width > 4 {
		return
	}
	count, width := number(bytes[name_width:], keep = false)
	if width == 0 {
		return
	}
	known = count != 1 << uint(7 * width) - 1 // RFC 8794, 6.2
	return u32(name), name_width + width, int(count) if known else 0, known, true
}

// One element. A Cluster without a size gets one once what follows it is found, with `extra` set until then.
ebml_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	end := n.at + n.size
	if n.next_at == 0 {
		n.next_at = n.at + n.head
	}
	at := n.next_at
	if at >= end {
		n.state = .Done
		return
	}
	id, head, size, known, ok := head_read(at)
	if n.is_endless && ok && is_outer(id) {
		n.size, n.state = at - n.at, .Done
		return
	}
	if n.extra != 0 {
		if ok && is_outer(id) {
			node_get(n.last).size = at - node_get(n.last).at
			n.extra = 0
		} else if ok && known {
			n.next_at = place_add(at, head + size)
		} else {
			n.next_at = end // what is wrong shows in there
		}
		return
	}
	if !ok {
		node_add(index, "No element", at, end - at, .Size).problem = .Damaged
		n.state = .Done
		return
	}
	element := element_of(id)
	look, kind := Look.Bytes, Kind.None
	switch element.type {
	case .Binary:
	case .Master: look, kind = .Size, .Ebml_Master
	case .Uint, .Place, .Track: look = .Uint_Be
	case .Int:    look = .Int_Be
	case .Float:  look = .Float_Be
	case .Text:   look = .Characters
	case .Date:   look = .Ebml_Date
	case .Block:  look = .Ebml_Block
	case .Id:     look = .Hex_Be
	}
	whole := place_add(head, size)
	endless := !known && (id == SEGMENT || id == CLUSTER)
	if endless {
		whole = end - at
	}
	node := node_add(index, element.name, at, min(whole, end - at), look, kind, .Track_Type if element.type == .Track else .None)
	node.head = min(head, node.size)
	node.is_endless = endless && id == CLUSTER
	if whole > end - at {
		node.problem = .Cut_Off
	} else if !known && !endless {
		node.problem = .Damaged
	}
	if element.type == .Id {
		if value, value_ok := file_uint(at + head, min(size, 4), true); value_ok {
			if named := element_of(u32(value)); named.name != "Unknown element" {
				node.name = named.name
			}
		}
	}
	if element.type == .Place && size > 0 && size <= 8 {
		if value, value_ok := file_uint(at + head, size, true); value_ok {
			above := index
			for above != ROOT && node_get(above).name != "Segment" {
				above = node_get(above).parent
			}
			node.target = place_add(place_add(node_get(above).at + node_get(above).head, value), 1)
		}
	}
	if node.is_endless {
		n.extra, n.next_at = 1, at + head
	} else {
		n.next_at = at + max(node.size, head)
	}
}

// The track, the time from that of the Cluster, and the flags. RFC 9559, 10.1 and 10.2
ebml_block_write :: proc "contextless" (bytes: []u8, buffer: []u8) -> string {
	if len(bytes) < 4 || bytes[0] & 0x80 == 0 { // more than 127 tracks: nobody has them
		return ""
	}
	time, _ := number_read(bytes[1:], 2, true)
	text: Text
	signed_add(&text, time, 16)
	return fmt.bprintf(buffer, "track %i, at %s%s", bytes[0] & 0x7F, text_of(&text), ", key" if bytes[3] & 0x80 != 0 else "")
}
