#+private
// Registers and structures of [spec:hda-1.0a]. No logic.
package hda

// Controller registers. [spec:hda-1.0a#p30] (3.3.2) to [spec:hda-1.0a#p37] (3.3.15)
GCAP :: 0x00 // 16 bits
GCTL :: 0x08
STATESTS :: 0x0E // 16 bits
INTCTL :: 0x20

// The command ring (CORB). [spec:hda-1.0a#p38] (3.3.18) to [spec:hda-1.0a#p40] (3.3.24)
CORBLBASE :: 0x40
CORBUBASE :: 0x44
CORBWP :: 0x48 // 16 bits
CORBRP :: 0x4A // 16 bits
CORBCTL :: 0x4C // 8 bits
CORBSIZE :: 0x4E // 8 bits

// The response ring (RIRB). [spec:hda-1.0a#p41] (3.3.25) to [spec:hda-1.0a#p43] (3.3.31)
RIRBLBASE :: 0x50
RIRBUBASE :: 0x54
RIRBWP :: 0x58 // 16 bits
RINTCNT :: 0x5A // 16 bits
RIRBCTL :: 0x5C // 8 bits
RIRBSTS :: 0x5D // 8 bits
RIRBSIZE :: 0x5E // 8 bits

// Stream descriptors, input ones first. [spec:hda-1.0a#p45] (3.3.34) to [spec:hda-1.0a#p51] (3.3.43)
STREAMS :: 0x80
STREAM_STRIDE :: 0x20
SD_CTL :: 0x00 // 24 bits
SD_STS :: 0x03 // 8 bits
SD_LPIB :: 0x04
SD_CBL :: 0x08
SD_LVI :: 0x0C // 16 bits
SD_FMT :: 0x12 // 16 bits
SD_BDPL :: 0x18
SD_BDPU :: 0x1C

SD_RESET :: 1 << 0
SD_RUN :: 1 << 1
SD_INTERRUPT_ON_COMPLETION :: 1 << 2
SD_STATUS_ALL :: 0x1C // the three status bits, each cleared by writing a one. [spec:hda-1.0a#p47] (3.3.36)

// [spec:hda-1.0a#p57] (3.6.3)
Buffer_Descriptor :: struct {
	address: u64,
	length:  u32,
	flags:   u32, // bit 0: interrupt when done
}
#assert(size_of(Buffer_Descriptor) == 16)
