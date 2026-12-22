#+private
package virtio_net

// Structures and registers of Virtio 1.2.

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1180001
VENDOR :: 0x1AF4
DEVICE :: 0x1041
DEVICE_TRANSITIONAL :: 0x1000

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1240004
CAPABILITY :: 0x09
Structure :: enum u8 {
	Common = 1,
	Notify = 2,
	Device = 4,
}

// Offsets in the common configuration.
// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1270003
DEVICE_FEATURE_SELECT :: 0x00
DEVICE_FEATURE :: 0x04
DRIVER_FEATURE_SELECT :: 0x08
DRIVER_FEATURE :: 0x0C
CONFIG_VECTOR :: 0x10
STATUS :: 0x14
QUEUE_SELECT :: 0x16
QUEUE_SIZE :: 0x18
QUEUE_VECTOR :: 0x1A
QUEUE_ENABLE :: 0x1C
QUEUE_NOTIFY_OFF :: 0x1E
QUEUE_DESCRIPTORS :: 0x20
QUEUE_DRIVER :: 0x28
QUEUE_DEVICE :: 0x30
COMMON_BYTES :: 0x38

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-110001
ACKNOWLEDGE :: 1
DRIVER :: 2
DRIVER_OK :: 4
FEATURES_OK :: 8
FAILED :: 128

NO_VECTOR :: 0xFFFF // https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-1520002

// Feature bits: the second word starts at bit 32.
// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-2200003
FEATURE_MAC :: 1 << 5
FEATURE_VERSION_1 :: 1 << (32 - 32)
FEATURE_ACCESS_PLATFORM :: 1 << (33 - 32) // it goes through the IOMMU like any device

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-430005
Descriptor :: struct {
	address: u64,
	length:  u32,
	flags:   u16,
	next:    u16,
}
#assert(size_of(Descriptor) == 16)
DESCRIPTOR_NEXT :: 1
DESCRIPTOR_WRITE :: 2

// https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html#x1-540008
Used :: struct {
	id:     u32,
	length: u32,
}
#assert(size_of(Used) == 8)
