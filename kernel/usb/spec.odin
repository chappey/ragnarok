#+private
package usb

CONFIGURATION_BYTES_MOST :: 2048 // our choice: far above any keyboard, mouse or hub

ADDRESS_MS :: u64(2) // USB 2.0, 9.2.6.3

// USB 2.0, table 9-4
CLEAR_FEATURE     :: u8(1)
SET_FEATURE       :: u8(3)
GET_DESCRIPTOR    :: u8(6)
SET_CONFIGURATION :: u8(9)

// USB 2.0, table 9-5
DESCRIPTOR_DEVICE        :: u8(1)
DESCRIPTOR_CONFIGURATION :: u8(2)
DESCRIPTOR_INTERFACE     :: u8(4)
DESCRIPTOR_ENDPOINT      :: u8(5)

DESCRIPTOR_ENDPOINT_COMPANION :: u8(48) // USB 3.2, table 9-6

ENDPOINT_HALT :: u16(0) // USB 2.0, table 9-6

// HID 1.11, 7.1
DESCRIPTOR_HID    :: u8(0x21)
DESCRIPTOR_REPORT :: u8(0x22)

CLASS_HID :: u8(3)
CLASS_HUB :: u8(9)

// USB 2.0, 11.23.2.1; USB 3.2, 10.15.2.1
DESCRIPTOR_HUB       :: u8(0x29)
DESCRIPTOR_HUB_SUPER :: u8(0x2A)

// USB 2.0, 11.24.2; USB 3.2, 10.16.2
GET_STATUS    :: u8(0)
SET_HUB_DEPTH :: u8(12)

// USB 2.0, table 11-17
PORT_RESET    :: u16(4)
PORT_POWER    :: u16(8)
CHANGED_RESET :: u16(20)

// USB 2.0, 11.24.2.7.1
PORT_CONNECTED  :: u16(1) << 0
PORT_ENABLED    :: u16(1) << 1
PORT_IN_RESET   :: u16(1) << 4
PORT_LOW_SPEED  :: u16(1) << 9
PORT_HIGH_SPEED :: u16(1) << 10

HUB_REPORT_MOST :: 64 // our choice: far more than one bit per port needs. USB 2.0, 11.12.4
HUB_RESET_MS :: 500 // our choice: 20 ms is typical. USB 2.0, 11.5.1.5

// HID 1.11, 7.2.4 and 7.2.6
SET_IDLE     :: u8(10)
SET_PROTOCOL :: u8(11)
