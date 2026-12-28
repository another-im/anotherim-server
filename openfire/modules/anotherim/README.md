# The Openfire plugin

What anotherim-server adds to Openfire, one plugin of several modules
(`im.another.openfire.server.*`), loaded as `plugins/anotherim.jar` on
Openfire main at the commit the image pins, on PostgreSQL; it needs no patched
Openfire.
MPL 2.0 (`LICENSE`); nothing is bundled.

`M2=<a Maven repository with that Openfire's artifacts> build.sh [OUT]`
builds it and runs its unit tests in a container. A module that does not
start is logged, and the others run.

## push

Push notifications (XEP-0357) for every client, with what
[mod_apush](../../../ejabberd/modules/mod_apush/README.md) decides for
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
  `UnackedQueue` reads them by reflection. Where that does not work the check is off, the log says so at start, and a frozen
  device is pushed once its connection ends.
- Openfire's own rooms write to those who sit in them alone, and Openfire ends
  the session of a phone that has fallen silent after `xmpp.client.idle` (six
  minutes; four in our image). From then on it is rung for the rooms the account
  follows (`mucsub`, below), as our apps do. MUX tells its members' accounts
  itself, and this plugin reads its wrappers and other servers'.
- While another device of the account stands in a room, a phone is rung for it if
  the room is among the bookmarks, with `autojoin` or not, or on one of the
  registration's lists: a phone with no session, and in a room of this server's
  also one whose session sleeps and that has not come into it again.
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
- A summary past the App Server's limit loses its claimed name, name, nick and ids, as
  Prosody's does, before it is given up; a key of low order is refused.
- Added: a limit on each registration's pushes (60 at once, then one a
  second; calls 20, then one in 5 s), and an App Server under this server's
  domain must be `push.<domain>` or a connected component.

## What push needs of Openfire's settings

Our image sets them (`openfire/openfire.properties`). What is not so is said at the
start, a line in the log each, with the value found.

- The `pushnotification` plugin is not there: beside it push stays off.
- `xmpp.component.idle` = -1. Openfire disconnects a component that says
  nothing for six minutes, and an App Server with nothing to push says nothing.
- `stream.management.requestFrequency` = 1. Else a frozen phone is pushed only
  once its connection ends.
- `route.all-resources` = true. Else a message reaches one of a person's
  sessions, not all.

## tombstones, register, guests, access

The accounts, as the ejabberd modules of these names have them. Properties
are `plugin.anotherim.*`. The tables (`anotherim_tombstones`,
`anotherim_invites`, `anotherim_clients`, `anotherim_captcha_rooms`) and two
triggers on `ofUser` are made at the start. On another database than PostgreSQL
what needs them is off, with one line each in the log.

- **tombstones**: a deleted account's name is refused on every path. The
  administrator lists them with `openfirectl tombstones` and frees one with
  `openfirectl free NAME`. A deleted account's sessions end for good. What it left goes
  some seconds later, or after the next start when the plugin did not run at the
  deletion: personal nodes with private storage, places in others' nodes, block lists,
  messages that waited, contacts, vCard, password hashes, pushes, rooms it followed and
  the archived messages nobody else can see. Its files stay its own, for the operator
  alone, until the name is freed; then they are nobody's. `cleared_at` in
  `anotherim_tombstones` says when; `free` refuses before. A message of two people is one row of the archive: it
  stays while the other can see it, and whoever has a freed name sees nothing from before
  it was freed (`anotherim_archive_start`; Monitoring's patch 10). Rights in rooms, groups
  and the administration Openfire takes away itself; where they stay, after a deletion by
  SQL, `free` names them and wants a `yes`. With accounts that are not in Openfire's own
  database (LDAP) nothing is cleared and `free` refuses. The triggers stay when the plugin goes.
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
- **access**, too: a changed password ends the account's other sessions, held ones too, with their tokens and push
  registrations; the one that changed it stays. An administrator's change ends all.
- **access**: XEP-0494 for one's own account: sessions, FAST tokens and push
  registrations of each client, and ending them. Announced to the account's
  own sessions alone.

| property | default | |
|---|---|---|
| `register.by` | as Openfire's `register.inband` says: `invite captcha`, or `closed` | `open`, `closed`, or one or more of `invite`, `captcha`, `lan`. |
| `register.lan`, `register.not-lan`, `register.own-networks` | | networks for `lan`; those that are not it all the same; those of the machine itself behind a NAT, without which nobody counts |
| `register.password` | as Openfire's own `register.password` says | whether people may change their password |
| `register.pow` | 6 | hex digits; 0 none, for the rooms too, and `captcha` is then no way in |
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

On an Openfire without `../../patches/openfire/04-stream-feature-providers.patch` guests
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

## mucsub

ejabberd's [MUC/Sub](https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/)
(`urn:xmpp:mucsub:0`) for Openfire's own rooms, by the same rules as
[mod_muc_sub](../../../prosody/modules/mod_muc_sub/mod_muc_sub.lua) for Prosody's:
an account subscribes to a room and gets its lines, wrapped, at its bare address
while none of its devices is in it.

- The node of messages alone. Nobody subscribes another; there is no
  `allow_subscription`. The room's list is for its moderators.
- Who may not enter may not follow, and that is asked at every line: a ban, a
  members-only room, a new password for who is no member, a moderator's kick end
  it. Behind a proof of work one has to come in first. Accounts of other servers
  may follow.
- A follower's line is taken without a join, under the nick followed with and the
  role the room would give, or the least their other devices have there. In the
  archive its stanza is as any occupant's; Openfire's own column `sender` names the room.
- No two follow under one nick, nor under that of somebody else in the room. A room
  restricted to registered nicks takes a member under theirs alone.
- Who has read or received what is not sent. A room's lines go out by one of four
  threads, in their order; past 5000 lines that wait on one, and past ten seconds at
  a stop, they are passed over, with how many in the log.
- What the archive keeps for a follower with nothing online is not in Openfire's
  offline store too (1 MiB an account): the wrapper bears XEP-0013's `<offline/>`.
- An account of another server that has refused every line for a week follows no more.
- At most 1000 followers without an affiliation a room, 100 of them of one other
  server, and 1000 rooms an account.
- The table `anotherim_followers`; without PostgreSQL the module is off and the
  feature is not announced. The copy in a follower's own archive needs our
  patched Monitoring plugin (`06-store-hint`).
- After an update from 202612.2 each room a closed phone was rung for (the table
  `anotherim_seats`) and that is still bookmarked with `autojoin` is followed, once;
  then the table goes. What could not be read is tried again at the next start.

## quota

An account's own limits (`openfirectl quota-get`, `quota-set`, `quota-reset`,
`quota-list`) come before the properties below, for messages and for uploads;
they are in the table `anotherim_account_limit`. One for messages holds within
some seconds, one for uploads at the next file.

**Messages.** One storage quota per account, as
[mod_account_quota](../../../ejabberd/modules/mod_account_quota/README.md) has it:
personal nodes (private storage is one of them), the vCard, the offline messages
and the archive, in bytes of XML; not uploads. PostgreSQL only.

- Every `quota.interval` an account past `quota.limit` loses its oldest
  archived messages, no more than it takes. Nothing else is ever deleted.
- At 80 and at 95 per cent of its limit the same run tells the account's person by
  a chat message from the server's own address, once, and again only after the use was
  five points below the mark (the table `anotherim_quota_told`). The archive does not
  take it: it comes to the devices that are there, or else to the next one that signs in.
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
`plugin.httpfileupload.fileRepo`.

With other programs that keep files of the accounts (Nextcloud) the limit is one for
all: they tell each other what each has in `/board`, as
[mod_account_quota_board](../../../ejabberd/modules/mod_account_quota/src/mod_account_quota_board.erl)
says. Without that directory there is nothing of it.

## bounds

A limit on the size and structure of a message, as
[mod_message_bounds](../../../ejabberd/modules/mod_message_bounds/src/mod_message_bounds.erl) has it: one from a client,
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
  body (`../../patches/monitoring/02-bodiless.patch`). Without it, it sees the tombstone where it reads the archive again.
- At most 200 messages wait for their tombstone, 20 of one room; beyond that the request gets `resource-constraint`.
  What waits when the server stops keeps its text in the archive.
- The text index of the Monitoring plugin, when it is on, finds the message by its old words until it is rebuilt.

Differences from the other image's ejabberd: it deletes the message from the archive and archives no notice; owners and
admins moderate there without being in the room; it knows the older `urn:xmpp:message-moderate:0` too. No properties.
`make test-openfire` takes one message back and reads the archive after it.
