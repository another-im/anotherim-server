# LiveKit, the voice channels' media server

MUX's voice channels need a media server, [LiveKit](https://livekit.io). MUX has one in its own image, and you
need do nothing. `WITH_LIVEKIT=yes` runs it in a container of its own instead, for one reason: LiveKit reads what the
whole internet sends it, and a fault in it then reaches neither MUX's rooms nor the server.

It needs `WITH_MUX=yes`, with MUX 0.4-rc4 or later, and is of no use without it. Calls between two people never go through it.

## Turning it on

```sh
make env DOMAIN=<domain> IP=<address> WITH_LIVEKIT=yes
make up  DOMAIN=<domain>
```

**A deployment that had MUX before 2026.12-6** keeps its older MUX, and `make up` refuses the two together. Back up the volume
`mux`, then name the new one in the same command: `make env ... WITH_LIVEKIT=yes MUX_IMAGE=dev.another.im/another-im/mux:0.4-rc5`.

A call has **at most 10 people**, whatever a channel's owner allows; `LIVEKIT_CALL_SIZE=25` at `make env` lets in 25.
MUX's own LiveKit has no such limit for the whole server.

**Calls that go on at that moment end.** Rooms and messages stay. `WITH_LIVEKIT=no` and `make up` go back to MUX's own.

| | |
|---|---|
| the TLS proxy, `sfu.<domain>` to 127.0.0.1:7880 | as for MUX's own: [rooms.md](rooms.md#mux-as-the-rooms) has it for nginx |
| ports for everybody | 50000-50007 and 50100-50200 udp, 7881 tcp, 3479 udp, 5349 tcp |

Where MUX's own ran, these are open already, and 50008-50099 udp may be closed.

`make status` counts the calls and the people in them. `make check` looks whether `sfu.<domain>` answers.

## After a new certificate

LiveKit reads it at its start alone. It is started again by itself, within a minute, when nobody is in a call.
When there is always somebody, that is done after three days all the same, and the calls of that moment end;
people can join again at once. The certificate is only for its TURN by TLS, the way for those behind the strictest networks.

## How much it carries

Measured with LiveKit's own load tool, on 2 processor cores:

| calls at once | cores | sent out |
|---|---|---|
| 1 of 4 people with video | 0.03 | 10 Mbit/s |
| 10 of 10 | 0.85 | 280 Mbit/s |

So the line is the limit, not the processor: think of it before you set `LIVEKIT_CALL_SIZE` higher.

## Good to know

- **It asks nobody outside anything**: no address, no STUN server, no statistics. `tests/livekit.sh` looks.
- In a cluster it runs on one host, MUX's. While that host is away there are no group calls.
- With several `DOMAINS` the voice is the first one's.
- `LIVEKIT_IMAGE` names another image. Its configuration is `state/<domain>/livekit/env`, written anew by every `make env`.
