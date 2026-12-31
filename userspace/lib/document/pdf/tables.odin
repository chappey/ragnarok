package lib_pdf

/*
Numbers that come from elsewhere: encodings, ISO 32000-1, Annex D, as Unicode; names of glyphs, from the Adobe
Glyph List; and the widths of the standard 14 fonts, from Adobe's Core 14 AFM files, made smaller. For the
last two see LICENSE.
*/
// [spec:iso-32000]

// StandardEncoding. D.2
@(rodata)
@(private)
STANDARD_LETTERS := [256]u16{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x2019, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F,
	0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F,
	0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A, 0x4B, 0x4C, 0x4D, 0x4E, 0x4F,
	0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F,
	0x2018, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E, 0x6F,
	0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x7C, 0x7D, 0x7E, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0xA1, 0xA2, 0xA3, 0x2044, 0xA5, 0x192, 0xA7, 0xA4, 0x27, 0x201C, 0xAB, 0x2039, 0x203A, 0xFB01, 0xFB02,
	0x00, 0x2013, 0x2020, 0x2021, 0xB7, 0x00, 0xB6, 0x2022, 0x201A, 0x201E, 0x201D, 0xBB, 0x2026, 0x2030, 0x00, 0xBF,
	0x00, 0x60, 0xB4, 0x2C6, 0x2DC, 0xAF, 0x2D8, 0x2D9, 0xA8, 0x00, 0x2DA, 0xB8, 0x00, 0x2DD, 0x2DB, 0x2C7,
	0x2014, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0xC6, 0x00, 0xAA, 0x00, 0x00, 0x00, 0x00, 0x141, 0xD8, 0x152, 0xBA, 0x00, 0x00, 0x00, 0x00,
	0x00, 0xE6, 0x00, 0x00, 0x00, 0x131, 0x00, 0x00, 0x142, 0xF8, 0x153, 0xDF, 0x00, 0x00, 0x00, 0x00,
}

// WinAnsiEncoding. D.2, where codes that mean nothing are bullets
@(rodata)
@(private)
WIN_LETTERS := [256]u16{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F,
	0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F,
	0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A, 0x4B, 0x4C, 0x4D, 0x4E, 0x4F,
	0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F,
	0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E, 0x6F,
	0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x7C, 0x7D, 0x7E, 0x2022,
	0x20AC, 0x2022, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0x2022, 0x17D, 0x2022,
	0x2022, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0x2022, 0x17E, 0x178,
	0x20, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xAB, 0xAC, 0x2D, 0xAE, 0xAF,
	0xB0, 0xB1, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF,
	0xC0, 0xC1, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xCB, 0xCC, 0xCD, 0xCE, 0xCF,
	0xD0, 0xD1, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xDB, 0xDC, 0xDD, 0xDE, 0xDF,
	0xE0, 0xE1, 0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xEB, 0xEC, 0xED, 0xEE, 0xEF,
	0xF0, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8, 0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF,
}

// MacRomanEncoding. D.2, and what Mac OS Roman has besides
@(rodata)
@(private)
MAC_LETTERS := [256]u16{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F,
	0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F,
	0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A, 0x4B, 0x4C, 0x4D, 0x4E, 0x4F,
	0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F,
	0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E, 0x6F,
	0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x7C, 0x7D, 0x7E, 0x00,
	0xC4, 0xC5, 0xC7, 0xC9, 0xD1, 0xD6, 0xDC, 0xE1, 0xE0, 0xE2, 0xE4, 0xE3, 0xE5, 0xE7, 0xE9, 0xE8,
	0xEA, 0xEB, 0xED, 0xEC, 0xEE, 0xEF, 0xF1, 0xF3, 0xF2, 0xF4, 0xF6, 0xF5, 0xFA, 0xF9, 0xFB, 0xFC,
	0x2020, 0xB0, 0xA2, 0xA3, 0xA7, 0x2022, 0xB6, 0xDF, 0xAE, 0xA9, 0x2122, 0xB4, 0xA8, 0x2260, 0xC6, 0xD8,
	0x221E, 0xB1, 0x2264, 0x2265, 0xA5, 0xB5, 0x2202, 0x2211, 0x220F, 0x3C0, 0x222B, 0xAA, 0xBA, 0x2126, 0xE6, 0xF8,
	0xBF, 0xA1, 0xAC, 0x221A, 0x192, 0x2248, 0x2206, 0xAB, 0xBB, 0x2026, 0x20, 0xC0, 0xC3, 0xD5, 0x152, 0x153,
	0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0xF7, 0x25CA, 0xFF, 0x178, 0x2044, 0xA4, 0x2039, 0x203A, 0xFB01, 0xFB02,
	0x2021, 0xB7, 0x201A, 0x201E, 0x2030, 0xC2, 0xCA, 0xC1, 0xCB, 0xC8, 0xCD, 0xCE, 0xCF, 0xCC, 0xD3, 0xD4,
	0xF8FF, 0xD2, 0xDA, 0xDB, 0xD9, 0x131, 0x2C6, 0x2DC, 0xAF, 0x2D8, 0x2D9, 0x2DA, 0xB8, 0x2DD, 0x2DB, 0x2C7,
}

// Of the font Symbol. D.5
@(rodata)
@(private)
SYMBOL_LETTERS := [256]u16{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x20, 0x21, 0x2200, 0x23, 0x2203, 0x25, 0x26, 0x220B, 0x28, 0x29, 0x2217, 0x2B, 0x2C, 0x2212, 0x2E, 0x2F,
	0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F,
	0x2245, 0x391, 0x392, 0x3A7, 0x2206, 0x395, 0x3A6, 0x393, 0x397, 0x399, 0x3D1, 0x39A, 0x39B, 0x39C, 0x39D, 0x39F,
	0x3A0, 0x398, 0x3A1, 0x3A3, 0x3A4, 0x3A5, 0x3C2, 0x2126, 0x39E, 0x3A8, 0x396, 0x5B, 0x2234, 0x5D, 0x22A5, 0x5F,
	0x203E, 0x3B1, 0x3B2, 0x3C7, 0x3B4, 0x3B5, 0x3C6, 0x3B3, 0x3B7, 0x3B9, 0x3D5, 0x3BA, 0x3BB, 0xB5, 0x3BD, 0x3BF,
	0x3C0, 0x3B8, 0x3C1, 0x3C3, 0x3C4, 0x3C5, 0x3D6, 0x3C9, 0x3BE, 0x3C8, 0x3B6, 0x7B, 0x7C, 0x7D, 0x223C, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x20AC, 0x3D2, 0x2032, 0x2264, 0x2044, 0x221E, 0x192, 0x2663, 0x2666, 0x2665, 0x2660, 0x2194, 0x2190, 0x2191, 0x2192, 0x2193,
	0xB0, 0xB1, 0x2033, 0x2265, 0xD7, 0x221D, 0x2202, 0x2022, 0xF7, 0x2260, 0x2261, 0x2248, 0x2026, 0x23D0, 0x23AF, 0x21B5,
	0x2135, 0x2111, 0x211C, 0x2118, 0x2297, 0x2295, 0x2205, 0x2229, 0x222A, 0x2283, 0x2287, 0x2284, 0x2282, 0x2286, 0x2208, 0x2209,
	0x2220, 0x2207, 0xAE, 0xA9, 0x2122, 0x220F, 0x221A, 0x22C5, 0xAC, 0x2227, 0x2228, 0x21D4, 0x21D0, 0x21D1, 0x21D2, 0x21D3,
	0x25CA, 0x2329, 0xAE, 0xA9, 0x2122, 0x2211, 0x239B, 0x239C, 0x239D, 0x23A1, 0x23A2, 0x23A3, 0x23A7, 0x23A8, 0x23A9, 0x23AA,
	0x00, 0x232A, 0x222B, 0x2320, 0x23AE, 0x2321, 0x239E, 0x239F, 0x23A0, 0x23A4, 0x23A5, 0x23A6, 0x23AB, 0x23AC, 0x23AD, 0x00,
}

// Of the font ZapfDingbats. D.6
@(rodata)
@(private)
DINGBAT_LETTERS := [256]u16{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x20, 0x2701, 0x2702, 0x2703, 0x2704, 0x260E, 0x2706, 0x2707, 0x2708, 0x2709, 0x261B, 0x261E, 0x270C, 0x270D, 0x270E, 0x270F,
	0x2710, 0x2711, 0x2712, 0x2713, 0x2714, 0x2715, 0x2716, 0x2717, 0x2718, 0x2719, 0x271A, 0x271B, 0x271C, 0x271D, 0x271E, 0x271F,
	0x2720, 0x2721, 0x2722, 0x2723, 0x2724, 0x2725, 0x2726, 0x2727, 0x2605, 0x2729, 0x272A, 0x272B, 0x272C, 0x272D, 0x272E, 0x272F,
	0x2730, 0x2731, 0x2732, 0x2733, 0x2734, 0x2735, 0x2736, 0x2737, 0x2738, 0x2739, 0x273A, 0x273B, 0x273C, 0x273D, 0x273E, 0x273F,
	0x2740, 0x2741, 0x2742, 0x2743, 0x2744, 0x2745, 0x2746, 0x2747, 0x2748, 0x2749, 0x274A, 0x274B, 0x25CF, 0x274D, 0x25A0, 0x274F,
	0x2750, 0x2751, 0x2752, 0x25B2, 0x25BC, 0x25C6, 0x2756, 0x25D7, 0x2758, 0x2759, 0x275A, 0x275B, 0x275C, 0x275D, 0x275E, 0x00,
	0x2768, 0x2769, 0x276A, 0x276B, 0x276C, 0x276D, 0x276E, 0x276F, 0x2770, 0x2771, 0x2772, 0x2773, 0x2774, 0x2775, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x2761, 0x2762, 0x2763, 0x2764, 0x2765, 0x2766, 0x2767, 0x2663, 0x2666, 0x2665, 0x2660, 0x2460, 0x2461, 0x2462, 0x2463,
	0x2464, 0x2465, 0x2466, 0x2467, 0x2468, 0x2469, 0x2776, 0x2777, 0x2778, 0x2779, 0x277A, 0x277B, 0x277C, 0x277D, 0x277E, 0x277F,
	0x2780, 0x2781, 0x2782, 0x2783, 0x2784, 0x2785, 0x2786, 0x2787, 0x2788, 0x2789, 0x278A, 0x278B, 0x278C, 0x278D, 0x278E, 0x278F,
	0x2790, 0x2791, 0x2792, 0x2793, 0x2794, 0x2192, 0x2194, 0x2195, 0x2798, 0x2799, 0x279A, 0x279B, 0x279C, 0x279D, 0x279E, 0x279F,
	0x27A0, 0x27A1, 0x27A2, 0x27A3, 0x27A4, 0x27A5, 0x27A6, 0x27A7, 0x27A8, 0x27A9, 0x27AA, 0x27AB, 0x27AC, 0x27AD, 0x27AE, 0x27AF,
	0x00, 0x27B1, 0x27B2, 0x27B3, 0x27B4, 0x27B5, 0x27B6, 0x27B7, 0x27B8, 0x27B9, 0x27BA, 0x27BB, 0x27BC, 0x27BD, 0x27BE, 0x00,
}

// PDFDocEncoding from 0x18 and from 0x80 on, where it is not the same as Unicode. D.3
@(rodata)
@(private)
ACCENTS := [8]rune{
	0x2D8, 0x2C7, 0x2C6, 0x2D9, 0x2DD, 0x2DB, 0x2DA, 0x2DC,
}
@(rodata)
@(private)
DOC_LETTERS := [33]rune{
	0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x192, 0x2044, 0x2039, 0x203A, 0x2212, 0x2030, 0x201E, 0x201C, 0x201D, 0x2018,
	0x2019, 0x201A, 0x2122, 0xFB01, 0xFB02, 0x141, 0x152, 0x160, 0x178, 0x17D, 0x131, 0x142, 0x153, 0x161, 0x17E, 0x00,
	0x20AC,
}

// The letters that the widths below are of
@(rodata)
@(private)
WIDTH_LETTERS := [312]u16{
	0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F,
	0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F,
	0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A, 0x4B, 0x4C, 0x4D, 0x4E, 0x4F,
	0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F,
	0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E, 0x6F,
	0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x7C, 0x7D, 0x7E, 0xA1,
	0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xAB, 0xAC, 0xAE, 0xAF, 0xB0, 0xB1, 0xB2,
	0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF, 0xC0, 0xC1, 0xC2,
	0xC3, 0xC4, 0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xCB, 0xCC, 0xCD, 0xCE, 0xCF, 0xD0, 0xD1, 0xD2,
	0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xDB, 0xDC, 0xDD, 0xDE, 0xDF, 0xE0, 0xE1, 0xE2,
	0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xEB, 0xEC, 0xED, 0xEE, 0xEF, 0xF0, 0xF1, 0xF2,
	0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8, 0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF, 0x100, 0x101, 0x102,
	0x103, 0x104, 0x105, 0x106, 0x107, 0x10C, 0x10D, 0x10E, 0x10F, 0x110, 0x111, 0x112, 0x113, 0x116, 0x117, 0x118,
	0x119, 0x11A, 0x11B, 0x11E, 0x11F, 0x122, 0x123, 0x12A, 0x12B, 0x12E, 0x12F, 0x130, 0x131, 0x136, 0x137, 0x139,
	0x13A, 0x13B, 0x13C, 0x13D, 0x13E, 0x141, 0x142, 0x143, 0x144, 0x145, 0x146, 0x147, 0x148, 0x14C, 0x14D, 0x150,
	0x151, 0x152, 0x153, 0x154, 0x155, 0x156, 0x157, 0x158, 0x159, 0x15A, 0x15B, 0x15E, 0x15F, 0x160, 0x161, 0x162,
	0x163, 0x164, 0x165, 0x16A, 0x16B, 0x16E, 0x16F, 0x170, 0x171, 0x172, 0x173, 0x178, 0x179, 0x17A, 0x17B, 0x17C,
	0x17D, 0x17E, 0x192, 0x218, 0x219, 0x2C6, 0x2C7, 0x2D8, 0x2D9, 0x2DA, 0x2DB, 0x2DC, 0x2DD, 0x2013, 0x2014, 0x2018,
	0x2019, 0x201A, 0x201C, 0x201D, 0x201E, 0x2020, 0x2021, 0x2022, 0x2026, 0x2030, 0x2039, 0x203A, 0x2044, 0x20AC, 0x2122, 0x2202,
	0x2206, 0x2211, 0x2212, 0x221A, 0x2260, 0x2264, 0x2265, 0x25CA,
}

// In thousandths of the size. A slanted Helvetica is as wide as the other.
@(rodata)
@(private)
WIDTHS := [Standard_Font][len(WIDTH_LETTERS)]u16{
	.Mono = {},
	.Sans = {
		278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556,
		556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778,
		722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278,
		278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556,
		556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584, 333, 556, 556, 556, 556,
		260, 556, 333, 737, 370, 556, 584, 737, 333, 400, 584, 333, 333, 333, 556, 537, 278, 333, 333, 365,
		556, 834, 834, 834, 611, 667, 667, 667, 667, 667, 667, 1000, 722, 667, 667, 667, 667, 278, 278, 278,
		278, 722, 722, 778, 778, 778, 778, 778, 584, 778, 722, 722, 722, 722, 667, 667, 611, 556, 556, 556,
		556, 556, 556, 889, 500, 556, 556, 556, 556, 278, 278, 278, 278, 556, 556, 556, 556, 556, 556, 556,
		584, 611, 556, 556, 556, 556, 500, 556, 500, 667, 556, 667, 556, 667, 556, 722, 500, 722, 500, 722,
		643, 722, 556, 667, 556, 667, 556, 667, 556, 667, 556, 778, 556, 778, 556, 278, 278, 278, 222, 278,
		278, 667, 500, 556, 222, 556, 222, 556, 299, 556, 222, 722, 556, 722, 556, 722, 556, 778, 556, 778,
		556, 1000, 944, 722, 333, 722, 333, 722, 333, 667, 500, 667, 500, 667, 500, 611, 278, 611, 317, 722,
		556, 722, 556, 722, 556, 722, 556, 667, 611, 500, 611, 500, 611, 500, 556, 667, 500, 333, 333, 333,
		333, 333, 333, 333, 333, 556, 1000, 222, 222, 222, 333, 333, 333, 556, 556, 350, 1000, 1000, 333, 333,
		167, 556, 1000, 476, 612, 600, 584, 453, 549, 549, 549, 471,
	},
	.Sans_Bold = {
		278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556,
		556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611, 975, 722, 722, 722, 722, 667, 611, 778,
		722, 278, 556, 722, 611, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 333,
		278, 333, 584, 556, 333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611,
		611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584, 333, 556, 556, 556, 556,
		280, 556, 333, 737, 370, 556, 584, 737, 333, 400, 584, 333, 333, 333, 611, 556, 278, 333, 333, 365,
		556, 834, 834, 834, 611, 722, 722, 722, 722, 722, 722, 1000, 722, 667, 667, 667, 667, 278, 278, 278,
		278, 722, 722, 778, 778, 778, 778, 778, 584, 778, 722, 722, 722, 722, 667, 667, 611, 556, 556, 556,
		556, 556, 556, 889, 556, 556, 556, 556, 556, 278, 278, 278, 278, 611, 611, 611, 611, 611, 611, 611,
		584, 611, 611, 611, 611, 611, 556, 611, 556, 722, 556, 722, 556, 722, 556, 722, 556, 722, 556, 722,
		743, 722, 611, 667, 556, 667, 556, 667, 556, 667, 556, 778, 611, 778, 611, 278, 278, 278, 278, 278,
		278, 722, 556, 611, 278, 611, 278, 611, 400, 611, 278, 722, 611, 722, 611, 722, 611, 778, 611, 778,
		611, 1000, 944, 722, 389, 722, 389, 722, 389, 667, 556, 667, 556, 667, 556, 611, 333, 611, 389, 722,
		611, 722, 611, 722, 611, 722, 611, 667, 611, 500, 611, 500, 611, 500, 556, 667, 556, 333, 333, 333,
		333, 333, 333, 333, 333, 556, 1000, 278, 278, 278, 500, 500, 500, 556, 556, 350, 1000, 1000, 333, 333,
		167, 556, 1000, 494, 612, 600, 584, 549, 549, 549, 549, 494,
	},
	.Serif = {
		250, 333, 408, 500, 500, 833, 778, 180, 333, 333, 500, 564, 250, 333, 250, 278, 500, 500, 500, 500,
		500, 500, 500, 500, 500, 500, 278, 278, 564, 564, 564, 444, 921, 722, 667, 667, 722, 611, 556, 722,
		722, 333, 389, 722, 611, 889, 722, 722, 556, 722, 667, 556, 611, 722, 722, 944, 722, 722, 611, 333,
		278, 333, 469, 500, 333, 444, 500, 444, 500, 444, 333, 500, 500, 278, 278, 500, 278, 778, 500, 500,
		500, 500, 333, 389, 278, 500, 500, 722, 500, 500, 444, 480, 200, 480, 541, 333, 500, 500, 500, 500,
		200, 500, 333, 760, 276, 500, 564, 760, 333, 400, 564, 300, 300, 333, 500, 453, 250, 333, 300, 310,
		500, 750, 750, 750, 444, 722, 722, 722, 722, 722, 722, 889, 667, 611, 611, 611, 611, 333, 333, 333,
		333, 722, 722, 722, 722, 722, 722, 722, 564, 722, 722, 722, 722, 722, 722, 556, 500, 444, 444, 444,
		444, 444, 444, 667, 444, 444, 444, 444, 444, 278, 278, 278, 278, 500, 500, 500, 500, 500, 500, 500,
		564, 500, 500, 500, 500, 500, 500, 500, 500, 722, 444, 722, 444, 722, 444, 667, 444, 667, 444, 722,
		588, 722, 500, 611, 444, 611, 444, 611, 444, 611, 444, 722, 500, 722, 500, 333, 278, 333, 278, 333,
		278, 722, 500, 611, 278, 611, 278, 611, 344, 611, 278, 722, 500, 722, 500, 722, 500, 722, 500, 722,
		500, 889, 722, 667, 333, 667, 333, 667, 333, 556, 389, 556, 389, 556, 389, 611, 278, 611, 326, 722,
		500, 722, 500, 722, 500, 722, 500, 722, 611, 444, 611, 444, 611, 444, 500, 556, 389, 333, 333, 333,
		333, 333, 333, 333, 333, 500, 1000, 333, 333, 333, 444, 444, 444, 500, 500, 350, 1000, 1000, 333, 333,
		167, 500, 980, 476, 612, 600, 564, 453, 549, 549, 549, 471,
	},
	.Serif_Bold = {
		250, 333, 555, 500, 500, 1000, 833, 278, 333, 333, 500, 570, 250, 333, 250, 278, 500, 500, 500, 500,
		500, 500, 500, 500, 500, 500, 333, 333, 570, 570, 570, 500, 930, 722, 667, 722, 722, 667, 611, 778,
		778, 389, 500, 778, 667, 944, 722, 778, 611, 778, 722, 556, 667, 722, 722, 1000, 722, 722, 667, 333,
		278, 333, 581, 500, 333, 500, 556, 444, 556, 444, 333, 500, 556, 278, 333, 556, 278, 833, 556, 500,
		556, 556, 444, 389, 333, 556, 500, 722, 500, 500, 444, 394, 220, 394, 520, 333, 500, 500, 500, 500,
		220, 500, 333, 747, 300, 500, 570, 747, 333, 400, 570, 300, 300, 333, 556, 540, 250, 333, 300, 330,
		500, 750, 750, 750, 500, 722, 722, 722, 722, 722, 722, 1000, 722, 667, 667, 667, 667, 389, 389, 389,
		389, 722, 722, 778, 778, 778, 778, 778, 570, 778, 722, 722, 722, 722, 722, 611, 556, 500, 500, 500,
		500, 500, 500, 722, 444, 444, 444, 444, 444, 278, 278, 278, 278, 500, 556, 500, 500, 500, 500, 500,
		570, 500, 556, 556, 556, 556, 500, 556, 500, 722, 500, 722, 500, 722, 500, 722, 444, 722, 444, 722,
		672, 722, 556, 667, 444, 667, 444, 667, 444, 667, 444, 778, 500, 778, 500, 389, 278, 389, 278, 389,
		278, 778, 556, 667, 278, 667, 278, 667, 394, 667, 278, 722, 556, 722, 556, 722, 556, 778, 500, 778,
		500, 1000, 722, 722, 444, 722, 444, 722, 444, 556, 389, 556, 389, 556, 389, 667, 333, 667, 416, 722,
		556, 722, 556, 722, 556, 722, 556, 722, 667, 444, 667, 444, 667, 444, 500, 556, 389, 333, 333, 333,
		333, 333, 333, 333, 333, 500, 1000, 333, 333, 333, 500, 500, 500, 500, 500, 350, 1000, 1000, 333, 333,
		167, 500, 1000, 494, 612, 600, 570, 549, 549, 549, 549, 494,
	},
	.Serif_Italic = {
		250, 333, 420, 500, 500, 833, 778, 214, 333, 333, 500, 675, 250, 333, 250, 278, 500, 500, 500, 500,
		500, 500, 500, 500, 500, 500, 333, 333, 675, 675, 675, 500, 920, 611, 611, 667, 722, 611, 611, 722,
		722, 333, 444, 667, 556, 833, 667, 722, 611, 722, 611, 500, 556, 722, 611, 833, 611, 556, 556, 389,
		278, 389, 422, 500, 333, 500, 500, 444, 500, 444, 278, 500, 500, 278, 278, 444, 278, 722, 500, 500,
		500, 500, 389, 389, 278, 500, 444, 667, 444, 444, 389, 400, 275, 400, 541, 389, 500, 500, 500, 500,
		275, 500, 333, 760, 276, 500, 675, 760, 333, 400, 675, 300, 300, 333, 500, 523, 250, 333, 300, 310,
		500, 750, 750, 750, 500, 611, 611, 611, 611, 611, 611, 889, 667, 611, 611, 611, 611, 333, 333, 333,
		333, 722, 667, 722, 722, 722, 722, 722, 675, 722, 722, 722, 722, 722, 556, 611, 500, 500, 500, 500,
		500, 500, 500, 667, 444, 444, 444, 444, 444, 278, 278, 278, 278, 500, 500, 500, 500, 500, 500, 500,
		675, 500, 500, 500, 500, 500, 444, 500, 444, 611, 500, 611, 500, 611, 500, 667, 444, 667, 444, 722,
		544, 722, 500, 611, 444, 611, 444, 611, 444, 611, 444, 722, 500, 722, 500, 333, 278, 333, 278, 333,
		278, 667, 444, 556, 278, 556, 278, 611, 300, 556, 278, 667, 500, 667, 500, 667, 500, 722, 500, 722,
		500, 944, 667, 611, 389, 611, 389, 611, 389, 500, 389, 500, 389, 500, 389, 556, 278, 556, 300, 722,
		500, 722, 500, 722, 500, 722, 500, 556, 556, 389, 556, 389, 556, 389, 500, 500, 389, 333, 333, 333,
		333, 333, 333, 333, 333, 500, 889, 333, 333, 333, 556, 556, 556, 500, 500, 350, 889, 1000, 333, 333,
		167, 500, 980, 476, 612, 600, 675, 453, 549, 549, 549, 471,
	},
	.Serif_Bold_Italic = {
		250, 389, 555, 500, 500, 833, 778, 278, 333, 333, 500, 570, 250, 333, 250, 278, 500, 500, 500, 500,
		500, 500, 500, 500, 500, 500, 333, 333, 570, 570, 570, 500, 832, 667, 667, 667, 722, 667, 667, 722,
		778, 389, 500, 667, 611, 889, 722, 722, 611, 722, 667, 556, 611, 722, 667, 889, 667, 611, 611, 333,
		278, 333, 570, 500, 333, 500, 500, 444, 500, 444, 333, 500, 556, 278, 278, 500, 278, 778, 556, 500,
		500, 500, 389, 389, 278, 556, 444, 667, 500, 444, 389, 348, 220, 348, 570, 389, 500, 500, 500, 500,
		220, 500, 333, 747, 266, 500, 606, 747, 333, 400, 570, 300, 300, 333, 576, 500, 250, 333, 300, 300,
		500, 750, 750, 750, 500, 667, 667, 667, 667, 667, 667, 944, 667, 667, 667, 667, 667, 389, 389, 389,
		389, 722, 722, 722, 722, 722, 722, 722, 570, 722, 722, 722, 722, 722, 611, 611, 500, 500, 500, 500,
		500, 500, 500, 722, 444, 444, 444, 444, 444, 278, 278, 278, 278, 500, 556, 500, 500, 500, 500, 500,
		570, 500, 556, 556, 556, 556, 444, 500, 444, 667, 500, 667, 500, 667, 500, 667, 444, 667, 444, 722,
		608, 722, 500, 667, 444, 667, 444, 667, 444, 667, 444, 722, 500, 722, 500, 389, 278, 389, 278, 389,
		278, 667, 500, 611, 278, 611, 278, 611, 382, 611, 278, 722, 556, 722, 556, 722, 556, 722, 500, 722,
		500, 944, 722, 667, 389, 667, 389, 667, 389, 556, 389, 556, 389, 556, 389, 611, 278, 611, 366, 722,
		556, 722, 556, 722, 556, 722, 556, 611, 611, 389, 611, 389, 611, 389, 500, 556, 389, 333, 333, 333,
		333, 333, 333, 333, 333, 500, 1000, 333, 333, 333, 500, 500, 500, 500, 500, 350, 1000, 1000, 333, 333,
		167, 500, 1000, 494, 612, 600, 606, 549, 549, 549, 549, 494,
	},
	.Symbol = {},
	.Dingbats = {},
}

// Of Symbol and ZapfDingbats, by the code
@(rodata)
@(private)
SIGN_WIDTHS := [2][256]u16{
	{
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 250, 333, 713, 500, 549, 833, 778, 439,
		333, 333, 500, 549, 250, 549, 250, 278, 500, 500, 500, 500, 500, 500, 500, 500, 500, 500, 278, 278,
		549, 549, 549, 444, 549, 722, 667, 722, 612, 611, 763, 603, 722, 333, 631, 722, 686, 889, 722, 722,
		768, 741, 556, 592, 611, 690, 439, 768, 645, 795, 611, 333, 863, 333, 658, 500, 500, 631, 549, 549,
		494, 439, 521, 411, 603, 329, 603, 549, 549, 576, 521, 549, 549, 521, 549, 603, 439, 576, 713, 686,
		493, 686, 494, 480, 200, 480, 549, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		750, 620, 247, 549, 167, 713, 500, 753, 753, 753, 753, 1042, 987, 603, 987, 603, 400, 549, 411, 549,
		549, 713, 494, 460, 549, 549, 549, 549, 1000, 603, 1000, 658, 823, 686, 795, 987, 768, 768, 823, 768,
		768, 713, 713, 713, 713, 713, 713, 713, 768, 713, 790, 790, 890, 823, 549, 250, 713, 603, 603, 1042,
		987, 603, 987, 603, 494, 329, 790, 790, 786, 713, 384, 384, 384, 384, 384, 384, 494, 494, 494, 494,
		0, 329, 274, 686, 686, 686, 384, 384, 384, 384, 384, 384, 494, 494, 494, 0,
	},
	{
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 278, 974, 961, 974, 980, 719, 789, 790,
		791, 690, 960, 939, 549, 855, 911, 933, 911, 945, 974, 755, 846, 762, 761, 571, 677, 763, 760, 759,
		754, 494, 552, 537, 577, 692, 786, 788, 788, 790, 793, 794, 816, 823, 789, 841, 823, 833, 816, 831,
		923, 744, 723, 749, 790, 792, 695, 776, 768, 792, 759, 707, 708, 682, 701, 826, 815, 789, 789, 707,
		687, 696, 689, 786, 787, 713, 791, 785, 791, 873, 761, 762, 762, 759, 759, 892, 892, 788, 784, 438,
		138, 277, 415, 392, 392, 668, 668, 0, 390, 390, 317, 317, 276, 276, 509, 509, 410, 410, 234, 234,
		334, 334, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 732, 544, 544, 910, 667, 760, 760, 776, 595, 694, 626, 788, 788, 788, 788, 788, 788, 788, 788,
		788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788,
		788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 788, 894, 838, 1016, 458, 748, 924, 748, 918,
		927, 928, 928, 834, 873, 828, 924, 924, 917, 930, 931, 463, 883, 836, 836, 867, 867, 696, 696, 874,
		0, 874, 760, 946, 771, 865, 771, 888, 967, 888, 831, 873, 927, 970, 918, 0,
	},
}

// The ideographs that look like the radicals from U+2F00 on: some fonts mix them up. Unicode, UnicodeData.txt
@(rodata)
@(private)
RADICAL_LETTERS := [214]u16{
	0x4E00, 0x4E28, 0x4E36, 0x4E3F, 0x4E59, 0x4E85, 0x4E8C, 0x4EA0, 0x4EBA, 0x513F, 0x5165, 0x516B, 0x5182, 0x5196, 0x51AB, 0x51E0,
	0x51F5, 0x5200, 0x529B, 0x52F9, 0x5315, 0x531A, 0x5338, 0x5341, 0x535C, 0x5369, 0x5382, 0x53B6, 0x53C8, 0x53E3, 0x56D7, 0x571F,
	0x58EB, 0x5902, 0x590A, 0x5915, 0x5927, 0x5973, 0x5B50, 0x5B80, 0x5BF8, 0x5C0F, 0x5C22, 0x5C38, 0x5C6E, 0x5C71, 0x5DDB, 0x5DE5,
	0x5DF1, 0x5DFE, 0x5E72, 0x5E7A, 0x5E7F, 0x5EF4, 0x5EFE, 0x5F0B, 0x5F13, 0x5F50, 0x5F61, 0x5F73, 0x5FC3, 0x6208, 0x6236, 0x624B,
	0x652F, 0x6534, 0x6587, 0x6597, 0x65A4, 0x65B9, 0x65E0, 0x65E5, 0x66F0, 0x6708, 0x6728, 0x6B20, 0x6B62, 0x6B79, 0x6BB3, 0x6BCB,
	0x6BD4, 0x6BDB, 0x6C0F, 0x6C14, 0x6C34, 0x706B, 0x722A, 0x7236, 0x723B, 0x723F, 0x7247, 0x7259, 0x725B, 0x72AC, 0x7384, 0x7389,
	0x74DC, 0x74E6, 0x7518, 0x751F, 0x7528, 0x7530, 0x758B, 0x7592, 0x7676, 0x767D, 0x76AE, 0x76BF, 0x76EE, 0x77DB, 0x77E2, 0x77F3,
	0x793A, 0x79B8, 0x79BE, 0x7A74, 0x7ACB, 0x7AF9, 0x7C73, 0x7CF8, 0x7F36, 0x7F51, 0x7F8A, 0x7FBD, 0x8001, 0x800C, 0x8012, 0x8033,
	0x807F, 0x8089, 0x81E3, 0x81EA, 0x81F3, 0x81FC, 0x820C, 0x821B, 0x821F, 0x826E, 0x8272, 0x8278, 0x864D, 0x866B, 0x8840, 0x884C,
	0x8863, 0x897E, 0x898B, 0x89D2, 0x8A00, 0x8C37, 0x8C46, 0x8C55, 0x8C78, 0x8C9D, 0x8D64, 0x8D70, 0x8DB3, 0x8EAB, 0x8ECA, 0x8F9B,
	0x8FB0, 0x8FB5, 0x9091, 0x9149, 0x91C6, 0x91CC, 0x91D1, 0x9577, 0x9580, 0x961C, 0x96B6, 0x96B9, 0x96E8, 0x9751, 0x975E, 0x9762,
	0x9769, 0x97CB, 0x97ED, 0x97F3, 0x9801, 0x98A8, 0x98DB, 0x98DF, 0x9996, 0x9999, 0x99AC, 0x9AA8, 0x9AD8, 0x9ADF, 0x9B25, 0x9B2F,
	0x9B32, 0x9B3C, 0x9B5A, 0x9CE5, 0x9E75, 0x9E7F, 0x9EA5, 0x9EBB, 0x9EC3, 0x9ECD, 0x9ED1, 0x9EF9, 0x9EFD, 0x9F0E, 0x9F13, 0x9F20,
	0x9F3B, 0x9F4A, 0x9F52, 0x9F8D, 0x9F9C, 0x9FA0,
}

// Sorted, each as name:letter in hex, with a blank or the end of a line behind it
@(private)
GLYPH_NAMES :: `A:41 AE:C6 AEacute:1FC AEmacron:1E2 Aacute:C1 Abreve:102 Abreveacute:1EAE Abrevecyrillic:4D0
Abrevedotbelow:1EB6 Abrevegrave:1EB0 Abrevehookabove:1EB2 Abrevetilde:1EB4 Acaron:1CD Acircle:24B6
Acircumflex:C2 Acircumflexacute:1EA4 Acircumflexdotbelow:1EAC Acircumflexgrave:1EA6 Acircumflexhookabove:1EA8
Acircumflextilde:1EAA Acyrillic:410 Adblgrave:200 Adieresis:C4 Adieresiscyrillic:4D2 Adieresismacron:1DE
Adotbelow:1EA0 Adotmacron:1E0 Agrave:C0 Ahookabove:1EA2 Aiecyrillic:4D4 Ainvertedbreve:202 Alpha:391
Alphatonos:386 Amacron:100 Aogonek:104 Aring:C5 Aringacute:1FA Atilde:C3 B:42 Bcircle:24B7 Becyrillic:411
Beta:392 Bhook:181 Btopbar:182 C:43 Cacute:106 Ccaron:10C Ccedilla:C7 Ccircle:24B8 Ccircumflex:108 Cdot:10A
Cdotaccent:10A Cheabkhasiancyrillic:4BC Checyrillic:427 Chedescenderabkhasiancyrillic:4BE
Chedescendercyrillic:4B6 Chedieresiscyrillic:4F4 Chekhakassiancyrillic:4CB Cheverticalstrokecyrillic:4B8
Chi:3A7 Chook:187 D:44 DZ:1F1 DZcaron:1C4 Dafrican:189 Dcaron:10E Dcircle:24B9 Dcroat:110 Decyrillic:414
Deicoptic:3EE Delta:2206 Deltagreek:394 Dhook:18A Digammagreek:3DC Djecyrillic:402 Dslash:110 Dtopbar:18B
Dz:1F2 Dzcaron:1C5 Dzeabkhasiancyrillic:4E0 Dzecyrillic:405 Dzhecyrillic:40F E:45 Eacute:C9 Ebreve:114
Ecaron:11A Ecircle:24BA Ecircumflex:CA Ecircumflexacute:1EBE Ecircumflexdotbelow:1EC6 Ecircumflexgrave:1EC0
Ecircumflexhookabove:1EC2 Ecircumflextilde:1EC4 Ecyrillic:404 Edblgrave:204 Edieresis:CB Edot:116
Edotaccent:116 Edotbelow:1EB8 Efcyrillic:424 Egrave:C8 Ehookabove:1EBA Eightroman:2167 Einvertedbreve:206
Eiotifiedcyrillic:464 Elcyrillic:41B Elevenroman:216A Emacron:112 Emcyrillic:41C Encyrillic:41D
Endescendercyrillic:4A2 Eng:14A Enghecyrillic:4A4 Enhookcyrillic:4C7 Eogonek:118 Eopen:190 Epsilon:395
Epsilontonos:388 Ercyrillic:420 Ereversed:18E Ereversedcyrillic:42D Escyrillic:421 Esdescendercyrillic:4AA
Esh:1A9 Eta:397 Etatonos:389 Eth:D0 Etilde:1EBC Euro:20AC Ezh:1B7 Ezhcaron:1EE Ezhreversed:1B8 F:46
Fcircle:24BB Feicoptic:3E4 Fhook:191 Fitacyrillic:472 Fiveroman:2164 Fourroman:2163 G:47 Gacute:1F4 Gamma:393
Gammaafrican:194 Gangiacoptic:3EA Gbreve:11E Gcaron:1E6 Gcedilla:122 Gcircle:24BC Gcircumflex:11C
Gcommaaccent:122 Gdot:120 Gdotaccent:120 Gecyrillic:413 Ghemiddlehookcyrillic:494 Ghestrokecyrillic:492
Gheupturncyrillic:490 Ghook:193 Gjecyrillic:403 Gstroke:1E4 H:48 H18533:25CF H18543:25AA H18551:25AB
H22073:25A1 Haabkhasiancyrillic:4A8 Hadescendercyrillic:4B2 Hardsigncyrillic:42A Hbar:126 Hcircle:24BD
Hcircumflex:124 Horicoptic:3E8 I:49 IAcyrillic:42F IJ:132 IUcyrillic:42E Iacute:CD Ibreve:12C Icaron:1CF
Icircle:24BE Icircumflex:CE Icyrillic:406 Idblgrave:208 Idieresis:CF Idieresiscyrillic:4E4 Idot:130
Idotaccent:130 Idotbelow:1ECA Iebrevecyrillic:4D6 Iecyrillic:415 Ifraktur:2111 Igrave:CC Ihookabove:1EC8
Iicyrillic:418 Iinvertedbreve:20A Iishortcyrillic:419 Imacron:12A Imacroncyrillic:4E2 Iocyrillic:401
Iogonek:12E Iota:399 Iotaafrican:196 Iotadieresis:3AA Iotatonos:38A Istroke:197 Itilde:128
Izhitsacyrillic:474 Izhitsadblgravecyrillic:476 J:4A Jcircle:24BF Jcircumflex:134 Jecyrillic:408 K:4B
Kabashkircyrillic:4A0 Kacyrillic:41A Kadescendercyrillic:49A Kahookcyrillic:4C3 Kappa:39A
Kastrokecyrillic:49E Kaverticalstrokecyrillic:49C Kcaron:1E8 Kcedilla:136 Kcircle:24C0 Kcommaaccent:136
Khacyrillic:425 Kheicoptic:3E6 Khook:198 Kjecyrillic:40C Koppacyrillic:480 Koppagreek:3DE Ksicyrillic:46E
L:4C LJ:1C7 Lacute:139 Lambda:39B Lcaron:13D Lcedilla:13B Lcircle:24C1 Lcommaaccent:13B Ldot:13F
Ldotaccent:13F Lj:1C8 Ljecyrillic:409 Lslash:141 M:4D Mcircle:24C2 Mturned:19C Mu:39C N:4E NJ:1CA Nacute:143
Ncaron:147 Ncedilla:145 Ncircle:24C3 Ncommaaccent:145 Nhookleft:19D Nineroman:2168 Nj:1CB Njecyrillic:40A
Ntilde:D1 Nu:39D O:4F OE:152 Oacute:D3 Obarredcyrillic:4E8 Obarreddieresiscyrillic:4EA Obreve:14E Ocaron:1D1
Ocenteredtilde:19F Ocircle:24C4 Ocircumflex:D4 Ocircumflexacute:1ED0 Ocircumflexdotbelow:1ED8
Ocircumflexgrave:1ED2 Ocircumflexhookabove:1ED4 Ocircumflextilde:1ED6 Ocyrillic:41E Odblacute:150
Odblgrave:20C Odieresis:D6 Odieresiscyrillic:4E6 Odotbelow:1ECC Ograve:D2 Ohm:2126 Ohookabove:1ECE Ohorn:1A0
Ohornacute:1EDA Ohorndotbelow:1EE2 Ohorngrave:1EDC Ohornhookabove:1EDE Ohorntilde:1EE0 Ohungarumlaut:150
Oi:1A2 Oinvertedbreve:20E Omacron:14C Omega:2126 Omegacyrillic:460 Omegagreek:3A9 Omegainv:2127
Omegaroundcyrillic:47A Omegatitlocyrillic:47C Omegatonos:38F Omicron:39F Omicrontonos:38C Oneroman:2160
Oogonek:1EA Oogonekmacron:1EC Oopen:186 Oslash:D8 Oslashacute:1FE Ostrokeacute:1FE Otcyrillic:47E Otilde:D5
P:50 Pcircle:24C5 Pecyrillic:41F Pemiddlehookcyrillic:4A6 Phi:3A6 Phook:1A4 Pi:3A0 Psi:3A8 Psicyrillic:470
Q:51 Qcircle:24C6 R:52 Racute:154 Rcaron:158 Rcedilla:156 Rcircle:24C7 Rcommaaccent:156 Rdblgrave:210
Rfraktur:211C Rho:3A1 Rinvertedbreve:212 Rsmallinvertedsuperior:2B6 S:53 SF010000:250C SF020000:2514
SF030000:2510 SF040000:2518 SF050000:253C SF060000:252C SF070000:2534 SF080000:251C SF090000:2524
SF100000:2500 SF110000:2502 SF190000:2561 SF200000:2562 SF210000:2556 SF220000:2555 SF230000:2563
SF240000:2551 SF250000:2557 SF260000:255D SF270000:255C SF280000:255B SF360000:255E SF370000:255F
SF380000:255A SF390000:2554 SF400000:2569 SF410000:2566 SF420000:2560 SF430000:2550 SF440000:256C
SF450000:2567 SF460000:2568 SF470000:2564 SF480000:2565 SF490000:2559 SF500000:2558 SF510000:2552
SF520000:2553 SF530000:256B SF540000:256A Sacute:15A Sampigreek:3E0 Scaron:160 Scedilla:15E Schwa:18F
Schwacyrillic:4D8 Schwadieresiscyrillic:4DA Scircle:24C8 Scircumflex:15C Scommaaccent:218 Sevenroman:2166
Shacyrillic:428 Shchacyrillic:429 Sheicoptic:3E2 Shhacyrillic:4BA Shimacoptic:3EC Sigma:3A3 Sixroman:2165
Softsigncyrillic:42C Stigmagreek:3DA T:54 Tau:3A4 Tbar:166 Tcaron:164 Tcedilla:162 Tcircle:24C9
Tcommaaccent:162 Tecyrillic:422 Tedescendercyrillic:4AC Tenroman:2169 Tetsecyrillic:4B4 Theta:398 Thook:1AC
Thorn:DE Threeroman:2162 Tonefive:1BC Tonesix:184 Tonetwo:1A7 Tretroflexhook:1AE Tsecyrillic:426
Tshecyrillic:40B Twelveroman:216B Tworoman:2161 U:55 Uacute:DA Ubreve:16C Ucaron:1D3 Ucircle:24CA
Ucircumflex:DB Ucyrillic:423 Udblacute:170 Udblgrave:214 Udieresis:DC Udieresisacute:1D7 Udieresiscaron:1D9
Udieresiscyrillic:4F0 Udieresisgrave:1DB Udieresismacron:1D5 Udotbelow:1EE4 Ugrave:D9 Uhookabove:1EE6
Uhorn:1AF Uhornacute:1EE8 Uhorndotbelow:1EF0 Uhorngrave:1EEA Uhornhookabove:1EEC Uhorntilde:1EEE
Uhungarumlaut:170 Uhungarumlautcyrillic:4F2 Uinvertedbreve:216 Ukcyrillic:478 Umacron:16A Umacroncyrillic:4EE
Uogonek:172 Upsilon:3A5 Upsilon1:3D2 Upsilonacutehooksymbolgreek:3D3 Upsilonafrican:1B1 Upsilondieresis:3AB
Upsilondieresishooksymbolgreek:3D4 Upsilonhooksymbol:3D2 Upsilontonos:38E Uring:16E Ushortcyrillic:40E
Ustraightcyrillic:4AE Ustraightstrokecyrillic:4B0 Utilde:168 V:56 Vcircle:24CB Vecyrillic:412 Vhook:1B2 W:57
Wacute:1E82 Wcircle:24CC Wcircumflex:174 Wdieresis:1E84 Wdotaccent:1E86 Wdotbelow:1E88 Wgrave:1E80 X:58
Xcircle:24CD Xdieresis:1E8C Xdotaccent:1E8A Xi:39E Y:59 Yacute:DD Yatcyrillic:462 Ycircle:24CE
Ycircumflex:176 Ydieresis:178 Ydotaccent:1E8E Yericyrillic:42B Yerudieresiscyrillic:4F8 Ygrave:1EF2 Yhook:1B3
Yicyrillic:407 Yusbigcyrillic:46A Yusbigiotifiedcyrillic:46C Yuslittlecyrillic:466
Yuslittleiotifiedcyrillic:468 Z:5A Zacute:179 Zcaron:17D Zcircle:24CF Zcircumflex:1E90 Zdot:17B
Zdotaccent:17B Zdotbelow:1E92 Zecyrillic:417 Zedescendercyrillic:498 Zedieresiscyrillic:4DE Zeta:396
Zhebrevecyrillic:4C1 Zhecyrillic:416 Zhedescendercyrillic:496 Zhedieresiscyrillic:4DC Zlinebelow:1E94
Zstroke:1B5 a:61 aacute:E1 abreve:103 abreveacute:1EAF abrevecyrillic:4D1 abrevedotbelow:1EB7
abrevegrave:1EB1 abrevehookabove:1EB3 abrevetilde:1EB5 acaron:1CE acircle:24D0 acircumflex:E2
acircumflexacute:1EA5 acircumflexdotbelow:1EAD acircumflexgrave:1EA7 acircumflexhookabove:1EA9
acircumflextilde:1EAB acute:B4 acutebelowcmb:317 acutecmb:301 acutecomb:301 acutelowmod:2CF acutetonecmb:341
acyrillic:430 adblgrave:201 adieresis:E4 adieresiscyrillic:4D3 adieresismacron:1DF adotbelow:1EA1
adotmacron:1E1 ae:E6 aeacute:1FD aemacron:1E3 afii00208:2015 afii08941:20A4 afii10017:410 afii10018:411
afii10019:412 afii10020:413 afii10021:414 afii10022:415 afii10023:401 afii10024:416 afii10025:417
afii10026:418 afii10027:419 afii10028:41A afii10029:41B afii10030:41C afii10031:41D afii10032:41E
afii10033:41F afii10034:420 afii10035:421 afii10036:422 afii10037:423 afii10038:424 afii10039:425
afii10040:426 afii10041:427 afii10042:428 afii10043:429 afii10044:42A afii10045:42B afii10046:42C
afii10047:42D afii10048:42E afii10049:42F afii10050:490 afii10051:402 afii10052:403 afii10053:404
afii10054:405 afii10055:406 afii10056:407 afii10057:408 afii10058:409 afii10059:40A afii10060:40B
afii10061:40C afii10062:40E afii10065:430 afii10066:431 afii10067:432 afii10068:433 afii10069:434
afii10070:435 afii10071:451 afii10072:436 afii10073:437 afii10074:438 afii10075:439 afii10076:43A
afii10077:43B afii10078:43C afii10079:43D afii10080:43E afii10081:43F afii10082:440 afii10083:441
afii10084:442 afii10085:443 afii10086:444 afii10087:445 afii10088:446 afii10089:447 afii10090:448
afii10091:449 afii10092:44A afii10093:44B afii10094:44C afii10095:44D afii10096:44E afii10097:44F
afii10098:491 afii10099:452 afii10100:453 afii10101:454 afii10102:455 afii10103:456 afii10104:457
afii10105:458 afii10106:459 afii10107:45A afii10108:45B afii10109:45C afii10110:45E afii10145:40F
afii10146:462 afii10147:472 afii10148:474 afii10193:45F afii10194:463 afii10195:473 afii10196:475
afii10846:4D9 afii299:200E afii300:200F afii301:200D afii57636:20AA afii57929:2BC afii61248:2105
afii61289:2113 afii61352:2116 afii61573:202C afii61574:202D afii61575:202E afii61664:200C afii64937:2BD
agrave:E0 ahookabove:1EA3 aiecyrillic:4D5 ainvertedbreve:203 aleph:2135 allequal:224C alpha:3B1
alphatonos:3AC amacron:101 ampersand:26 angbracketleft:27E8 angbracketright:27E9 angle:2220 angleleft:2329
angleright:232A angstrom:212B anoteleia:387 aogonek:105 aparen:249C apostrophemod:2BC approaches:2250
approxequal:2248 approxequalorimage:2252 approximatelyequal:2245 arc:2312 arighthalfring:1E9A aring:E5
aringacute:1FB arrowboth:2194 arrowdashdown:21E3 arrowdashleft:21E0 arrowdashright:21E2 arrowdashup:21E1
arrowdblboth:21D4 arrowdbldown:21D3 arrowdblleft:21D0 arrowdblright:21D2 arrowdblup:21D1 arrowdown:2193
arrowdownleft:2199 arrowdownright:2198 arrowdownwhite:21E9 arrowheaddownmod:2C5 arrowheadleftmod:2C2
arrowheadrightmod:2C3 arrowheadupmod:2C4 arrowhorizex:23AF arrowleft:2190 arrowleftdbl:21D0
arrowleftdblstroke:21CD arrowleftoverright:21C6 arrowleftwhite:21E6 arrowright:2192 arrowrightdblstroke:21CF
arrowrightheavy:279E arrowrightoverleft:21C4 arrowrightwhite:21E8 arrowtableft:21E4 arrowtabright:21E5
arrowup:2191 arrowupdn:2195 arrowupdnbse:21A8 arrowupdownbase:21A8 arrowupleft:2196 arrowupleftofdown:21C5
arrowupright:2197 arrowupwhite:21E7 arrowvertex:23D0 asciicircum:5E asciitilde:7E asterisk:2A
asteriskmath:2217 asterism:2042 asymptoticallyequal:2243 at:40 atilde:E3 b:62 backslash:5C bar:7C
bcircle:24D1 beamedsixteenthnotes:266C because:2235 becyrillic:431 beta:3B2 betasymbolgreek:3D0
blackcircle:25CF blackdiamond:25C6 blackdownpointingtriangle:25BC blackleftpointingpointer:25C4
blackleftpointingtriangle:25C0 blacklowerlefttriangle:25E3 blacklowerrighttriangle:25E2 blackrectangle:25AC
blackrightpointingpointer:25BA blackrightpointingtriangle:25B6 blacksmallsquare:25AA blacksmilingface:263B
blacksquare:25A0 blackstar:2605 blackupperlefttriangle:25E4 blackupperrighttriangle:25E5
blackuppointingsmalltriangle:25B4 blackuppointingtriangle:25B2 blank:2423 block:2588 bparen:249D braceex:23AA
braceleft:7B braceleftbt:23A9 braceleftmid:23A8 bracelefttp:23A7 braceright:7D bracerightbt:23AD
bracerightmid:23AC bracerighttp:23AB bracketleft:5B bracketleftbt:23A3 bracketleftex:23A2 bracketlefttp:23A1
bracketright:5D bracketrightbt:23A6 bracketrightex:23A5 bracketrighttp:23A4 breve:2D8 brevebelowcmb:32E
brevecmb:306 breveinvertedbelowcmb:32F breveinvertedcmb:311 breveinverteddoublecmb:361 bridgebelowcmb:32A
bridgeinvertedbelowcmb:33A brokenbar:A6 bstroke:180 btopbar:183 bullet:2022 bulletinverse:25D8
bulletoperator:2219 bullseye:25CE c:63 cacute:107 candrabinducmb:310 capslock:21EA careof:2105 caron:2C7
caronbelowcmb:32C caroncmb:30C carriagereturn:21B5 ccaron:10D ccedilla:E7 ccircle:24D2 ccircumflex:109
cdot:10B cdotaccent:10B cedilla:B8 cedillacmb:327 ceilingleft:2308 ceilingright:2309 cent:A2 centigrade:2103
cheabkhasiancyrillic:4BD checkmark:2713 checyrillic:447 chedescenderabkhasiancyrillic:4BF
chedescendercyrillic:4B7 chedieresiscyrillic:4F5 chekhakassiancyrillic:4CC cheverticalstrokecyrillic:4B9
chi:3C7 chook:188 circle:25CB circlemultiply:2297 circleot:2299 circleplus:2295 circlewithlefthalfblack:25D0
circlewithrighthalfblack:25D1 circumflex:2C6 circumflexbelowcmb:32D circumflexcmb:302 clear:2327
clickalveolar:1C2 clickdental:1C0 clicklateral:1C1 clickretroflex:1C3 club:2663 clubsuitblack:2663
clubsuitwhite:2667 colon:3A colonmonetary:20A1 colonsign:20A1 colontriangularhalfmod:2D1
colontriangularmod:2D0 comma:2C commaabovecmb:313 commaaboverightcmb:315 commareversedabovecmb:314
commareversedmod:2BD commaturnedabovecmb:312 commaturnedmod:2BB compass:263C congruent:2245
contourintegral:222E control:2303 controlDEL:7F copyright:A9 copyrightsans:A9 copyrightserif:A9 cparen:249E
cruzeiro:20A2 curlyand:22CF curlyor:22CE currency:A4 d:64 dagger:2020 daggerdbl:2021
dasiapneumatacyrilliccmb:485 dblarchinvertedbelowcmb:32B dblarrowleft:21D4 dblarrowright:21D2 dblgravecmb:30F
dblintegral:222C dbllowline:2017 dbllowlinecmb:333 dbloverlinecmb:33F dblprimemod:2BA dblverticalbar:2016
dblverticallineabovecmb:30E dcaron:10F dcircle:24D3 dcroat:111 decyrillic:434 degree:B0 deicoptic:3EF
deleteleft:232B deleteright:2326 delta:3B4 deltaturned:18D dialytikatonos:385 dialytikatonoscmb:344
diamond:2666 diamondsuitwhite:2662 dieresis:A8 dieresisbelowcmb:324 dieresiscmb:308 dieresistonos:385
divide:F7 divides:2223 divisionslash:2215 djecyrillic:452 dkshade:2593 dmacron:111 dnblock:2584 dollar:24
dong:20AB dotaccent:2D9 dotaccentcmb:307 dotbelowcmb:323 dotbelowcomb:323 dotlessi:131 dotmath:22C5
dottedcircle:25CC downtackbelowcmb:31E downtackmod:2D5 dparen:249F dtopbar:18C dz:1F3 dzcaron:1C6
dzeabkhasiancyrillic:4E1 dzecyrillic:455 dzhecyrillic:45F e:65 eacute:E9 earth:2641 ebreve:115 ecaron:11B
ecircle:24D4 ecircumflex:EA ecircumflexacute:1EBF ecircumflexdotbelow:1EC7 ecircumflexgrave:1EC1
ecircumflexhookabove:1EC3 ecircumflextilde:1EC5 ecyrillic:454 edblgrave:205 edieresis:EB edot:117
edotaccent:117 edotbelow:1EB9 efcyrillic:444 egrave:E8 ehookabove:1EBB eight:38 eightcircle:2467
eightcircleinversesansserif:2791 eighteencircle:2471 eighteenparen:2485 eighteenperiod:2499
eighthnotebeamed:266B eightinferior:2088 eightparen:247B eightperiod:248F eightroman:2177 eightsuperior:2078
einvertedbreve:207 eiotifiedcyrillic:465 elcyrillic:43B element:2208 elevencircle:246A elevenparen:247E
elevenperiod:2492 elevenroman:217A ellipsis:2026 ellipsisvertical:22EE emacron:113 emcyrillic:43C emdash:2014
emptyset:2205 encyrillic:43D endash:2013 endescendercyrillic:4A3 eng:14B enghecyrillic:4A5 enhookcyrillic:4C8
enspace:2002 eogonek:119 eparen:24A0 epsilon:3B5 epsilontonos:3AD equal:3D equalsuperior:207C
equivalence:2261 ercyrillic:440 ereversedcyrillic:44D escyrillic:441 esdescendercyrillic:4AB
eshreversedloop:1AA estimated:212E eta:3B7 etatonos:3AE eth:F0 etilde:1EBD eturned:1DD euro:20AC exclam:21
exclamdbl:203C exclamdown:A1 existential:2203 ezhcaron:1EF ezhreversed:1B9 ezhtail:1BA f:66 fahrenheit:2109
fcircle:24D5 feicoptic:3E5 female:2640 ff:FB00 ffi:FB03 ffl:FB04 fi:FB01 fifteencircle:246E fifteenparen:2482
fifteenperiod:2496 figuredash:2012 filledbox:25A0 filledrect:25AC firsttonechinese:2C9 fisheye:25C9
fitacyrillic:473 five:35 fivecircle:2464 fivecircleinversesansserif:278E fiveeighths:215D fiveinferior:2085
fiveparen:2478 fiveperiod:248C fiveroman:2174 fivesuperior:2075 fl:FB02 floorleft:230A floorright:230B
florin:192 forall:2200 four:34 fourcircle:2463 fourcircleinversesansserif:278D fourinferior:2084
fourparen:2477 fourperiod:248B fourroman:2173 foursuperior:2074 fourteencircle:246D fourteenparen:2481
fourteenperiod:2495 fourthtonechinese:2CB fparen:24A1 fraction:2044 franc:20A3 g:67 gacute:1F5 gamma:3B3
gammasuperior:2E0 gangiacoptic:3EB gbreve:11F gcaron:1E7 gcedilla:123 gcircle:24D6 gcircumflex:11D
gcommaaccent:123 gdot:121 gdotaccent:121 gecyrillic:433 geometricallyequal:2251 germandbls:DF
ghemiddlehookcyrillic:495 ghestrokecyrillic:493 gheupturncyrillic:491 gjecyrillic:453
glottalinvertedstroke:1BE glottalstopmod:2C0 glottalstopreversedmod:2C1 glottalstopreversedsuperior:2E4
gparen:24A2 gradient:2207 grave:60 gravebelowcmb:316 gravecmb:300 gravecomb:300 gravelowmod:2CE
gravetonecmb:340 greater:3E greaterequal:2265 greaterequalorless:22DB greaterorequivalent:2273
greaterorless:2277 greateroverequal:2267 gstroke:1E5 guillemotleft:AB guillemotright:BB guilsinglleft:2039
guilsinglright:203A h:68 haabkhasiancyrillic:4A9 hadescendercyrillic:4B3 hardsigncyrillic:44A
harpoonleftbarbup:21BC harpoonrightbarbup:21C0 hbar:127 hcircle:24D7 hcircumflex:125 heart:2665
heartsuitblack:2665 heartsuitwhite:2661 hhooksuperior:2B1 hlinebelow:1E96 hookabovecomb:309 hookcmb:309
hookpalatalizedbelowcmb:321 hookretroflexbelowcmb:322 horicoptic:3E9 horizontalbar:2015 horncmb:31B
hotsprings:2668 house:2302 hparen:24A3 hsuperior:2B0 hungarumlaut:2DD hungarumlautcmb:30B hv:195 hyphen:2D
hyphentwo:2010 i:69 iacute:ED iacyrillic:44F ibreve:12D icaron:1D0 icircle:24D8 icircumflex:EE icyrillic:456
idblgrave:209 idieresis:EF idieresiscyrillic:4E5 idotbelow:1ECB iebrevecyrillic:4D7 iecyrillic:435 igrave:EC
ihookabove:1EC9 iicyrillic:438 iinvertedbreve:20B iishortcyrillic:439 ij:133 ilde:2DC imacron:12B
imacroncyrillic:4E3 imageorapproximatelyequal:2253 increment:2206 infinity:221E integral:222B
integralbottom:2321 integralbt:2321 integralex:23AE integraltop:2320 integraltp:2320 intersection:2229
invbullet:25D8 invcircle:25D9 invsmileface:263B iocyrillic:451 iogonek:12F iota:3B9 iotadieresis:3CA
iotadieresistonos:390 iotatonos:3AF iparen:24A4 itilde:129 iucyrillic:44E izhitsacyrillic:475
izhitsadblgravecyrillic:477 j:6A jcaron:1F0 jcircle:24D9 jcircumflex:135 jecyrillic:458 jparen:24A5
jsuperior:2B2 k:6B kabashkircyrillic:4A1 kacyrillic:43A kadescendercyrillic:49B kahookcyrillic:4C4 kappa:3BA
kappasymbolgreek:3F0 kastrokecyrillic:49F kaverticalstrokecyrillic:49D kcaron:1E9 kcedilla:137 kcircle:24DA
kcommaaccent:137 kgreenlandic:138 khacyrillic:445 kheicoptic:3E7 khook:199 kjecyrillic:45C koppacyrillic:481
koroniscmb:343 kparen:24A6 ksicyrillic:46F l:6C lacute:13A lambda:3BB lambdastroke:19B largecircle:25EF
latticetop:22A4 lbar:19A lcaron:13E lcedilla:13C lcircle:24DB lcommaaccent:13C ldot:140 ldotaccent:140
leftangleabovecmb:31A lefttackbelowcmb:318 less:3C lessequal:2264 lessequalorgreater:22DA
lessorequivalent:2272 lessorgreater:2276 lessoverequal:2266 lfblock:258C lira:20A4 lj:1C9 ljecyrillic:459
logicaland:2227 logicalnot:AC logicalnotreversed:2310 logicalor:2228 longs:17F lowlinecmb:332 lozenge:25CA
lparen:24A7 lslash:142 lsquare:2113 ltshade:2591 m:6D macron:AF macronbelowcmb:331 macroncmb:304
macronlowmod:2CD male:2642 mapsto:21A6 mars:2642 mcircle:24DC middot:B7 minus:2212 minusbelowcmb:320
minuscircle:2296 minusmod:2D7 minusplus:2213 minute:2032 mparen:24A8 mu:B5 mu1:B5 muchgreater:226B
muchless:226A mugreek:3BC multiply:D7 musicalnote:266A musicalnotedbl:266B musicflatsign:266D
musicsharpsign:266F n:6E nabla:2207 nacute:144 napostrophe:149 nbspace:A0 ncaron:148 ncedilla:146
ncircle:24DD ncommaaccent:146 negationslash:338 newsheqelsign:20AA nine:39 ninecircle:2468
ninecircleinversesansserif:2792 nineinferior:2089 nineparen:247C nineperiod:2490 nineroman:2178
ninesuperior:2079 nineteencircle:2472 nineteenparen:2486 nineteenperiod:249A nj:1CC njecyrillic:45A
nlegrightlong:19E nonbreakingspace:A0 notcontains:220C notelement:2209 notelementof:2209 notequal:2260
notgreater:226F notgreaternorequal:2271 notgreaternorless:2279 notidentical:2262 notless:226E
notlessnorequal:2270 notparallel:2226 notprecedes:2280 notsubset:2284 notsucceeds:2281 notsuperset:2285
nparen:24A9 nsuperior:207F ntilde:F1 nu:3BD numbersign:23 numeralsigngreek:374 numeralsignlowergreek:375
numero:2116 o:6F oacute:F3 obarredcyrillic:4E9 obarreddieresiscyrillic:4EB obreve:14F ocaron:1D2 ocircle:24DE
ocircumflex:F4 ocircumflexacute:1ED1 ocircumflexdotbelow:1ED9 ocircumflexgrave:1ED3 ocircumflexhookabove:1ED5
ocircumflextilde:1ED7 ocyrillic:43E odblacute:151 odblgrave:20D odieresis:F6 odieresiscyrillic:4E7
odotbelow:1ECD oe:153 ogonek:2DB ogonekcmb:328 ograve:F2 ohookabove:1ECF ohorn:1A1 ohornacute:1EDB
ohorndotbelow:1EE3 ohorngrave:1EDD ohornhookabove:1EDF ohorntilde:1EE1 ohungarumlaut:151 oi:1A3
oinvertedbreve:20F omacron:14D omega:3C9 omega1:3D6 omegacyrillic:461 omegaroundcyrillic:47B
omegatitlocyrillic:47D omegatonos:3CE omicron:3BF omicrontonos:3CC one:31 onecircle:2460
onecircleinversesansserif:278A onedotenleader:2024 oneeighth:215B onehalf:BD oneinferior:2081 oneparen:2474
oneperiod:2488 onequarter:BC oneroman:2170 onesuperior:B9 onethird:2153 oogonek:1EB oogonekmacron:1ED
oparen:24AA openbullet:25E6 option:2325 ordfeminine:AA ordmasculine:BA orthogonal:221F oslash:F8
oslashacute:1FF ostrokeacute:1FF otcyrillic:47F otilde:F5 overline:203E overlinecmb:305 overscore:AF p:70
pagedown:21DF pageup:21DE palatalizationcyrilliccmb:484 palochkacyrillic:4C0 paragraph:B6 parallel:2225
parenleft:28 parenleftbt:239D parenleftex:239C parenleftinferior:208D parenleftsuperior:207D parenlefttp:239B
parenright:29 parenrightbt:23A0 parenrightex:239F parenrightinferior:208E parenrightsuperior:207E
parenrighttp:239E partialdiff:2202 pcircle:24DF pecyrillic:43F pemiddlehookcyrillic:4A7 percent:25 period:2E
periodcentered:B7 perispomenigreekcmb:342 perpendicular:22A5 perthousand:2030 peseta:20A7 phi:3C6 phi1:3D5
phisymbolgreek:3D5 phook:1A5 pi:3C0 pisymbolgreek:3D6 plus:2B plusbelowcmb:31F pluscircle:2295 plusminus:B1
plusmod:2D6 plussuperior:207A pointingindexdownwhite:261F pointingindexleftwhite:261C
pointingindexrightwhite:261E pointingindexupwhite:261D pparen:24AB precedes:227A prescription:211E
primemod:2B9 primereversed:2035 product:220F projective:2305 propellor:2318 propersubset:2282
propersuperset:2283 proportion:2237 proportional:221D psi:3C8 psicyrillic:471 psilipneumatacyrilliccmb:486
q:71 qcircle:24E0 qparen:24AC quarternote:2669 question:3F questiondown:BF questiongreek:37E quotedbl:22
quotedblbase:201E quotedblleft:201C quotedblright:201D quoteleft:2018 quoteleftreversed:201B
quotereversed:201B quoteright:2019 quoterightn:149 quotesinglbase:201A quotesingle:27 r:72 racute:155
radical:221A radicalex:203E ratio:2236 rcaron:159 rcedilla:157 rcircle:24E1 rcommaaccent:157 rdblgrave:211
referencemark:203B reflexsubset:2286 reflexsuperset:2287 registered:AE registersans:AE registerserif:AE
reversedtilde:223D revlogicalnot:2310 rho:3C1 rhookturnedsuperior:2B5 rhosymbolgreek:3F1 rhotichookmod:2DE
rightangle:221F righttackbelowcmb:319 righttriangle:22BF ring:2DA ringbelowcmb:325 ringcmb:30A
ringhalfleft:2BF ringhalfleftbelowcmb:31C ringhalfleftcentered:2D3 ringhalfright:2BE
ringhalfrightbelowcmb:339 ringhalfrightcentered:2D2 rinvertedbreve:213 rparen:24AD rtblock:2590
rturnedsuperior:2B4 s:73 sacute:15B scaron:161 scedilla:15F schwacyrillic:4D9 schwadieresiscyrillic:4DB
scircle:24E2 scircumflex:15D scommaaccent:219 seagullbelowcmb:33C second:2033 secondtonechinese:2CA
section:A7 semicolon:3B seven:37 sevencircle:2466 sevencircleinversesansserif:2790 seveneighths:215E
seveninferior:2087 sevenparen:247A sevenperiod:248E sevenroman:2176 sevensuperior:2077 seventeencircle:2470
seventeenparen:2484 seventeenperiod:2498 sfthyphen:AD shacyrillic:448 shade:2592 shadedark:2593
shadelight:2591 shademedium:2592 shchacyrillic:449 sheicoptic:3E3 sheqel:20AA sheqelhebrew:20AA
shhacyrillic:4BB shimacoptic:3ED sigma:3C3 sigma1:3C2 sigmafinal:3C2 sigmalunatesymbolgreek:3F2 similar:223C
six:36 sixcircle:2465 sixcircleinversesansserif:278F sixinferior:2086 sixparen:2479 sixperiod:248D
sixroman:2175 sixsuperior:2076 sixteencircle:246F sixteenparen:2483 sixteenperiod:2497 slash:2F slong:17F
slongdotaccent:1E9B smileface:263A softhyphen:AD softsigncyrillic:44C soliduslongoverlaycmb:338
solidusshortoverlaycmb:337 space:20 spacehackarabic:20 spade:2660 spadesuitblack:2660 spadesuitwhite:2664
sparen:24AE squarebelowcmb:33B squarediagonalcrosshatchfill:25A9 squarehorizontalfill:25A4
squareorthogonalcrosshatchfill:25A6 squareupperlefttolowerrightfill:25A7 squareupperrighttolowerleftfill:25A8
squareverticalfill:25A5 squarewhitewithsmallblack:25A3 sterling:A3 strokelongoverlaycmb:336
strokeshortoverlaycmb:335 subset:2282 subsetnotequal:228A subsetorequal:2286 succeeds:227B suchthat:220B
summation:2211 sun:263C superset:2283 supersetnotequal:228B supersetorequal:2287 t:74 tackdown:22A4
tackleft:22A3 tau:3C4 tbar:167 tcaron:165 tcedilla:163 tcircle:24E3 tcommaaccent:163 tdieresis:1E97
tecyrillic:442 tedescendercyrillic:4AD telephone:2121 telephoneblack:260E tencircle:2469 tenparen:247D
tenperiod:2491 tenroman:2179 tetsecyrillic:4B5 thereexists:2203 therefore:2234 theta:3B8 theta1:3D1
thetasymbolgreek:3D1 thirteencircle:246C thirteenparen:2480 thirteenperiod:2494 thook:1AD thorn:FE
thousandcyrillic:482 three:33 threecircle:2462 threecircleinversesansserif:278C threeeighths:215C
threeinferior:2083 threeparen:2476 threeperiod:248A threequarters:BE threeroman:2172 threesuperior:B3
tilde:2DC tildebelowcmb:330 tildecmb:303 tildecomb:303 tildedoublecmb:360 tildeoperator:223C
tildeoverlaycmb:334 tildeverticalcmb:33E timescircle:2297 titlocyrilliccmb:483 tonebarextrahighmod:2E5
tonebarextralowmod:2E9 tonebarhighmod:2E6 tonebarlowmod:2E8 tonebarmidmod:2E7 tonefive:1BD tonesix:185
tonetwo:1A8 tonos:384 tpalatalhook:1AB tparen:24AF trademark:2122 trademarksans:2122 trademarkserif:2122
triagdn:25BC triaglf:25C4 triagrt:25BA triagup:25B2 tsecyrillic:446 tshecyrillic:45B twelvecircle:246B
twelveparen:247F twelveperiod:2493 twelveroman:217B twentycircle:2473 twentyparen:2487 twentyperiod:249B
two:32 twocircle:2461 twocircleinversesansserif:278B twodotenleader:2025 twodotleader:2025 twoinferior:2082
twoparen:2475 twoperiod:2489 tworoman:2171 twostroke:1BB twosuperior:B2 twothirds:2154 u:75 uacute:FA
ubreve:16D ucaron:1D4 ucircle:24E4 ucircumflex:FB ucyrillic:443 udblacute:171 udblgrave:215 udieresis:FC
udieresisacute:1D8 udieresiscaron:1DA udieresiscyrillic:4F1 udieresisgrave:1DC udieresismacron:1D6
udotbelow:1EE5 ugrave:F9 uhookabove:1EE7 uhorn:1B0 uhornacute:1EE9 uhorndotbelow:1EF1 uhorngrave:1EEB
uhornhookabove:1EED uhorntilde:1EEF uhungarumlaut:171 uhungarumlautcyrillic:4F3 uinvertedbreve:217
ukcyrillic:479 umacron:16B umacroncyrillic:4EF underscore:5F underscoredbl:2017 union:222A universal:2200
uogonek:173 uparen:24B0 upblock:2580 upsilon:3C5 upsilondieresis:3CB upsilondieresistonos:3B0
upsilontonos:3CD uptackbelowcmb:31D uptackmod:2D4 uring:16F ushortcyrillic:45E ustraightcyrillic:4AF
ustraightstrokecyrillic:4B1 utilde:169 v:76 vcircle:24E5 vecyrillic:432 venus:2640 verticalbar:7C
verticallineabovecmb:30D verticallinebelowcmb:329 verticallinelowmod:2CC verticallinemod:2C8
visiblespace:2423 vparen:24B1 w:77 wacute:1E83 wcircle:24E6 wcircumflex:175 wdieresis:1E85 wdotaccent:1E87
wdotbelow:1E89 weierstrass:2118 wgrave:1E81 whitebullet:25E6 whitecircle:25CB whitecircleinverse:25D9
whitediamond:25C7 whitediamondcontainingblacksmalldiamond:25C8 whitedownpointingsmalltriangle:25BF
whitedownpointingtriangle:25BD whiteleftpointingsmalltriangle:25C3 whiteleftpointingtriangle:25C1
whiterightpointingsmalltriangle:25B9 whiterightpointingtriangle:25B7 whitesmallsquare:25AB
whitesmilingface:263A whitesquare:25A1 whitestar:2606 whitetelephone:260F whiteuppointingsmalltriangle:25B5
whiteuppointingtriangle:25B3 won:20A9 wparen:24B2 wring:1E98 wsuperior:2B7 wynn:1BF x:78 xabovecmb:33D
xcircle:24E7 xdieresis:1E8D xdotaccent:1E8B xi:3BE xparen:24B3 xsuperior:2E3 y:79 yacute:FD yatcyrillic:463
ycircle:24E8 ycircumflex:177 ydieresis:FF ydotaccent:1E8F yen:A5 yericyrillic:44B yerudieresiscyrillic:4F9
ygrave:1EF3 yhook:1B4 yicyrillic:457 yinyang:262F yotgreek:3F3 yparen:24B4 ypogegrammeni:37A
ypogegrammenigreekcmb:345 yr:1A6 yring:1E99 ysuperior:2B8 yusbigcyrillic:46B yusbigiotifiedcyrillic:46D
yuslittlecyrillic:467 yuslittleiotifiedcyrillic:469 z:7A zacute:17A zcaron:17E zcircle:24E9 zcircumflex:1E91
zdot:17C zdotaccent:17C zdotbelow:1E93 zecyrillic:437 zedescendercyrillic:499 zedieresiscyrillic:4DF zero:30
zeroinferior:2080 zerosuperior:2070 zerowidthnonjoiner:200C zerowidthspace:200B zeta:3B6 zhebrevecyrillic:4C2
zhecyrillic:436 zhedescendercyrillic:497 zhedieresiscyrillic:4DD zlinebelow:1E95 zparen:24B5 zstroke:1B6
`

// The names of its glyphs, which are an "a" and this number
@(rodata)
@(private)
DINGBAT_NAMES := [256]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 1, 2, 202, 3, 4, 5, 119, 118, 117, 11, 12, 13, 14, 15, 16,
	105, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 6, 7, 8,
	9, 10, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42,
	43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58,
	59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74,
	203, 75, 204, 76, 77, 78, 79, 81, 82, 83, 84, 97, 98, 99, 100, 0,
	89, 90, 93, 94, 91, 92, 205, 85, 206, 86, 87, 88, 95, 96, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 101, 102, 103, 104, 106, 107, 108, 112, 111, 110, 109, 120, 121, 122, 123,
	124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 134, 135, 136, 137, 138, 139,
	140, 141, 142, 143, 144, 145, 146, 147, 148, 149, 150, 151, 152, 153, 154, 155,
	156, 157, 158, 159, 160, 161, 163, 164, 196, 165, 192, 166, 167, 168, 169, 170,
	171, 172, 173, 162, 174, 175, 176, 177, 178, 179, 193, 180, 199, 181, 200, 182,
	0, 201, 183, 184, 197, 185, 194, 198, 186, 195, 187, 188, 189, 190, 191, 0,
}
