// Registers and structures of High Definition Audio 1.0a. No logic.
package hda

// Controller registers. High Definition Audio 1.0a, 3.3.2 to 3.3.15
@(private)
GCAP :: 0x00 // 16 bits
@(private)
GCTL :: 0x08
@(private)
STATESTS :: 0x0E // 16 bits
@(private)
INTCTL :: 0x20

// The ring of commands to the codecs. High Definition Audio 1.0a, 3.3.18 to 3.3.24
@(private)
CORBLBASE :: 0x40
@(private)
CORBUBASE :: 0x44
@(private)
CORBWP :: 0x48 // 16 bits
@(private)
CORBRP :: 0x4A // 16 bits
@(private)
CORBCTL :: 0x4C // 8 bits
@(private)
CORBSIZE :: 0x4E // 8 bits

// The ring of their responses. High Definition Audio 1.0a, 3.3.25 to 3.3.31
@(private)
RIRBLBASE :: 0x50
@(private)
RIRBUBASE :: 0x54
@(private)
RIRBWP :: 0x58 // 16 bits
@(private)
RINTCNT :: 0x5A // 16 bits
@(private)
RIRBCTL :: 0x5C // 8 bits
@(private)
RIRBSTS :: 0x5D // 8 bits
@(private)
RIRBSIZE :: 0x5E // 8 bits

// Stream descriptors, input ones first. High Definition Audio 1.0a, 3.3.34 to 3.3.43
@(private)
STREAMS :: 0x80
@(private)
STREAM_STRIDE :: 0x20
@(private)
SD_CTL :: 0x00 // 24 bits
@(private)
SD_STS :: 0x03 // 8 bits
@(private)
SD_LPIB :: 0x04
@(private)
SD_CBL :: 0x08
@(private)
SD_LVI :: 0x0C // 16 bits
@(private)
SD_FMT :: 0x12 // 16 bits
@(private)
SD_BDPL :: 0x18
@(private)
SD_BDPU :: 0x1C

@(private)
SD_RESET :: 1 << 0
@(private)
SD_RUN :: 1 << 1
@(private)
SD_INTERRUPT_ON_COMPLETION :: 1 << 2
@(private)
SD_STATUS_ALL :: 0x1C // the three status bits, each cleared by writing a one. 3.3.36

// High Definition Audio 1.0a, 3.6.3
@(private)
Buffer_Descriptor :: struct {
	address: u64,
	length:  u32,
	flags:   u32, // bit 0: interrupt when done
}
#assert(size_of(Buffer_Descriptor) == 16)
