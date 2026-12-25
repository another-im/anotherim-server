# ejabberd, Prosody, Openfire

`SERVER` at `make env` chooses one of three. It is fixed once the deployment
has started, and no release moves accounts from one to another yet. All three
use the same commands, the same state directory and the same parts.

| take | when |
|---|---|
| **ejabberd** (default) | you want open registration, several domains, a cluster, or many users |
| **Prosody** | you want a small server, where people come by invitation unless you open it. PostgreSQL queries hold up its one process, so think of some hundreds of users |
| **Openfire** | you already know Openfire. It is built from its main branch, not from a release |

How each is made and run: [ejabberd.md](ejabberd.md),
[prosody.md](prosody.md), [openfire.md](openfire.md).

## What each has

"our" is a module or plugin of this repository. Where a cell says no, it says
what people have instead.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| **Accounts** | | | |
| password login, over TLS alone | SCRAM-SHA-1, -256, -512 | SCRAM-SHA-256; PLAIN | SCRAM-SHA-1, -256, -512 |
| SASL2, Bind 2, FAST tokens | yes | community modules | yes; the released 5.1.2 has none |
| password change from a session on a device's token | refused | refused, our module | refused, our plugin |
| open registration behind a proof of work | yes | our module, with `OPEN_REGISTRATION=1`; else by invitation only | our plugin |
| invitations, an `xmpp:` link without a web page | any account, ten each | the admins; any account with `USER_INVITES=1`, without a limit on them | our plugin: any account, ten each |
| a deleted name never registered again | our module | yes, and our module until its next release | our plugin |
| the user sees and ends their devices' access (XEP-0494) | our module | community module, an older namespace | our plugin |
| 128 MiB of messages an account, the oldest go first; 1 GiB of files, a new one past it is refused; both settable for one account | our module | our module | our plugin; a message between two local accounts stays until both let it go; files from before the quota count for nobody |
| reserved names | yes | community module, look-alikes too | our plugin |
| **Messages** | | | |
| archive, offline messages, carbons, blocking | yes | yes | yes; the archive by the Monitoring plugin, patched |
| bookmarks | yes | yes | yes, with our patch |
| resuming a session (XEP-0198) for five minutes; 24 hours with push | yes | yes | yes, held by our plugin |
| rooms with an archive | yes | yes | yes |
| moderation in rooms (XEP-0425) | yes | community module | our plugin |
| rooms behind a CAPTCHA (a proof of work) | yes, with patches | our module | no |
| one-time keys for Megolm channels | our module | no: the device's fallback key | no: the fallback key |
| **Push** | | | |
| any client (XEP-0357) | yes | yes | our plugin, unit tests only |
| our apps: who wrote, sealed; mutes; calls ring and stop; a wake for encrypted rooms | our module | our module | our plugin |
| other servers' accounts (`PUSH_SERVICE=apushd-public`) | yes | yes | not tested |
| **Parts** | | | |
| Telegram | yes | yes | yes; with tackygram 0.6, which an older deployment keeps, groups come as invitations |
| MUX with voice | yes | yes | yes |
| MUX's guests from a link | our module | our module | our plugin; a guest inside a MUX room is not tested |
| **Files and calls** | | | |
| uploads | 100 MiB a file | 100 MiB a file | 100 MiB a file |
| SOCKS5 proxy for transfers between clients | yes | yes, and our module that sends the last block | no: uploads |
| STUN and TURN with credentials for calls | built in | eturnal beside it | eturnal beside it |
| **Running it** | | | |
| Let's Encrypt | built in | lego beside it | lego beside it, not tested |
| a renewed certificate of your own | after `ejabberdctl reload_config` | by itself, within a minute | by itself, no client dropped |
| federation | on, off, a list | on, off | on |
| more domains | yes | no | no |
| a cluster | yes | no | no |

The standards behind it, beside RFC 6120 and 6121: XEP-0045 rooms, XEP-0060 and
0163 publishing, XEP-0065 file proxy, XEP-0077, 0158, 0401 and 0445
registration, XEP-0191 blocking, XEP-0198 and 0199 sessions, XEP-0215 TURN
credentials, XEP-0357 push, XEP-0363 uploads, XEP-0388, 0484 and 0474 login,
XEP-0402 bookmarks, XEP-0425 moderation, XEP-0449 stickers, XEP-0494 devices.

## What else differs on Prosody

- While registration is by invitation only, every attempt to register counts
  against the address's turn, with or without an invitation. Where all clients
  come from one address (rootless Podman), a stranger who tries every ten
  minutes keeps every invited person out. (Read in the code, not run.) With
  `OPEN_REGISTRATION=1` only an account made counts, as on ejabberd.
- The proof of work: an administrator's invitations always stand for it; an
  IPv6 client counts by its /64, on ejabberd by its single address; a room has
  no list of addresses that are not asked (make them members).
- A silent client is asked after four minutes and gone after eight; on ejabberd
  after two and three. Prosody does not notice a silent client without stream
  management.
- Other servers need a valid certificate. ejabberd also takes dialback.
- There is no web administration and no API, only `prosodyctl`.
- **Rooms and push.** Prosody's own rooms write to those who sit in them. A
  phone whose session has ended (five minutes after its first notice, or at a
  restart) is not rung for a room until its app is opened again, unless another
  device of the person is in the room. Nothing is lost: the archive has it. For
  rooms that ring, take MUX: `ROOMS=mux`, or `MUX=1` beside.
- **Pushes while apushd is away**, or not up yet after a start, are held on all
  three servers: the latest message of each chat for two minutes, a call for
  one. On Openfire this is seen in its unit tests alone.

## What else differs on Openfire

- Its own rooms ring a phone whose app is closed for the rooms the person has
  bookmarked to be entered by itself, as our apps and others do.
- While apushd is away the latest message of each chat is held for two
  minutes, a call for one (seen in unit tests alone).
- Leave the guests' proof of work on. With `ANONYMOUS_POW=0` or
  `POW_DIFFICULTY=0` guests of apps on libtacky 1.5.0-rc1 or older cannot log
  in.
- Give the uploads a disk of their own ([uploads.md](uploads.md)).
