# The Openfire plugin

What anotherim-server adds to Openfire, one plugin of several modules
(`im.another.openfire.server.*`), loaded as `plugins/anotherim.jar` on
Openfire main at the commit the image pins, or on the released 5.1.2 ("On a
server our image did not set up" below); it needs no patched Openfire.
MIT (`LICENSE`); nothing is bundled.

`M2=<a Maven repository with that Openfire's artifacts> ./build.sh [OUT]`
builds it and runs its unit tests in a container. A module that does not
start is logged, and the others run.

## push

Push notifications (XEP-0357) for every client, with what
[mod_apush](../../ejabberd/modules/mod_apush/README.md) decides for
another.im's apps: that README has the fields, the rules and the summary's
format. The official `pushnotification` plugin cannot run beside it, since
Openfire gives a namespace one handler: with it installed push stays off
and the log says so.

An enable with one of the fields only another.im's apps set is an apush
registration:

- a push for a new message, a call, a subscription request, a read
  elsewhere and a call's end, and for nothing else; muted chats, mentions-only
  rooms and quiet chats are the registration's own;
- the summary sealed to the device's key (`apush-v2`, byte for byte as the
  ejabberd and Prosody modules seal it). The App Server sees the kind of a
  push that is no message, a message's collapse tag, "New message" and the
  client's own `pushModule`, `secret` and `apushTag`: never who, where, what
  or how many;
- one push at once per chat and one more after 20 s with the count; none for
  the chat the user is in on another device, until its grace period ends;
- a device with no session, one held for resumption, and one that has not
  acknowledged a message for 5 s (a call 2 s) are pushed;
- a session with push is held a day for resumption, then its device is woken
  and has two minutes; after a push that told something it has Openfire's own
  time to come back. A silent wake, or a message that pushes nothing, does not
  shorten the day;
- while `push.<domain>` is not connected, the latest message of a chat waits
  up to two minutes, a call up to one;
- a desktop that merely stands in a room keeps nothing from the phone; one that
  is used there does, for the grace period.

A registration that also says `apushSealed` = 1 is woken for the encrypted
messages of its mentions-only rooms, as mod_apush does it (its README, "The
sealed wake"): whom they mention the server cannot read, the app decrypts and
rings if it is named. One whose sender says that somebody is mentioned wakes
it at once, others at once and then once per window. A device gets ten such
wakes and one more in six minutes, at another server's App Server five and one
in twelve; what is over that waits and is one wake. While `push.<domain>` is not
connected such a message waits up to an hour, and what waited goes a few at a
time once it is back. It takes apushd 0.6: an older one lets one wake in 15
seconds through and drops the rest.

Any other client's registration gets a push for each message its own session
did not take. For one with a body that is what Ignite Realtime's
pushnotification plugin sends by its defaults: a count of 1 and the words "New
Message", for an App Server that shows only what has a body; never the text or
the sender. For a call and anything else it says nothing. At
`push.<domain>` such a registration is refused.

A registration goes when the App Server refuses it for good (`forbidden`,
`item-not-found`, `not-acceptable`, `policy-violation`, never on `wait`),
when the same install enables a new token, after 30 days without an enable,
with the account, and when the account has more than 20 (the oldest).

Run in a server by `make test-openfire`: a message and a call pushed to a
session that is away, sealed, on PostgreSQL. The windows, the held session, the
read push and a dead registration ran against a stand-in App Server on the
embedded database, not in that suite.

### Properties

All `plugin.anotherim.push.*`, times in seconds, read as they are now.

| | default | |
|---|---|---|
| `grace` | 120 | the grace period; 0 off |
| `deferredMax` | 120 | a held message older than this is dropped |
| `window` | 20 | a chat's window; 0 off |
| `sealedWindow` | 60 | the sealed wake's window; 0 turns it off |
| `unackedMessage`, `unackedCall` | 5, 2 | wait for an acknowledgement; 0 off |
| `readPush` | true | read pushes |
| `hold` | 86400 | how long a session with push is held |
| `staleAfter` | 30 | days; 0 for ever |
| `maxRegistrations` | 20 | of one account |
| `collapseSecret` | made once | the collapse tags' key, encrypted |

`stream.management.requestFrequency` must be 1: Openfire asks for an
acknowledgement at every fifth stanza otherwise, and a healthy client that
answers only when asked would be pushed. The check for messages not
acknowledged is off while it is not, and the log says so at start.

### What differs from mod_apush

- One node only. Counts, windows and what is held are in memory; a restart
  starts them over.
- Openfire shows no plugin the stanzas a client has not acknowledged:
  `UnackedQueue` reads them by reflection, or through
  `getUnacknowledgedStanzas()` where Openfire has it
  (`../patches/90-sm-unacked-accessor.patch.proposed`, not applied). Where
  neither works the check is off, the log says so at start, and a frozen
  device is pushed once its connection ends.
- Openfire's own rooms write to those who sit in them alone, and Openfire ends
  the session of a phone that has fallen silent after `xmpp.client.idle` (six
  minutes; four in our image). The plugin remembers which rooms a device with
  one of another.im's registrations was in (the table `anotherim_seats`; on
  another database than PostgreSQL until a restart) and goes on pushing for them,
  by the registration's own rules, while the account has the room among its
  bookmarks (XEP-0402) with `autojoin`, and the room lets it in. So too for a
  phone whose session sleeps and that has not come into the room again. A ban
  counts at once, a bookmark taken away by the account's own client too, another
  change of it within a minute; after either the device has to come in once more.
  At most 1000 rooms a device; the log says when there are more. MUX tells its
  members' accounts itself, and this plugin reads its wrappers and other servers'.
- A room rings a phone that was never in it only while another device of the
  account stands there, and only if the room is among the bookmarks, with
  `autojoin` or not, or on one of the registration's lists. A room of Openfire's
  that is no bookmark falls silent for a phone when its session has ended and no
  other device stands in it.
- Silent still: a phone that connected and was frozen before it came into its
  rooms. Its connection looks alive until `xmpp.client.idle` ends it, and until
  then the rooms' messages ring nothing.
- Who the user is in a room elsewhere the plugin learns from what the room tells
  their session (status 110, and the occupant id beside it); where it has heard nothing, as
  after a restart, from the nick on the registration's lists.
- An old message a room sends at a join is known by the room's own delay, and in
  the minute after the account entered the room by any delay: some servers' rooms
  name the author there, or nobody. Later such a one is new: a client may date
  what was written offline.
- Stays different: a phone whose session sleeps and that has not come into its
  rooms again hears nothing of a room elsewhere, or of a MUX, while a desktop
  stands in it. That can last as long as the session is held, a day.
- Other clients' registrations hear of a room as they did: through a session
  that is in it.
- A client that says it is active again (XEP-0352) does not start the grace
  period by that: a plugin does not see it. A look each second finds the change
  from inactive to active, and that ends a sealed wake's window; an app that
  was started at the front and never said it was inactive is not noticed, its
  window ends by itself.
- Whether a room's message says anything to a device is decided before any
  database is asked; that an account blocks nobody is kept a minute.
- Several signed messages that waited for one session are one sealed wake, the
  first one's; ejabberd takes the newest one's.
- A read position (XEP-0490) or a marker is compared by the order the
  messages were pushed: Openfire's archive ids are UUIDs.
- A one-to-one message has its archive id in the summary only with the
  monitoring plugin and archiving on: it stamps the id and removes a forged one.
- A summary past the App Server's limit loses its name, nick and ids, as
  Prosody's does, before it is given up; a key of low order is refused.
- Added: a limit on each registration's pushes (60 at once, then one a
  second; calls 20, then one in 5 s), and an App Server under this server's
  domain must be `push.<domain>` or a connected component.

## On a server our image did not set up

One jar for Openfire main and the released 5.1.2, built against main for
Java 17. The plugin changes none of Openfire's settings. For push to work as
above:

1. Take the `pushnotification` plugin out if it is there: beside it push stays
   off.
2. Allow your App Server as an external component, `push.<domain>`, with a
   secret of its own (Server Settings, External Components). An App Server
   elsewhere needs nothing here.
3. `xmpp.component.idle` = -1. Openfire disconnects a component that says
   nothing for six minutes, and an App Server with nothing to push says
   nothing.
4. `stream.management.requestFrequency` = 1. Else a frozen phone is pushed only
   once its connection ends.
5. `route.all-resources` = true. Else a message reaches one of a person's
   sessions, not all.

What is not so is said at the start, a line in the log each, with the value
found and what does not work for it.

The other modules:

| module | Openfire main | 5.1.2, which has no SASL2, Bind 2 or FAST |
|---|---|---|
| tombstones, moderation | on (tombstones with PostgreSQL) | off (below): `plugin.anotherim.tombstones.on`, `plugin.anotherim.moderation.on` = true turn them on |
| quota | off until `quota.limit` is set: it deletes history | the same, and not tried there |
| bounds | on | off, not tried there: `plugin.anotherim.bounds.on` = true turns it on |
| register, captcha, guests, access | on | off: Openfire's own registration and anonymous logins stay as they are |

What is off is said in the log too. Run on a released 5.1.2 with its embedded
database (2026-12-24): a message and a call pushed to a phone that is away,
one held for resumption and one frozen; a plain registration at another App
Server gets its push. A room's message and a mention are not
shown there yet. Moderation was tried there and left no
tombstone in the archive, so leave it off; tombstones and quota, which need
PostgreSQL, were not tried.

The table `ofAnotherimPush` is made when the plugin is first loaded, on
PostgreSQL or the embedded database; `anotherim_tombstones` with two triggers
on `ofUser`, and `anotherim_archive_floor` (quota), by their modules, on
PostgreSQL.

## tombstones, register, guests, access

The accounts, as the ejabberd modules of these names have them. Properties
are `plugin.anotherim.*`. The tables (`anotherim_tombstones`,
`anotherim_invites`, `anotherim_clients`, `anotherim_captcha_rooms`) and two triggers on `ofUser` are
made at the start. On another database than PostgreSQL (Openfire's embedded
one) the plugin loads, and what needs them is off, with one line each in the
log: tombstones, register (Openfire's own handler stays), captcha and access. The
guests' module needs none.

Take the embedded database for a trial and no more. A released Openfire keeps
100 KB of waiting messages a person (`xmpp.offline.quota`) and returns what is
over it to its sender: of 1,520 messages written while their receiver signed
in 719 were in the archive alone, and none with the limit at 10 MB
(2026-12-25).

- **tombstones**: a deleted account's name is refused on every path. The
  administrator lists them with `openfirectl tombstones` and frees one with
  `openfirectl free NAME` (elsewhere: `SELECT`, `DELETE ... WHERE username =
  '...'` on `anotherim_tombstones`). A deleted account's sessions end for good. The triggers
  stay when the plugin goes.
- **register**: in place of Openfire's handler for `jabber:iq:register`: the
  proof of work (ejabberd's `captcha_pow` form, its first line the link to
  the web page, below), one account per address in
  `register.timeout`, invitations (XEP-0401, XEP-0445, XEP-0379) without the
  proof. No client registers a reserved name (`admin`, `support`,
  `postmaster` and the like: `src/main/resources/reserved-names`), by an
  invitation neither; the administrator may. A session opened with a FAST token may not change the password; nor
  may a resumed one, if the account has tokens. Only an administrator makes
  accounts for others.
- **guests**: with `xmpp.auth.anonymous` on, a guest writes to itself, to
  `guests.services` and, a few requests, to the domain. Openfire has no
  fence of its own: when the plugin is unloaded or replaced while the server
  runs it ends the guests' sessions and sets `xmpp.auth.anonymous` to false.
  Leave that property false yourself and set `guests.on`: the module turns
  anonymous logins on once its fence is up and off when it stops, also when
  the server is shut down, so a plugin that does not load at the next start
  leaves them off. A server that was killed has had no time for that: set the
  property to false before a start without the plugin. Our image writes it
  false before every start.
- **access**: XEP-0494 for one's own account: sessions, FAST tokens and push
  registrations of each client, and ending them. Announced to the account's
  own sessions alone.

| property | default | |
|---|---|---|
| `register.pow` | 6 | hex digits; 0 none, for the rooms too |
| `register.timeout` | 600 | seconds, or `infinity` |
| `register.reserved` | the list of 119 | names divided by spaces, in place of the whole list |
| `captcha.url` | | the web page's address without the challenge's id, when it is not `https://<domain>:<port>/captcha` |
| `invites.users` | true | whether accounts may invite accounts |
| `invites.max`, `invites.expire` | 10, 432000 | accounts by one account's invitations; seconds |
| `guests.on` | false | turn anonymous logins on once the fence is up |
| `guests.services` | | the rooms' domains |
| `guests.pow` | auto | hex digits; `auto`: the registration's |
| `guests.max-logins`, `guests.window` | 20, 60 | an address's logins in so many seconds |
| `guests.max-sessions` | 1000 | at once |
| `access.keep-days` | 30 | how long a client is remembered |

On an Openfire without `../patches/04-stream-feature-providers.patch` guests
are asked no proof of work and clients are not told that invitations are
taken; the log says so at the start.

## captcha

What ejabberd does with `captcha_pow` outside the registration's own form, with
its words, its page and its script. `tests/captcha.sh` runs the same steps on
both.

- **The web page** `/captcha/<id>`, on Openfire's port for web clients
  (`httpbind.port.secure`; 5443 in our image), for clients that cannot solve a
  proof of work. The browser finds the answer, to be pasted into the client's
  form; a room's can be sent from the page. It loads nothing from anywhere. It
  is there while that port is; without it the forms name no page. Behind a
  proxy of your own set `captcha.url`.
- **Rooms**: the owner's form has `captcha_protected`. The join of somebody
  without an affiliation is held, and a message with the challenge goes to them
  (XEP-0158). Solved, the join goes on; wrong, or after 120 seconds, it is
  refused `not-authorized`. A second join takes the first one's place. The pass
  lasts an hour, counted anew when they leave, and ends with a moderator's kick.
- It uses the rooms' `MUCEventDelegate`. A service that has one of another
  plugin's keeps it, and its rooms cannot be behind a CAPTCHA; the log says so.
- When the plugin is unloaded such rooms let everybody in.

At most 100 challenges of one address (a registration's, a guest's), one
account or one other server are open, and 5000 of each kind: a new one pushes
the oldest out, nobody is refused. Passes: 10,000. All in memory: after a
restart people are asked again.

What differs from ejabberd: only the address that was asked may answer in the
client; the page of a registration takes no answer; the page is in English
alone; no `captcha_whitelist` (make them members); a join of more than 4096
characters is refused.

## quota

An account's own limits (`openfirectl quota-get`, `quota-set`, `quota-reset`,
`quota-list`) come before the properties below, for messages and for uploads;
they are in the table `anotherim_account_limit`. One for messages holds within
some seconds, one for uploads at the next file.

**Messages.** One storage quota per account, as
[mod_account_quota](../../ejabberd/modules/mod_account_quota/README.md) has it:
personal nodes (private storage is one of them), the vCard, the offline messages
and the archive, in bytes of XML; not uploads. PostgreSQL only.

- Every `quota.interval` an account past `quota.limit` loses its oldest
  archived messages, no more than it takes. Nothing else is ever deleted.
- A publish of a session to its own personal node that would take the nodes and
  the vCard past the limit is refused `resource-constraint` (type `wait`); one
  that does not grow them passes.
- `openfirectl quota USER` says what is kept, `openfirectl quota-cleanup [USER]`
  does at once what the timer does.

What differs: Openfire keeps one row for a message between two accounts of this
server. It goes when both have let it go; until then the one past its quota
still sees it, and it is counted for the other. A publish by a component as the
user (XEP-0356) is counted and not checked. Openfire answers a publish before it
stores it: the next one, sent within the same moment, may pass the limit.

| property | default | |
|---|---|---|
| `quota.limit` | none | bytes; 0 none. Our image sets 134217728 where there is no value |
| `quota.uploads` | none | bytes; 0: no uploads. Our image sets 1073741824 |
| `quota.uploads.delete` | false | true: people delete files they uploaded. Our image sets it |
| `quota.interval` | 3600 | seconds; 0 by `openfirectl` alone |

**Uploads.** The official HTTP File Upload plugin's files, bounded: a slot for a
file past the account's limit is refused `resource-constraint` (type `wait`)
with a text, before that plugin has the request; no file is deleted. That
plugin does not know whose a file is, so each slot it gives is written down
(`anotherim_upload`); files from before count for nobody. A slot counts while
it can be used (five minutes) and while its file is being written. Gateways'
files are written down and have no limit. Who uploaded a file may delete it by
its URL, from any client, as proposed for XEP-0363 (xsf/xeps 1584, open), where
`quota.uploads.delete` is on: only files written down here. It needs PostgreSQL and
`plugin.httpfileupload.fileRepo`. On the released 5.1.2 the module `uploads` is
off until `plugin.anotherim.uploads.on` is `true`: not tried there.

## bounds

A limit on the size and structure of a message, as
[mod_message_bounds](../../ejabberd/modules/mod_message_bounds/src/mod_message_bounds.erl) has it: one from a client,
another server or an external component that is past a bound is refused to its sender with `policy-violation`, before the
archive, the offline store, carbons, push and the rooms. Another server and a component have a margin (4096 bytes, 64
elements, 8 levels). A presence is held to the same and dropped; a client is told of its own. An iq that publishes to a
node, and the pubsub event it becomes, is held to the depth and to twice the elements, any other iq to the depth alone. The size of MUC/Sub's event and of a carbon is that of the message inside, and what an archive elsewhere sends to
who asked it is held to the depth alone and marked not to be kept.

The connection stays, unless Openfire's own `xmpp.parser.buffer.size` (1 MiB) is reached, which is for every stanza. A
message that Openfire routes again, since its receiver did not acknowledge it, is looked at again with the delay Openfire
adds: one within some 150 bytes of the limit may be refused then.

| property | default | |
|---|---|---|
| `bounds.size` | 262144 | bytes of the message as XML; 0 none |
| `bounds.elements` | 4096 | elements, the `<message/>` too, and as many attributes; 0 none |
| `bounds.depth` | 64 | levels; 0 none |

On 5.1.2 it is off and was not tried; `bounds.on` = true turns it on.

## moderation

A room's moderator retracts another's message (XEP-0425, `urn:xmpp:message-moderate:1`, with XEP-0424's retraction).
Neither Openfire nor a plugin of Ignite Realtime's has it; without this module clients offer no such thing here.

- Only an occupant who is a moderator at that moment, from the client that is in the room, and in that room alone;
  everyone else, and a room that does not exist, gets `forbidden`.
- The room is told by a message of its own, with the moderator's nick, occupant id and the reason (up to 1000
  characters).
- What the message said goes from the history newcomers are shown at once, and from Openfire's room log and the
  Monitoring plugin's archive soon after: a tombstone takes its place, with its id, author and time. A message not
  written yet is looked for again after 3 and 15 seconds.
- A client that was away finds the notice in the archive only where the Monitoring plugin keeps messages without a
  body (`../monitoring-patches/02-bodiless.patch`). Without it, it sees the tombstone where it reads the archive again.
- At most 200 messages wait for their tombstone, 20 of one room; beyond that the request gets `resource-constraint`.
  What waits when the server stops keeps its text in the archive.
- The text index of the Monitoring plugin, when it is on, finds the message by its old words until it is rebuilt.

Differences from the other image's ejabberd: it deletes the message from the archive and archives no notice; owners and
admins moderate there without being in the room; it knows the older `urn:xmpp:message-moderate:0` too. No properties.
`make test-openfire` takes one message back and reads the archive after it.
