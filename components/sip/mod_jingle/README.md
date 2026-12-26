# mod_jingle

FreeSWITCH as an XMPP component whose addresses are telephone numbers: a
person calls `+37251234567@sip.example.org` with any client that has Jingle
calls, and a call from the telephone network rings the person's devices.

    XMPP server --XEP-0114--> jingle_xmpp.c --> people.c      may this account call there?
                                   |
                              jingle_sdp.c                     Jingle <-> SDP, every value checked
                                   |
                              mod_jingle.c --> switch_core_media (ICE, DTLS-SRTP, codecs, RFC 4733)

- `trunk.c` keeps the addresses the operator's calls are taken from, as its name has them.
- `jingle_sdp.c`, `people.c` and `trunk.c` know nothing of FreeSWITCH; `make test` runs
  their tests under ASan and UBSan.
- `countries.h`, how long numbers are in each country and which are costly, is made
  by `tools/countries.py` from libphonenumber's metadata; a newer one now and then
  is worth it.
- `../tests/component.py` runs the whole of it between a server and an operator
  it plays itself.
- Its configuration is `jingle.conf` in `../conf/freeswitch.xml`; how to use
  the gateway is in `docs/sip.md` of this repository.

Spoken: XEP-0030, 0100 (`jabber:iq:gateway`), 0114, 0115, 0166, 0167, 0176,
0199, 0320, 0338, 0339, 0353. Audio alone, ICE and DTLS-SRTP alone.

Not made: ICE restart, `transport-replace`, a second content, early media.
A device that changes networks in a call stays in it as long as its own ICE
checks reach us from the new address.

## Origin and licence

Copyright (c) 2026 Another Foundation MTÜ, Mozilla Public License 2.0
([LICENSE](LICENSE)). FreeSWITCH, which loads it, is under the MPL 1.1; none of
its files are here. `src/countries.h` is made from data of
[libphonenumber](https://github.com/google/libphonenumber), Copyright The
Libphonenumber Authors, under the Apache License 2.0
([LICENSE-countries](LICENSE-countries)).

It began in our another-sip-server (its commit 7809d64). Changed since, from
2026-12-25 on:

- every value of a peer's Jingle is checked before it becomes SDP
- a call belongs to one account and one of its devices
- who may call where, at once and for how long, is asked before anything is answered
- what is dialled is a whole number of its country, and costly ranges are known
- an accept that waits for its candidates is negotiated once; an error to a
  call's beginning or to our answer ends it at the operator too
- a call's end waits for the server to be back; a server that says nothing is left
- the gateway asks people to be a contact, so that callers ring
- the log is its own, with shortened numbers
- left out: login as a client, raw-udp, SDES, video

`git log -- components/sip/mod_jingle` has each change.
