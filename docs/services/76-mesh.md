## 76 A Mesh of Machines: `userspace/lib/net/mesh`, `bridge`, and `meta/ota -- mesh`

- **76.1 What it is:** Machines that know each other by their keys, and one of them, the hub, that all can reach. The others connect to it from wherever they are and stay connected, so a machine behind a router that lets nobody in can still be reached, and only the hub needs one open port. No other company or server has a part in it. The hub is a computer with `meta`, on Windows or Linux, or a machine with Ragnarök. `lib:net/mesh` is all of the protocol and does no input or output, so both run the same code.
- **76.2 Keys and lists:** Each machine has an Ed25519 key of its own in `.ragnarok/node.key`, and `.ragnarok/mesh.ini` beside it names the others with their public keys and what each may do. There is nobody who signs keys: the list on the machine that does something decides, and taking a machine out of it ends its links at once. `bridge` watches the file. A list that it cannot read lets nobody in, and another `[node]` section has it begin again. `init` starts this `bridge`, the third of its kind, only if `mesh.ini` is there when the machine starts.

```
[node]
name = laptop
hub = hub.example.org:47111
hub_key = <64 digits>
listen = 47111                   # optional: others can connect here, too
routed = true                    # optional: also from beyond the link (Security 3.31)
relays = true                    # only on the hub

[peer desk]
key = <64 digits>
rights = rpc fs cpu
export = 1:/notes                # up to 8 folders in all
reads = 1:/photos                # the same, but nothing there can be changed
```

- **76.3 A link** (`link.odin` has the steps): X25519 and ML-KEM-768 together make the secret, joined as in [RFC 10024, 4.3](https://www.rfc-editor.org/rfc/rfc10024.html#section-4.3), so somebody who records it now needs to break both. Both sides sign all that was said with Ed25519. Who opens a link has to know the key of the other side, and that side says nothing to somebody who does not show that. Records are encrypted with ChaCha20-Poly1305, and after 4096 of them a direction gets a new key that does not lead back to the old one. All that is secret is wiped once it is used. *(Trade-off: these steps are ours, and nobody else has examined them. TLS would need certificates for machines that have only keys. They use only what TLS uses too.)*
- **76.4 Streams:** A link carries up to 8 streams at once, each opened by the name of a service. One side may only send as much on a stream as the other has room for (128 KiB), so a slow one does not hold up the rest. No machine gets more than half of the links, streams and buffers of another one, or could keep the others from it. *(Trade-off: two that work together still can.)* A side says something every 20 s; after 60 s of silence the link is over, and the hub is tried again after 1 s, then 2, and at most 60.
- **76.5 Through the hub:** The stream `relay` leads to another machine, and the two make a link of their own in it. So the hub passes on what it can neither read nor change, and has no say in who may do what: it knows only who speaks with whom, when, and how much. Who a machine is only its key says, never the name that it gives itself, or a hub could say that it is the one that was asked for. If a machine also listens, `meta` first tries for 0.7 s to reach it straight, where the hub sees it.
- **76.6 `rpc`:** The methods that `describe` lists (24.4). Each request has a stream of its own, so there is no connection that keeps others out (24.12). Two requests are done one after the other.
- **76.7 `fs`:** `list`, `stat`, `read`, `write`, `make` and `remove`, only at or below what `mesh.ini` exports to that machine. The idea is `exportfs` of Plan 9 ([*The Organization of Networks in Plan 9*, 6.1](http://doc.cat-v.org/plan_9/4th_edition/papers/net/)). A file that is written is there once all of it has come, and until then the old one stays. If 64 KiB more, or the end, do not come within 20 s it is dropped, as a volume has only one at a time on its way from the mesh. *(Trade-off: a folder of another machine cannot be mounted. A file service for that would have to answer when the network does not, and nothing here needs it yet.)*
- **76.8 `cpu`:** A line of utilities with its input and output, in a terminal without a window (9.13) that `init` gives the exported folders and nothing else. What it prints comes at once, and what a person would be told at the end, as that is when such a terminal says it. One line at a time. It ends when whoever asked is gone. After the `cpu` command of Plan 9, but the files are those of the machine that computes, and not of the one that asks.
- **76.9 `status`:** Who is there, how long ago something came from each, the time there and back, and where it is. Everybody in the list of the hub can ask.
- **76.10 As a hub:** Ragnarök takes up to 7 links at once, as a program has 8 channels to the network and one is for the utilities it starts. `meta` takes 64. If all are in use, one that has not said who it is after 2 s makes room.
- **76.11 Why streams, and not a network of its own:** WireGuard and what is built on it carry IP packets, so each machine gets a second address, and then every port of every machine is reachable and has to be guarded. That needs a network device, routes, and names for the addresses. Here nobody asks for an address: they ask a machine for a service by name, as `dial` and `import` do in Plan 9 (5.1 and 6.1 of the same paper), and what was not exported cannot even be named. All of it is in Ring 3, and the kernel does not change. *(Trade-off: programs that speak TCP to another machine cannot use the mesh, and as all streams share one TCP connection, a lost packet holds all of them up.)*
- **76.12 Left out:** Opening a path between two machines that are both behind routers without the hub, more than one hub, a mesh that a phone can be part of, and offering the files of a computer that runs `meta`: it can only be the hub or ask.

Setting it up, with a hub and a laptop:

```
odin run meta/ota -- mesh keygen --name=hub                    # on each computer: its key, and the lines for the others
odin run meta/ota -- mesh hub                                  # on the hub, with relays and a [peer] for each in its list
odin run meta/ota -- mesh keygen --dir=<folder> --name=laptop  # both files go to 1:/.ragnarok/ of the laptop
odin run meta/ota -- mesh status
odin run meta/ota -- mesh rpc --peer=laptop windows
odin run meta/ota -- mesh get --peer=laptop 1:/notes/todo.md
odin run meta/ota -- mesh cpu --peer=laptop grep -rn TODO 1:/notes
odin run meta/ota -- mesh deploy --peer=laptop --reboot
```
