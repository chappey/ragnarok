## 74 Wi-Fi: `userspace/lib/net/wifi`

- **74.1 What it is:** All of 802.11 that a station needs, between the frames of a radio and those of Ethernet: reading beacons, joining a network, the keys of WPA2 with a passphrase, and encryption. It has no device, no clock, and no memory of its own, so it can be tried out on any machine.
- **74.2 Networks:** Open ones, and WPA2 with a passphrase and AES. Not WPA3, the first WPA, WEP, or names and passwords for each user; networks that insist on protected management frames or on members with 802.11n or newer are refused too, before anything is sent. One that offers both WPA2 and WPA3 works.
- **74.3 Speed:** The rates of 802.11a and g, so at most 54 Mbit/s and about half of that for what is in the frames. *(Trade-off: 802.11n and later need frames joined to larger ones, with a window of them to put in order, for what a desktop with small files does not miss.)*
- **74.4 Keys:** The 4-way handshake proves that both sides know the passphrase, and what the access point says there about its security has to be what its beacons said. If it asks for our proof again, it gets the same nonce, as it may still take the answer to its first question. A key that comes a second time is not set again, as its counter would begin anew. Each frame has to have a higher counter than the one before. Once there are keys, nothing without encryption is taken. With a passphrase an open network of the same name is never joined, however strong it is: anybody can set one up, and would get everything as it is.
- **74.5 Encryption in software:** The processor does it, not the card. *(Trade-off: some of its time for each frame, but the code is the same for every card, the kernel never sees a key, and known answers check it.)*
- **74.6 Left out:** Fragments, QoS, roaming from one access point to the next, and saying goodbye with proof: anyone near can end a connection of WPA2, and it is then made again.

```
beacon_read     :: proc(frame: []u8, channel: u8, signal: i8) -> (n: Network, ok: bool)
station_begin   :: proc(s: ^Station, mac: [6]u8, network: ^Network, passphrase: string, seed: [32]u8, now: u64, send: Send, user_ptr: rawptr)
station_tick    :: proc(s: ^Station, now: u64) -> (due_us: u64)
station_receive :: proc(s: ^Station, frame: []u8, now: u64) -> (ethernet: []u8)
station_wrap    :: proc(s: ^Station, buffer: []u8, length: int) -> (frame: []u8)
station_end     :: proc(s: ^Station)
```
