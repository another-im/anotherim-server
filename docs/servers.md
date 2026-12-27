# ejabberd, Prosody, Openfire

`SERVER` at `make env` chooses one of three. It is fixed once the deployment
has started, and accounts can be moved to ejabberd alone ([migrate.md](migrate.md)). All three
use the same commands, the same state directory and the same parts.

| take | when |
|---|---|
| **ejabberd** (default) | you want open registration, several domains, a cluster, or many users |
| **Prosody** | you want a small server. PostgreSQL queries hold up its one process, so think of some hundreds of users |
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
| SASL2, Bind 2, FAST tokens | yes | community modules | yes |
| password change from a session on a device's token | refused | refused, our module | refused, our plugin |
| registration closed, open, by invitation, behind a proof of work or from your own network ([accounts.md](accounts.md#who-may-register)); a web page for clients that cannot solve the proof | yes, with our module | our module | our plugin |
| invitations, an `xmpp:` link without a web page | any account, ten each | any account, ten each | our plugin: any account, ten each |
| a deleted name never registered again | our module | yes, and our module until its next release | our plugin |
| one sign-on: accounts made and shut by the company's provider ([sso.md](sso.md)) | yes | yes | yes |
| the user sees and ends their devices' access (XEP-0494) | our module | community module, an older namespace | our plugin |
| a limit on an account's messages, the oldest go first, and on its files, a new one past it is refused; for everybody or for one account | our module | our module | our plugin; a message between two local accounts stays until both let it go; files from before the quota count for nobody |
| reserved names | yes | community module, look-alikes too | our plugin |
| **Messages** | | | |
| archive, offline messages, carbons, blocking | yes | yes | yes; the archive by the Monitoring plugin, patched |
| bookmarks | yes | yes | yes, with our patch |
| resuming a session (XEP-0198) for five minutes; 24 hours with push | yes | yes | yes, held by our plugin |
| rooms with an archive | yes | yes | yes |
| moderation in rooms (XEP-0425) | yes | community module | our plugin |
| rooms behind a CAPTCHA, a proof of work ([rooms.md](rooms.md)) | yes, with patches | our module | our plugin |
| **Push** | | | |
| any client (XEP-0357) | yes | yes | our plugin, unit tests only |
| our apps: who wrote, sealed; mutes; calls ring and stop; a wake for encrypted rooms | our module | our module | our plugin |
| **Parts** | | | |
| Telegram | yes | yes | yes; with tackygram 0.6, which an older deployment keeps, groups come as invitations |
| Delta Chat and mail ([deltagram.md](deltagram.md)), a pre-release | yes | yes | yes |
| MUX as the rooms (`WITH_MUX=yes`), with voice | yes | yes | yes |
| MUX's guests from a link, with `ENABLE_GUESTS=yes` | our module | our module | our plugin |
| Nextcloud, experimental | yes | yes | yes |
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

- The proof of work: an administrator's invitations always stand for it; an
  IPv6 client counts by its /64, on ejabberd by its single address; a room has
  no list of addresses that are not asked (make them members).
- A silent client is asked after four minutes and gone after eight; on ejabberd
  after two and three. Prosody does not notice a silent client without stream
  management.
- Other servers need a valid certificate. ejabberd also takes dialback.
- There is no web administration and no API, only `prosodyctl`.
- **Rooms and push.** Our apps follow Prosody's own rooms as they do ejabberd's
  and are rung with the app closed ([rooms.md](rooms.md#following-a-room)). Only
  a room's moderators see who follows it.
- **Pushes while apushd is away**, or not up yet after a start, are held on all
  three servers: the latest message of each chat for two minutes, a call for
  one. On Openfire this is seen in its unit tests alone.

## What else differs on Openfire

- Our apps follow its own rooms as they do ejabberd's and are rung with the app
  closed ([rooms.md](rooms.md#following-a-room)). Only a room's moderators see who
  follows it.
- While apushd is away the latest message of each chat is held for two
  minutes, a call for one (seen in unit tests alone).
- Leave the guests' proof of work on. With `GUESTS_DIFFICULTY=0`
  guests of apps on libtacky 1.5.0-rc1 or older cannot log in.
- Give the uploads a disk of their own ([uploads.md](uploads.md)).
