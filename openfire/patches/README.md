# Patches of Openfire's core

Applied in order to the pinned commit (`OF_REF` in `../Dockerfile`), each with a test of its own that runs in the image's
build. They are temporary: each is a change for Openfire itself and goes when the pinned commit has it.
`make image SERVER=openfire PATCHES=0` builds the image without them, and `tests/openfire.sh` on that image marks what
each one changes.

| patch | what it makes the server do | why it is here | upstream (2026-12-24) | goes with |
|---|---|---|---|---|
| `01-pubsub-purge` | removes a node's items over its limit from that node alone, on PostgreSQL | bookmarks and other personal nodes of different accounts share item ids | no ticket found; main has the old statement | the first release that has it |
| `02-sender-check` | takes an external component's stanzas from the component's own addresses alone | the push daemon, MUX and the Telegram gateway each answer for their own name | no ticket found | the same |
| `03-certificate-reload` | keeps the connections there are when a certificate is renewed | a certificate is renewed while the server runs; without it `../entrypoint.sh` starts Openfire again for a new one | no ticket found | the same |
| `04-stream-feature-providers` | lets a plugin add an element to the stream features of clients (TCP, WebSocket, BOSH), not before TLS | the guests' proof of work and the invitations' `<register/>` are announced there | no ticket found | the same |
| `05-blocking-open-sessions` | applies an account's first block to its sessions that are open already | without it a session goes on getting everything from the blocked address until it is made anew | no ticket found | the same |
| `06-instant-room` | saves a room made with the default configuration (XEP-0045's instant room) when rooms are persistent by default | our clients make rooms so; without it such a room, with its owner, is gone after a restart | no ticket found | the same |
| `07-pubsub-empty-collection` | takes a node's configuration form back as the server gave it out, with no collection named | Dino opens its OMEMO device list so; it was refused, and nobody who was not a contact yet could be written to encrypted | no ticket found; main and 5.1.2 refuse it | the same |
| `08-open-new-rooms` | a setting that leaves a new room open to others before its owner has sent its settings (`room.lockUntilConfigured`, false in our image) | Dino never sends them: nobody else got into a room made there | no ticket found | the same |
| `09-offline-race` | delivers a message that comes at the very moment its receiver signs in, and deletes only the stored messages it has read | such a message came at the next login only | no ticket found; main has the old order | the same |
| `10-room-archiving-field` | names the archive in a room's form `muc#roomconfig_enablearchiving`, as Prosody does | Gajim turns "public logging" off and archiving on; it found only the first in the form, and its rooms kept no history | no ticket found | the same |
| `11-send-last-item` | knows XEP-0060's `pubsub#send_last_published_item` | a client that keeps its bookmarks by XEP-0402's own options could keep one, the second was refused | no ticket found | the same |
| `12-no-such-user` | answers a component's or another server's request to a name nobody has with an error (RFC 6121 8.5.1) | there was silence and an exception in the log: a gateway waited, and could not tell nobody from slow. An account's answers are as they were | no ticket found | the same |
| `13-member-affiliation` | knows XEP-0060's affiliation `member` and refuses one it does not know | it took both for `outcast`: what a person shared with one contact by a node's list, he alone could not read. Who was named before is an outcast in the database and stays one until named again | no ticket found | the same |
| `14-disabled-avatar` | takes the picture out of the vCard when its owner takes his avatar away | a published avatar is copied there, a withdrawn one stayed for all who look at the vCard | no ticket found | the same |
| `15-pubsub-id-length` | refuses an item or node whose name is longer than its column (100 characters; 600 for an item in our image, `../Setup.java`), and writes each item by itself when writing them together fails | one bookmark for a room with a long address was answered as kept, then lost, and took with it the other bookmarks written in the same seconds | no ticket found | the same |
| `16-room-field-lengths` | refuses a kept room whose name (50 characters before the `@`), title, description (255) or password (50) is too long for the database | it was made, worked, and was gone after a restart, its owner with it | no ticket found | the same |
| `17-private-carbons` | a message marked `<private/>`, or `<no-copy/>` to one device, is copied to no other device | the mark was taken out before it was looked for, so everybody's other devices had a copy. It stays in the message now, which may be routed twice | no ticket found | the same |
| `18-archive-feature` | a room without an archive does not name one | clients asked for a history that never came | no ticket found | the same |
| `19-publish-order` | carries out what one person asks of one node in the order it came; past 1,000 waiting, or a megabyte, a request is refused | of three writes of one item at once any could be the one that stayed, for good: seen in 26 rounds of 30 on the released image. Read marks and bookmarks live on it | no ticket found | the same |
| `20-loginlimit-exempt-hosts` | neither counts nor refuses sign-ins from the hosts named in `xmpp.auth.loginlimit.exemptHosts` | a part that asks about everybody's password from its one address, such as the mail server of `DELTAGRAM=1`; without it a stranger who guesses there shuts others out | no ticket; not looked for | the first release with a way to exempt an address |
| `21-closed-connection` | a message for a session whose connection has just closed has one keeper: stream management, or else the store | it had both, so it came twice: seen with 300 messages handed to a phone that dropped its line | upstream knows it for a queue that is full (OF-3434), not for the usual one | the same |
| `22-lost-connection` | a client whose line is reset keeps its session for the five minutes promised, as one whose line ends cleanly does | a reset was taken for an error of the stream and ended the session at once: a phone that changed networks while something came for it was out of its rooms. 0 of 5 resumes before | no ticket found | the same |
| `23-component-not-connected` | what is sent to a gateway that is not connected is answered at once, also in the moment its line breaks | in that moment it was dropped without a word (up to 28 ms measured); later the error took 1 to 2 seconds, since Openfire looked for another server of that name | no ticket found | the same |
| `24-voice-request` | a visitor of a moderated room asks for the word and a moderator gives it, by the form of XEP-0045 | he was told "bad request" and no moderator heard of him | no ticket found | the same |
| `25-pep-node-items` | lists the items of a personal node to who may read them | a node with items was answered as one that is not there | no ticket found | the same |

A request to an account's bare address, a ping for one, is answered with a result, to a stranger from another server too, and
one to a name nobody has with an error, so he can learn whether a name is taken. Before `12` he could as well, by an answer or none.
The other two servers tell him the same by a message without text: `service-unavailable` for nobody, silence for an account.

`90-sm-unacked-accessor.patch.proposed` is not applied (`../plugin/README.md`, push).
