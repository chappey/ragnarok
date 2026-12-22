package virtio_net

// Structures and registers of Virtio 1.2.

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1180001
@(private)
VENDOR :: 0x1AF4
@(private)
DEVICE :: 0x1041
@(private)
DEVICE_TRANSITIONAL :: 0x1000

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1240004
@(private)
CAPABILITY :: 0x09
@(private)
Structure :: enum u8 {
	Common = 1,
	Notify = 2,
	Device = 4,
}

// Offsets in the common configuration.
// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1270003
@(private)
DEVICE_FEATURE_SELECT :: 0x00
@(private)
DEVICE_FEATURE :: 0x04
@(private)
DRIVER_FEATURE_SELECT :: 0x08
@(private)
DRIVER_FEATURE :: 0x0C
@(private)
CONFIG_VECTOR :: 0x10
@(private)
STATUS :: 0x14
@(private)
QUEUE_SELECT :: 0x16
@(private)
QUEUE_SIZE :: 0x18
@(private)
QUEUE_VECTOR :: 0x1A
@(private)
QUEUE_ENABLE :: 0x1C
@(private)
QUEUE_NOTIFY_OFF :: 0x1E
@(private)
QUEUE_DESCRIPTORS :: 0x20
@(private)
QUEUE_DRIVER :: 0x28
@(private)
QUEUE_DEVICE :: 0x30
@(private)
COMMON_BYTES :: 0x38

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-110001
@(private)
ACKNOWLEDGE :: 1
@(private)
DRIVER :: 2
@(private)
DRIVER_OK :: 4
@(private)
FEATURES_OK :: 8
@(private)
FAILED :: 128

@(private)
NO_VECTOR :: 0xFFFF // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1520002

// Feature bits: the second word starts at bit 32.
// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2200003
@(private)
FEATURE_MAC :: 1 << 5
@(private)
FEATURE_VERSION_1 :: 1 << (32 - 32)
@(private)
FEATURE_ACCESS_PLATFORM :: 1 << (33 - 32) // it goes through the IOMMU like any device

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-430005
@(private)
Descriptor :: struct {
	address: u64,
	length:  u32,
	flags:   u16,
	next:    u16,
}
#assert(size_of(Descriptor) == 16)
@(private)
DESCRIPTOR_NEXT :: 1
@(private)
DESCRIPTOR_WRITE :: 2

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-540008
@(private)
Used :: struct {
	id:     u32,
	length: u32,
}
#assert(size_of(Used) == 8)

HEADER_BYTES :: 12 // before each frame. https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2280006
