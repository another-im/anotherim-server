# Changelog

A release is a tag `YYYY.N`, N from 1 to 99, from 2027.1 on. Before it they were `YYYY.MM-N`, 2026.12-3 to 2026.12-10,
and before those 202612.1 and 202612.2, though a sort by name puts those two after them. A release's image is
`dev.another.im/another-im/anotherim-server:<that tag>`; `:latest` is the newest one's. The images of the
releases before 2026.12-5 are gone; the tags 2026.12-3 and 2026.12-4 are there for the source. Those before them have no tag
any more, their commits are here. They were: 202612.1 and 202612.2, the
date tags 20261225.0 and 20261225.1, older than 202612.1 though their number is larger; 0.1.0 and 0.1.1, and before those the date
tags v2026.10.26 and v2026.11.07.

**A deployment from before 202612.1 (0.1.x, 20261225.0, 20261225.1) goes to 202612.1 first**, the commit `e51ab2411681`, by its own pages; a
newer release refuses it and leaves it as it is. A 0.1.x one that does nothing goes on working with the image it has.
One of v2026.10.26 or v2026.11.07 does **not** go to 202612.1, which would start with no accounts: [ask first](docs/update-backup.md#coming-from-before-2026121).

## 2027.1 — 2027-01-02

A deployment keeps the images it has until you name the new ones; `make env` prints the commands.

### Changed

- a release is named `YYYY.N` from now on: 2027.1, 2027.2, and so on
- the parts are releases, no longer pre-releases; all of them stand on our library 1.5
- MUX is 0.4 ([its list](https://dev.another.im/another-im/mux/src/tag/v0.4/CHANGELOG.md)): an encrypted message without a text is a
  message also when a read marker, a typing state, a reaction or a retraction goes with it: `make env ... MUX_IMAGE=dev.another.im/another-im/mux:0.4`
- the Telegram gateway is tackygram 0.7: `make env ... TACKYGRAM_IMAGE=dev.another.im/another-im/tackygram:0.7`
- the Telegram gateway may read and raise the options of a user's bookmarks node, that node alone (`pubsub#owner`), on
  ejabberd, Prosody and Openfire. Where another app made the node keep too few items, the groups come as bookmarks again,
  not as invitations. The `make env` above gives it; on Openfire it is given to tackygram 0.7 and later
- mail and Delta Chat: deltagram 0.1 ([its list](https://dev.another.im/another-im/deltagram/src/tag/v0.1/CHANGELOG.md)). The three images go together:
  `make env ... DELTAGRAM_IMAGE=dev.another.im/another-im/deltagram:0.1 MAILHOST_IMAGE=dev.another.im/another-im/deltagram-mail:0.1`,
  and with web mail `WEBMAIL_IMAGE=dev.another.im/another-im/deltagram-webmail:0.1`
- the Matrix gateway is matrigram 0.1: `make env ... MATRIGRAM_IMAGE=dev.another.im/another-im/matrigram:0.1`
- apushd is 0.6: `make env ... APUSHD_IMAGE=dev.another.im/another-im/apushd:0.6`
- the web client is 1.5.0 ([its list](https://dev.another.im/another-im/anotherim-js/src/tag/v1.5.0/CHANGELOG.md)). People should update every device they
  have: `make env ... WEB_IMAGE=dev.another.im/another-im/anotherim-js-web:1.5.0`
- Openfire: PEP and pubsub items are written at once; a crash no longer loses the last two minutes
- Openfire: update

## 2026.12-10 — 2026-12-30

A deployment keeps the images it has until you name the new ones; `make env` prints the commands.

### New

- `WITH_MATRIX=yes`: a Matrix gateway, matrigram 0.1-rc9. Chats, rooms, files and calls of two with people on Matrix servers,
  unencrypted between the two sides. Off by default; in a cluster too; needs tcp 8448 ([docs/matrix.md](docs/matrix.md))

### Changed

- the parts that stand on our library take its number, 1.5-rc9: MUX, tackygram, matrigram and deltagram
- MUX is 0.4-rc9 ([its list](https://dev.another.im/another-im/mux/src/tag/v0.4-rc9/CHANGELOG.md)): at a stop, whichever way it comes, everybody in the rooms is told,
  and the apps join again. The store and the settings stay as they are: `make env ... MUX_IMAGE=dev.another.im/another-im/mux:0.4-rc9`
- the Telegram gateway is tackygram 0.7-rc9 ([its list](https://dev.another.im/another-im/tackygram/releases/tag/v0.7-rc9)): the list of a person's groups comes in
  clients that know MUX's channels too, and at a stop everybody in the groups is told:
  `make env ... TACKYGRAM_IMAGE=dev.another.im/another-im/tackygram:0.7-rc9`
- mail and Delta Chat: deltagram 0.1-rc9 ([its list](https://dev.another.im/another-im/deltagram/src/tag/v0.1-rc9/CHANGELOG.md)): at a stop everybody in the rooms is
  told, and the apps join again. The three images go together:
  `make env ... DELTAGRAM_IMAGE=dev.another.im/another-im/deltagram:0.1-rc9 MAILHOST_IMAGE=dev.another.im/another-im/deltagram-mail:0.1-rc9`,
  and with web mail `WEBMAIL_IMAGE=dev.another.im/another-im/deltagram-webmail:0.1-rc9`
- the web client is 1.5.0-rc9 ([its list](https://dev.another.im/another-im/anotherim-js/src/tag/v1.5.0-rc9/CHANGELOG.md)). People should update every device they
  have: `make env ... WEB_IMAGE=dev.another.im/another-im/anotherim-js-web:1.5.0-rc9`

### Fixed

- Openfire: at a stop, a message over BOSH is not told as arrived when it was not taken in
- Openfire: a client that signed in with the resource of a session still there, as one back after a lost connection, sometimes got no
  answer to anything until it signed in again
- Openfire: when a client signs in with the resource of a session still there, the old one leaves its rooms, and no longer shows the
  new one offline to contacts

## 2026.12-9 — 2026-12-29

A deployment keeps the images it has until you name the new ones; `make env` prints the commands.

### Changed

- MUX is 0.4-rc6 ([its list](https://dev.another.im/another-im/mux/src/tag/v0.4-rc6/CHANGELOG.md)): it answers a version query. From 0.4-rc5
  there is nothing to do, and that one can be put back: `make env ... MUX_IMAGE=dev.another.im/another-im/mux:0.4-rc6`
- the Telegram gateway is tackygram 0.7-rc5 ([its list](https://dev.another.im/another-im/tackygram/releases/tag/v0.7-rc5)): it answers a version
  query, and no setting changes: `make env ... TACKYGRAM_IMAGE=dev.another.im/another-im/tackygram:0.7-rc5`
- the web client is 1.5.0-beta4 ([its list](https://dev.another.im/another-im/anotherim-js/src/tag/v1.5.0-beta4/CHANGELOG.md)): apps in chats (webxdc) are off
  until a person switches them on: `make env ... WEB_IMAGE=dev.another.im/another-im/anotherim-js-web:1.5.0-beta4`
- push: apushd is 0.6-rc4, which answers a version query: `make env ... APUSHD_IMAGE=dev.another.im/another-im/apushd:0.6-rc4`
- Openfire: push is a plugin of its own now, [devicepush](openfire/modules/devicepush/README.md). It installs by itself on a released
  Openfire 5.1.2 too, on each of its four databases, and wakes the phones of any app: ours, Conversations, Monal. Our image has it in it. Phones and
  settings stay as they are, and the release before can be put back. Its settings are called `plugin.devicepush.*`; what
  is set under `plugin.anotherim.push.*` is copied at the first start
- Prosody: `mod_account_quota` had the files' quota in it too. That is a module of its own now, `mod_upload_quota`; people
  deleting their files is `mod_upload_delete`, and what S3 needs is `mod_upload_content`. Settings, commands, everybody's limits and what
  is counted stay as they are, and the release before can be put back. An upload service in a configuration of your own that names
  `account_quota` goes on working and says what to write instead
- each of our Prosody modules runs by itself on Prosody 13.0 as prosody.im releases it, without a patch, and has a README:
  mod_guests, mod_registration and mod_muc_captcha did not load without mod_captcha_pow's files beside them. `make test-prosody-alone` tries each
- each of our ejabberd modules is built by `ejabberdctl module_install` and runs by itself on ejabberd 26.12 as ProcessOne
  releases it, without a patch, and has a README. `make test-ejabberd-alone` tries each. `make modules` hands out their
  source now, no compiled files

### Fixed

- Openfire: a message sent while the server is being stopped or restarted is no longer lost after its sender was told that it had
  arrived. This goes for gateways, for apps and for clients over BOSH
- Prosody: another server's Prosody that tells people of mentions with the community module mod_muc_mention_notifications
  rings an app that is closed: `mod_apush` did not take its form of the notice, and nor did it from a room of the same server
- the files' quota on an upload service whose domain had no mod_account_quota said that files are counted, and limited nothing: it loads itself on the domain now
- guests: 20 logins from one address in any minute. The count began anew at a minute's turn, so up to 40 could come within
  moments. On all three servers
- on a host without the program `cmp` (NixOS among them) every command took the deployment for one with settings of the old names, and
  wrote its `compose.env` once more. That did no harm, but said "cmp: command not found" each time. It needs no `cmp` now
- when a program that our commands call is missing on the host, each command says which at the start, in one line, and does nothing.
  Before, it was silence, or a wrong answer such as "SERVER is , not 'ejabberd'". What a host needs is on [the page](docs/install.md#what-the-host-needs)
- `make up`: an image that cannot be asked what it knows, because the registry does not answer, is no longer called too old

## 2026.12-8 — 2026-12-28

A deployment keeps the images it has until you name the new ones; `make env` prints the commands.

### Changed

- MUX is 0.4-rc5 ([its list](https://dev.another.im/another-im/mux/src/tag/v0.4-rc5/CHANGELOG.md)): `make env ... MUX_IMAGE=dev.another.im/another-im/mux:0.4-rc5`.
  **Some people can do less in its rooms than before: guests send no files and no polls, and members who are no moderators pin
  nothing**, unless a room's owner allows it. Apps that do not know this yet still offer it, and show the refusal. What to know before
  is on [its page](https://dev.another.im/another-im/mux/src/tag/v0.4-rc5/docs/upgrades.md); 0.4-rc4 can be put back
- the Telegram gateway is tackygram 0.7-rc4 ([its list](https://dev.another.im/another-im/tackygram/releases/tag/v0.7-rc4)): a
  Telegram group, channel or forum joined by its link opens at once, where it first said "You are banned from this room":
  `make env ... TACKYGRAM_IMAGE=dev.another.im/another-im/tackygram:0.7-rc4`

- the telephone: the gateway's image is 0.2. FreeSWITCH in it comes from [a repository of its own](https://dev.narayana.im/narayana/freeswitch)
  now, for whoever wants it alone; settings and behaviour are the same. `make env ... SIP_IMAGE=dev.another.im/another-im/anotherim-server-sip:0.2`,
  then `make up`: calls that go on at that moment end, and 0.1 can be put back
- mail and Delta Chat: the gateway can no longer send messages as your users, and is not told who is online: it never used either. It
  may write their contact list, their group bookmarks and the OpenPGP key it holds for them, as before

### Fixed

- Openfire: what one reads or writes in Telegram's own app takes that chat's notifications off the phones, as on ejabberd and Prosody

## 2026.12-7 — 2026-12-28

A deployment keeps the images it has until you name the new ones; `make env` prints the commands.

### Changed

- the web client is 1.5.0-beta3, whose changes are in [its own list](https://dev.another.im/another-im/anotherim-js/src/tag/v1.5.0-beta3/CHANGELOG.md):
  `make env ... WEB_IMAGE=dev.another.im/another-im/anotherim-js-web:1.5.0-beta3`. People should update their other devices too
- mail and Delta Chat: deltagram 0.1-rc5; the mail server's health says what is wrong ([its list](https://dev.another.im/another-im/deltagram/src/tag/v0.1-rc5/CHANGELOG.md)).
  The three images go together:
  `make env ... DELTAGRAM_IMAGE=dev.another.im/another-im/deltagram:0.1-rc5 MAILHOST_IMAGE=dev.another.im/another-im/deltagram-mail:0.1-rc5`,
  and with web mail `WEBMAIL_IMAGE=dev.another.im/another-im/deltagram-webmail:0.1-rc5`

### Fixed

- Prosody: what one writes in Telegram's own app shows up in the XMPP apps again, and in their archive; so do files, read marks and
  reactions. It has been missing since 2026.12-3, and what was lost is not brought back
- Prosody: a gateway is told when a message it sends in somebody's name is refused, as on Openfire
- Prosody: a login token that an app took in the same second the password was set was refused at its next login, and it asked for the
  password again: an app that signs somebody up and takes its token at once met it about every second time. A token from before a
  password change is refused as ever, also one of the same second
- ejabberd: with PostgreSQL's host gone, somebody who was signed in and did nothing could be disconnected, though the server ran on: its
  ping waited a minute for that person's privacy list, which no such ping is checked against
- ejabberd: when a listener in your own `ejabberd.yml` was changed and `ejabberdctl reload_config` run, its port could stay shut until the
  next reload or restart, seldom, and more likely on a busy machine

## 2026.12-6 — 2026-12-28

### New

- ejabberd in a cluster: nodes that had lost each other become one again by themselves, about a minute after they reach each
  other. Before, they served apart until somebody restarted the right one. The smaller side restarts, one node after the other;
  its people sign in again elsewhere. **Lost on that side: rooms that are not kept, and who was in which room.** It begins once
  all nodes have this release. Not wanted: `make env ... ENABLE_CLUSTER_REUNITE=no` on every host (docs/cluster.md). Where your own
  `ejabberd.yml` says `db_type: mnesia` nodes do not do this
- people are told in the chat when 80 and 95 per cent of the space for their messages (`QUOTA_MESSAGES`, or an account's own limit)
  are used, once each, before their oldest messages go. Where messages have a limit, everybody who already uses 80 per cent or more
  of it gets one message about it from the server within the first hour after the update
- `WITH_LIVEKIT=yes`: the media server of MUX's voice channels in a container of its own, where a fault in it reaches neither MUX's
  rooms nor the server (docs/livekit.md). A call then has at most 10 people, or `LIVEKIT_CALL_SIZE`. Off by default, and nothing
  changes for who does not ask for it. A deployment that has MUX already names the new MUX with it, else `make up` refuses:
  `make env ... WITH_LIVEKIT=yes MUX_IMAGE=dev.another.im/another-im/mux:0.4-rc4`, after a backup of the volume `mux`
- `make status` tells what a part says of itself: with `WITH_LIVEKIT=yes` the calls and the people in them

### Changed

- MUX is 0.4-rc4: calls no longer break off when many people are in calls at once ([its list](https://dev.another.im/another-im/mux/src/tag/v0.4-rc4/CHANGELOG.md)).
  A deployment keeps the MUX it has until you name the new one: `MUX_IMAGE=dev.another.im/another-im/mux:0.4-rc4`
- the web client is 1.5.0-beta2, whose changes are in [its own list](https://dev.another.im/another-im/anotherim-js/src/tag/v1.5.0-beta2/CHANGELOG.md).
  A page that is left and opened again at once opens, where beta1 sometimes said "already open in another tab"
- ejabberd: with PostgreSQL there and silent, a sign-in waits up to a minute before it is told to come later

### Fixed

- ejabberd: update; the history of rooms
- ejabberd: update; deleting an account
- ejabberd: when the host of a PostgreSQL elsewhere was gone without a word, ejabberd held on to its connections there for a
  quarter of an hour, and to one that waited for an answer for longer still. Nobody could sign in meanwhile, also when the host was
  long back. They end after 15 to 20 seconds now, and new ones are made as soon as the host is there, within half a minute
- Prosody: update; deleting an account
- Openfire: update; deleting an account
- Prosody: when the host of a PostgreSQL elsewhere was gone without a word (a dead machine, a cut line), everybody waited for a
  quarter of an hour or more. It is some 20 seconds now, then people are told to come later, and it goes on by itself when the host is back
- ejabberd in a cluster: when one node was cut off, two healthy ones could lose sight of each other's people, rooms and routes, until
  one of them was restarted
- ejabberd in a cluster: a node that was back very soon after it had died could lose the people who had just signed in there again
- ejabberd in a cluster: a node that started while it could not reach the others waited for them for ever, also when they were
  back
- Openfire: with PostgreSQL there and silent, ten sign-ins that the app gave up shut the person out for a quarter of an hour, though the
  password was right

## 2026.12-5 — 2026-12-27

### What you must do or decide

- **Many settings have new names: `WITH_...` turns a component on, `ENABLE_...` an option, the rest say how something behaves.**
  Give your deployment its settings anew with them ([the table](docs/settings.md#old-names))
- **The way back to an earlier release needs your copy of `state/<domain>/` from before the update** (docs/update-backup.md):
  the compose files have moved, and an older tree does not find them. Its `make env` stops and says so; nothing is stopped or lost
- the scripts are in `scripts/` now: **`scripts/quota.sh`, `scripts/invite.sh`, `scripts/free-name.sh`**. Change what you wrote down
  yourself with the old path: a cron line or timer, a script of your own, and a compose file of yours that mounts `./tls-sync.sh`
  (`./scripts/tls-sync.sh`). `make` commands and `components/.../ctl.sh` are as before. After the checkout go on to `make up` at
  once: the containers that copy the certificate for a part have the file at its old place until then, and do not start again without it
- compose's files are in `compose/` now, without the prefix: `compose.mux.yaml` is `compose/mux.yaml`. Your deployment's own list,
  in `compose.env`, is written anew by the first `make` command, `scripts/quota.sh`, `scripts/invite.sh` and the like. `docker compose
  --env-file ... up` by hand before that ends with an error, and nothing is stopped. Where you name our files yourself, change it: a `COMPOSE_FILE` of your
  own or `-f` (first `compose.yaml`, then `compose/ejabberd.yaml`, `compose/prosody.yaml` or `compose/openfire.yaml`), and in a
  `compose.local.yaml` an `extends` with a file of ours, which does not work any more: write the service out

### New

- `CAPTCHA_TYPE=image`: a picture of six characters in place of the proof of work, for registrations and for rooms whose
  owner wants a CAPTCHA, on ejabberd, Prosody and Openfire. Clients that know no proof of work, as Conversations, can register
  so. It stops few robots: the proof of work stays the default, and an invitation is better than both
  ([docs/accounts.md](docs/accounts.md#the-captcha))

### Changed

- mail and Delta Chat: deltagram 0.1-rc4. Open connections end with the account or its password: a mail program that is open
  when somebody is deleted, shut out or has a new password is put out within a minute; with more than 200 people who have a
  mail program open up to three, and where nobody else has signed in since the mail server's start up to four
- the import from an ejabberd on PostgreSQL and from a Prosody: the old server's own count goes into the dump, and less than that stops
  the import with both numbers, as it does for Mnesia since 2026.12-4 (docs/migrate-details.md). No loss was ever seen there. A dump made
  before is taken, and the check says that nothing was compared
- the telephone's module, mod_jingle, is a [repository of its own](https://dev.another.im/another-im/mod_jingle); the image takes
  it from there by its tag

### Fixed

- Prosody: when PostgreSQL was restarted or away, whoever signed in was told that the password was wrong. An app asked for the password
  again, or threw its token away. It is told to come later now, as on ejabberd
- Prosody crashed as PostgreSQL came back, more often than not, and everybody was disconnected. It runs on. While PostgreSQL is
  away it also no longer grows by 3 MB for each hundred logins
- Prosody: a message written while PostgreSQL was away went on and was in no archive: the other devices of whom it was for, and who
  was not in the room, never had it, and the sender was not told. The sender is told that it was not sent, and nobody gets it
- the export of a Prosody 0.12 said "done" and had nothing in it: it took a second copy of Prosody's own libraries, one that knows no
  configuration. An export that finds no host ends with an error now
- Docker without root: `make env` with an image that could not be fetched stopped half way, and apushd could not read its
  settings until the next good one. The images are fetched first now, and nothing is written when one is not to be had
- ejabberd, Openfire: an account made anew with the name of one deleted less than a minute before could have its files refused by
  Nextcloud as full, for up to an hour
- mail: at the very first start of a deployment, and seldom, the mail server could not reach the gateway: it refused every mail and
  every sign-in to send, while its health check was content. Restarting it helped
- ejabberd: when its start crashed the container ran on without it, and was not started again
- ejabberd in a cluster: what a node keeps of messages for others is bounded by its size too, 128 MiB
- ejabberd: signing in is quicker, most of all after a start: each connection to PostgreSQL waited 40 ms for every kind of
  question it had not put before. Our web client's first sign-in after a start took 0.7 s, now 0.4 s; later ones 0.5 s, now 0.3 s
- Openfire: who set a new picture and then a nickname, in an app that does not wait for the answer, got the old picture back
- Openfire: a picture taken away in Conversations stayed for contacts whose app reads it from the vCard
- Openfire: after some apps had written a person's vCard, contacts whose app reads the picture from there never saw a new one
  again. The next picture that is set is seen
- Openfire: with PostgreSQL away for a moment, a right password or device's token was refused as wrong, so that apps asked for
  another or forgot it. They are told to try again later, as on ejabberd

## 2026.12-4 — 2026-12-26

ejabberd's image is new. Prosody's and Openfire's are the same as in 2026.12-3.

### Security

- ejabberd runs on Erlang/OTP 28.5.0.11, before on 28.5.0.7. Its authors closed several faults in between: in TLS and the check of
  certificates, and in how packets are read from a connection

### Fixed

- ejabberd: a table that Mnesia keeps in a file of its own lost nearly all its rows when the server had been killed and the file was
  repaired at the next start. Ours keeps its data in PostgreSQL and has no such table. **Does your own `ejabberd.yml` say
  `db_type: mnesia` somewhere? Take this release before the server stops the next time**
- the import of an ejabberd that keeps its data in Mnesia: when that server had been killed, by `docker stop` say, most of a long
  archive did not come, and the report still said "everything accounted for". Now every table is counted in the old server
  while it runs and again in its files, and fewer rows stop the import (docs/migrate.md). **Did you import from such an
  ejabberd with 2026.12-3? Compare, and keep the old host's files; do not start it before you have copied them**

## 2026.12-3 — 2026-12-26

### What you must do or decide

- switches are `yes` and `no` now; 1 and 0, `on` and `off` go on working. `WITH_WEB` is `WEB_ENABLED`. A switch given empty on
  make's command line (`WITH_NTFY=`) is `no`; before it was as if it had not been given. `FEDERATION=` is no switch: empty, it
  changes nothing, as before
- several domains are one list, `DOMAINS=a.example.org,b.example.org`, in place of `DOMAIN`; before `MORE_DOMAINS` had those beside
  it. Yours are kept, and the old name is understood
- many settings have new names, by one rule: [docs/settings.md](docs/settings.md); old and new side by side: the file `old-names`. Your deployment is
  read as it is, and its `compose.env` is written in the new names by the next `make`. The old names are understood until
  2027.02, and `make env` says the new one
- going back to 202612.2 after that: put your backup of `state/<domain>/` back first. 202612.2 does not know the new names
- your own `state/<domain>/compose.local.yaml`: if it uses a variable of `compose.env`, such as `${NODE}`, give it the new name
- ejabberd with several domains and `@HOST@` in `UPLOAD_URL`: links to files that people of the further domains sent before the
  update stop working, since their address has lost the domain's name at its end. The files stay on the disk, new links work, and the
  first domain is not touched. `make env` says so once
- `PROTOCOLS` is gone: each part has its switch
- `PUSH_SERVICE=` (empty) is `PUSH_ENABLED=no`; Openfire's `HEAP=1g` is `ENV_VARS=HEAP=1g`
- registration has settings of its own, the same on each server: `REGISTRATION=closed|restricted|open`, `REGISTRATION_VIA="invite
  captcha lan"`. Yours stays as it is, and `make env` says so once. A new deployment goes by invitation
- Openfire with `POW_DIFFICULTY=0`: `CAPTCHA_ENABLED=no` now, and people come by invitation
- no proof of work is `CAPTCHA_ENABLED=no`. `POW_DIFFICULTY=0` is read as that, `CAPTCHA_DIFFICULTY=0` is refused. The guests' own, `GUESTS_DIFFICULTY`
  (`ANONYMOUS_POW`), is 16 hex digits at most, as registration's
- quotas: a new deployment has none, so one person can fill the disk; `QUOTA_FILES=1G QUOTA_MESSAGES=128M` sets them. Yours keeps
  what it has, also the 1G and 128M nobody ever typed
- Prosody with `USER_INVITES=1`: an account invites ten people at most now, before there was no limit. Your own invitations,
  `./invite.sh`, have none
- guests have a switch, `GUESTS_ENABLED`. With `ROOMS=mux` they stay on in your deployment; a new one starts without them
- Prosody: what people get from the rooms they follow (below) counts in their messages; past their limit, where there is one, the oldest go first,
  of whatever chat. `./quota.sh <domain> set ann messages 1G` gives one more room
- Prosody and a pooler before your database (PgBouncer): `pool_mode = session`
- MUX, Telegram or mail on: a deleted account's name is freed by `./free-name.sh <domain> <name>` alone. `ejabberdctl
  remove_tombstone`, its call in the admin API, `prosodyctl shell tombstones free` and `openfirectl free` refuse then: does a script of yours use one?
- before you free the first name with Telegram or MUX on: their images from this release, tackygram 0.7-rc3 and MUX 0.4-rc3. An update
  keeps the images you have, and with an older one the name stays shut. `make env DOMAIN=<domain> IP=<address>
  TACKYGRAM_IMAGE=... MUX_IMAGE=...` and `make up`, with the names in [docs/update-backup.md](docs/update-backup.md#images)
- deltagram 0.0.6 from an image of your own: `make env` stops until you say `MAIL_ADMIN=<account>`, who gets the domain's postmaster mail,
  and while strangers may make an account (as on ejabberd before) until you close that or say `MAIL_FOR_EVERYBODY=yes`. It takes the store and the keys over ([docs/deltagram.md](docs/deltagram.md#from-006)).
  `WITH_DELTAGRAM=no` lets the update through, with mail off and everything kept
- Prosody, Openfire: did you give a deleted account's name to somebody else? See [docs/accounts.md](docs/accounts.md#deleted-accounts)

### Security

- Openfire: update; several faults are closed, details when its authors have answered
- ejabberd: update; names in the contact list

### What you must know

- a new deployment has the web client. It waits for a DNS record, certificates and a few lines in your TLS proxy, and nothing else
  suffers until then ([docs/web.md](docs/web.md)). Yours keeps what it has: an update turns nothing on
- a new password signs every other device of the account out, with its token and its push. On ejabberd and Openfire a device
  that was online stayed so before: a lost phone was not out until it connected anew
- the licence is the MPL 2.0 from this release on; 202612.1 and 202612.2 stay under the MIT License. The patches keep the
  licence of the server they change, and `openfire/modules/privilege` the GPL-3.0 (README, "Licence")
- Prosody: messages that waited for somebody go to the first device that signs in. A second program that never reads the archive does not get
  them; they are in the archive
- `./invite.sh` prints two lines where the web client is on, the second for an account made in the browser: a script takes the first
- Openfire: a closed phone rings for the rooms its account follows, no longer for those bookmarked to be entered by
  themselves; at the first start the bookmarked ones a phone was in are followed
- Openfire: XEP-0136, the archive's old protocol, is gone. Clients read the archive by XEP-0313, as before
- Prosody: `prosodyctl register` and `unregister` go by the running server now, as `adduser` and `deluser` do, so that a deleted name stays
  shut. With Prosody stopped, or with a configuration of your own without `admin_shell`, they make and delete nothing, and end with an error
- Prosody: `prosodyctl adduser` and `register` took a deleted name; it is refused until you free it
  (`./free-name.sh`). The same is done then for an account deleted under 202612.2. A name given away so before is no longer called gone

### New

- `./invite.sh` prints a second link with the web client on, by a web client from 1.5.0-beta1 on
- `make setup`: a new deployment by one command, its administrator (`ADMIN_USERNAME`, `ADMIN_PASSWORD`) included; once.
  `make env` and `make up` are as they were
- `make setup IMPORT=...`: the people, history, rooms and files of an ejabberd or a Prosody you have, or of several, come along,
  once, into a new deployment on ejabberd. Rooms keep their addresses. `IMPORT_DRY_RUN=yes` looks first (docs/migrate.md)
- `quota.sh`: `files` in place of `uploads`, and `reset ann` for both limits. The word `uploads`, and the member `uploads` in the
  JSON, stay until 2027.02
- **mail and Delta Chat, `WITH_DELTAGRAM=yes`**, off by default. Every account is a mail address with a mailbox (IMAP,
  POP3, sending), signed in to with the XMPP password, and chats with Delta Chat users. This host is then the mail server of the
  domain: port 25 open both ways, a certificate from a public CA, DNS records. `WEBMAIL_ENABLED=yes` adds web mail. A pre-release,
  deltagram 0.1-rc3. In a cluster it runs on one host, as `mail.<domain>`. [docs/deltagram.md](docs/deltagram.md) says what
  must be there before
- from deltagram 0.0.6: `make env ... MAIL_ADMIN=<account>` takes the deployment over with its store and keys. A `SMARTHOST`
  becomes `MAIL_SMARTHOST`. Mails still in the old queue are counted, never dropped unasked
- `make check` looks at the reverse name of your address, at the mail ports' certificate, and at whether the mail server sees who
  connects to it, and whether mail can leave
- `UPLOAD_STORE=s3`: the files people send go to an S3 store, RustFS beside the server or one of yours. Quotas, deleting and
  links stay as they are, on all three servers and in a cluster (with a store of yours). One way; files from before stay on the
  disk until `make uploads-to-s3` ([docs/uploads.md](docs/uploads.md#in-an-s3-store))
- with Nextcloud `QUOTA_FILES` and `quota.sh ... files` are one limit for the files there and those sent in chats
- `WITH_NEXTCLOUD=yes`, **experimental**: files for everybody with an account at `cloud.<domain>`, signed in with the XMPP address and
  password ([docs/nextcloud.md](docs/nextcloud.md)). They lie in RustFS, an S3 store that comes with it, or in an S3 of yours
  ([docs/store.md](docs/store.md)). RustFS can repair nothing: your backup is the only protection
- **telephone calls:** `WITH_SIP=yes`. People call ordinary numbers from their XMPP app and are called on their own, through a
  telephone company or a PBX of yours, by FreeSWITCH. Nobody may call until you say who, where to and for how long.
  **Emergency numbers do not work.** New, and not tried with a real company yet: [docs/sip.md](docs/sip.md)
- one sign-on for chat, mail and files, on all three servers: `AUTHENTICATION=keycloak`, a Keycloak that comes with the
  deployment and may read your LDAP or Active Directory, or `AUTHENTICATION=oidc`, the provider your company has. An account
  is made at the first sign-in and shut when its person leaves. Meanwhile nobody registers, invites or changes a password in
  an app. Off by default; the page says what was seen working and what was not ([docs/sso.md](docs/sso.md))
- `ENV_VARS`: variables for the server's own process
- Apple's key for pushes is given by its path, `PUSH_APNS_KEY`, and what goes with it is kept: no more at every `make env`
- registration from your own network without a proof (`lan`), closed, and open to everybody with `FEDERATION=no`
- who uses an administrator's invitation up registers at once: one account an address in ten minutes holds for everybody else
- `CAPTCHA_ENABLED=no`: no proof of work for registration or rooms
- Telegram: `WITH_TACKYGRAM=yes` alone is enough; without an API id of your own it uses ours. A large server should have its own.
  One you gave stays
- `make check` asks the server who may register
- web client: its page is told to propose your own domains (`/site.json`); a web client from 1.5.0 on reads it
- a client in a browser can sign in by its device's token, as an app does, and need not keep the password
  (SASL2 and FAST on the WebSocket, over TLS alone)
- Prosody: its own rooms can be followed as ejabberd's (MUC/Sub), by `mod_muc_sub`: our apps are rung for them while the app is
  closed ([docs/rooms.md](docs/rooms.md#following-a-room))
- Prosody: in a new deployment everybody may invite new people, ten each, as on ejabberd (`INVITES_ENABLED`); one there is already
  keeps what it has
- Openfire: its own rooms can be followed as ejabberd's (MUC/Sub), by our plugin: our apps are rung for them with the app
  closed. What they get so counts in the account's messages ([docs/rooms.md](docs/rooms.md#following-a-room))

### Changed

- ejabberd and Prosody take 50 kB a second from a client, before 3 and 10: others know a new device after a second or two, before after five or more, and on ejabberd a profile picture of 100 kB took 38 seconds, now it is there at once
- Prosody: a file is taken in larger pieces: 100 MiB in about 5 s, before 35

### Gone

- `LEGACY_MX`, which passed the Delta Chat gateway's other mail on to another server: every account has a mailbox now

### Fixed

- `ROOMS=mux` with `DOMAINS` on ejabberd: a share of what people did in one domain's rooms went to another domain's MUX, and
  they got errors or no answer, now and then. Each gets its own alone now. With one domain nothing was wrong
- ejabberd, cluster: the push for a subscription request was lost when it came while the account's node was starting; and
  the log had a hundred lines for each question to such a node
- Prosody: a deleted account's rights in rooms and the pushes to its phones go with it.
  Before, whoever was given the name had the rights and the files
- Prosody, Openfire: a deleted account's files stay. Until its name is freed you can delete them by it: `./quota.sh <domain> files ann 0 --delete`.
  Then they are nobody's: `files --nobody 365 --delete` ([docs/accounts.md](docs/accounts.md#a-deleted-accounts-files))
- `./free-name.sh <domain> <name>` frees a deleted account's name on all three servers, and first ends its Telegram link, its rights in
  MUX's rooms and the rest ([docs/accounts.md](docs/accounts.md#deleted-accounts)). With Telegram it needs tackygram 0.7-rc3, with MUX 0.4-rc3
- a push shows the name from your own contact list, and else the address
- Prosody: a new password also ends the pushes of the account's other devices, as it ends their sessions, and a login with the
  old one that is still under way
- Prosody: a stranger who tried to register took the turn of everybody behind the same address
- Prosody, Openfire: Dino could not register behind the proof of work, for it answers on another stream
- Prosody: a message to somebody signed out was kept twice, in the archive and as an offline message, and for apps that read
  the archive first, as ours do, the second copy stayed for ever. It counted in the 128 MiB, and the archive was trimmed for
  it, in the worst case to nothing. Now it is kept once; the copies there are go by themselves after the update, each only if
  the archive has the message; and history goes only when the archive itself is past the limit
- `make certs-selfsigned`: an app can be told to trust the certificate, by `state/<domain>/ca.pem`; it was its own CA before,
  which some refuse
- ejabberd: an app that signed in twice within a second after an update, or lost its line just then, got no pins, drafts and
  read marks from the other devices for ten minutes or more; and the first one of a new version got the latest of them only
  at its next sign-in
- Openfire: a device of an app's new version got no pins, drafts and read marks live when another of that version, or itself
  on a line just lost, was being asked what it can do
- Openfire: a room's archive says who wrote each line, to those who may see it, so that our apps can open an encrypted one
  whose writer has left
- Openfire: the history that a room hiding addresses sends to who joins has the form of its other messages
- ejabberd: with PostgreSQL away for a moment, a right password or device's token was refused as wrong, so that apps asked for
  another or forgot it, and the address was on its way to being shut out. They are told to try again later
- ejabberd in a cluster: a message to somebody whose node was killed at that moment could be lost, though its writer was told
  that the server has it. The writer's node keeps it now until it is dealt with, and gives it again; it may then come twice.
  Still lost: what was on its way between two people on the node that is killed
- ejabberd in a cluster: a node that was stopped in order could lose what its people were being sent at that moment. It ends their
  connections first now, and only then its own parts
- ejabberd: a stop has 60 seconds; Prosody and Openfire have 30. Under load it can take longer than the 10 it had, and the
  server was then killed in the middle of it
- ejabberd in a cluster: when the connection between two nodes broke and was back at once, a node could forget its own domain
  and rooms: nobody could sign in there, and it stayed so until it was restarted
- ejabberd in a cluster: nodes that had lost each other served apart, and `make status`, `make check` and the container's
  health called them well. They say so now, as does a node without a route to its own domain
- ejabberd in a cluster: people on one node could for two hours send nothing of their bookmarks and avatars to contacts on
  another who use a new version of an app
- Prosody: Conversations shows the first message of a new account, sent while the app was off
- Openfire: `openfirectl register` in the first seconds of a start said yes to an account that was nowhere afterwards. It says now
  that Openfire is still starting; so do `password`, `unregister`, `users` and `api`
- Openfire: what a deleted account left goes with it

## 202612.2 — 2026-12-25

Standard XMPP first: Openfire and Prosody do more of what ejabberd does. Every part beside the server and push stays off
until you turn it on. Back up, then update as the [README](README.md#daily-work) says.

### What you must do or decide

- from before 202612.1 (0.1.x, 20261225.0, 20261225.1): go to 202612.1 first. `make env` and `make up` stop there and say so
- `PUSH_SERVICE=apushd-public`: gone, and `make env` and `make up` stop where a deployment has it. `make env ...
  PUSH_SERVICE=apushd`, `make up`, then restart apushd. Phones with accounts on other servers get no push from yours any more;
  [apushd](https://dev.another.im/another-im/apushd#other-servers) can still do that, run by hand. Its records in the DNS may go
- `quota-exempt.yml` (ejabberd): not read any more, and `make env` stops where one is. Before the update, for each account in
  it: `./quota.sh <domain> set <name> messages unlimited`; then delete the file
- **`MUX=1`: gone. MUX takes the place of the server's rooms (`ROOMS=mux`), and is never beside them.** A deployment that runs
  both (`mux.<domain>`) must choose; `make env` and `make up` stop there, change nothing and say so:
  - `make env ... ROOMS=muc` and `make up`: the server's rooms go on, MUX stops, and its rooms with it. Nothing can move them.
    Their volume `mux` stays. Guests go too: they need `ROOMS=mux`. The DNS records of `mux.` and `sfu.` may go
  - or stay on 202612.1, where both go on
- `ROOMS_CONVERTED=1`: its name is `CONVERTED=1`
- fpush run by hand: stop that container before `PUSH_SERVICE=fpush`, both would be `push.<domain>`
- another.im's apps before 0.10: update them. Their quiet messages ring now, and their receipts are not sealed
- our Debian packages: no new versions; what is installed works on.
  - Prosody's: copy the folders into `/usr/local/lib/prosody/modules/`, `apt remove prosody-modules-anotherim`, restart
  - ejabberd's: take out of `ejabberd.yml` what our patches alone know (`slot_timeout` and `allow_delete` of
    `mod_http_upload`, `captcha_if_inviter_invited` of `mod_invites`, `nodes` of `mod_privilege`: without it a gateway has
    all personal data or none), stop ejabberd, `apt-get remove 'ejabberd-mod-*' ejabberd-patch-captcha-pow`, never
    `ejabberd` itself, copy the modules' files, start. What the patches mended goes with the package
  - or go over to the image: [docs/move-from-package.md](docs/move-from-package.md)

### New

- Docker: supported, with the same files and commands as Podman. Tried on Docker Engine 29 with Compose 5 on Debian 13, with
  each of the three servers. A deployment of 202612.1 works on it too. What differs, `ufw`, IPv6 clients, memory:
  [docs/install.md](docs/install.md#with-docker). A container keeps 100 MB of logs at most there; they grew without a limit
- `tests/docker.sh`: any test in a virtual machine with Docker, and README's own commands (`tests/docker-operator.sh`)
- invitations: `./invite.sh <domain>` prints one clean link on all three servers. ejabberd's own command puts a tab behind it,
  with which Conversations refuses the link; Openfire had none. What the person sees:
  [docs/accounts.md](docs/accounts.md#an-invitation)
- registration: a client that cannot solve the proof of work gets a link to a web page that does, on Openfire
  and Prosody too: `https://<domain>:5443/captcha/...`. It loads nothing from outside. Dino's registration still fails on these two; make
  the account for its users ([docs/clients.md](docs/clients.md))
- Prosody: `OPEN_REGISTRATION=1` lets anybody register behind the proof of work, one account an address in ten minutes. The
  default stays: by invitation. `POW_DIFFICULTY` is taken there too, and the guests' `ANONYMOUS_POW=auto` follows it
- rooms: on Openfire and Prosody too an owner can put a room behind the proof of work
  ([docs/rooms.md](docs/rooms.md#a-room-behind-a-captcha))
- Openfire: a visitor of a moderated room can ask for the right to speak, once in 30 minutes, and a moderator gives it
- Openfire: the items of a personal node are listed by service discovery
- push: `PUSH_SERVICE=fpush`, Monal's push service in place of ours, for an app you publish yourself
  ([docs/push.md](docs/push.md))
- push: `NTFY=1`, a UnifiedPush server of your own ([ntfy](https://ntfy.sh)) for Android phones without Google, on all three
  servers, behind your TLS proxy. Off by default; only people you give an account receive ([docs/ntfy.md](docs/ntfy.md))
- ejabberd: from ProcessOne's package to the image and back, on the same data
  ([docs/move-from-package.md](docs/move-from-package.md))
- compose: `state/<domain>/compose.local.yaml`, your own additions; `make env` keeps it and puts it last
- `make modules SERVER=... OUT=<folder>`: our modules as files, for a server of your own. Not tested or supported there
- `docs/upstream.md`: whose code we take, at which version, and every change we make to it. Each server's folder has the same
  form: `upstream.txt`, `patches/`, `modules/`

### Mended

- Prosody: a disabled account's login tokens end with it
- ejabberd: a push service that failed once silenced a phone until its app was opened. Now a registration goes only when the
  service says that the device is gone or not accepted. For every client's push service, not only ours
- ejabberd: a phone that signed in while a push was being prepared could stay silent for up to two hours
- ejabberd with `CERTS=acme ROOMS=mux`: the first `make up` could end with an error and without any certificate, when it asked
  before MUX had connected. It now gets the domain's certificate at once and MUX's name as soon as MUX is there
- Openfire: what is sent to a gateway that is not connected is answered with an error at once; it was lost, or the error came
  after seconds
- Openfire: an owner who changed a room's name in Psi cut its limit from 200 people to 10. The form offers the room's own limit now

### Gone

- ejabberd: `mod_megolm`, which handed out one-time keys for encrypted channels. Devices ask each other, or take the fallback
  key, as on Prosody and Openfire all along. With the apps that are out today a device linked anew may not show a channel's
  older Megolm messages. The keys left in the database (public halves) do no harm; to delete them, once, after the update:

      docker compose --env-file state/<domain>/compose.env exec postgres psql -U ejabberd -d ejabberd \
          -c "DELETE FROM pubsub_node WHERE node = 'https://ns.another.im/megolm/0#otk'"

  Exactly this name, with `#otk`: the node without it holds the devices' own keys
- Debian packages: a release is source code and container images
- the move from 0.1.x, `PUBLIC_PUSH`, `MATRIX_GW`
- Openfire: our plugins on the released 5.1.2; they are made for the version in our image

## 202612.1 — 2026-12-25

The first release: a chat server for your own domain, in containers, set up with a few `make` commands.

- **Servers:** ejabberd 26.12 (the default), Prosody 13, or Openfire, built from its main branch.
- **Parts,** each turned on by a setting: pushes to phones (apushd, on by default), group rooms (MUX), a Telegram gateway
  (tackygram), another.im in the browser. PostgreSQL and TURN are included.
- **For people:** registration behind a proof of work or by invitation, history on all devices, rooms, uploads up to 100 MiB,
  calls, sealed pushes, limits for each account.
- Not in it yet: SIP, Matrix, Delta Chat, Nextcloud, sign-in by SSO, moving accounts from another server.

What it has, what it lacks and what was tested: [README.md](README.md).

### For those who ran 20261225.0 or .1

What changed since 20261225.1. How to update: [docs/update-backup.md](docs/update-backup.md), "Coming from the 20261225 releases".

- **The README is short:** what this is, the way to a running server, the choices, the limits, what is tested. Everything
  else is in `docs/`, one file a subject ([docs/README.md](docs/README.md)). Messages of `make env`, `make dns` and
  `make check` name the new files.
- **A web client: `WEB=1`** puts another.im into the browser at `https://web.<domain>`, with ejabberd, Prosody and
  Openfire alike. It needs your TLS proxy, for that name and for one address at `https://<domain>`; `make check` says what
  is missing ([docs/web.md](docs/web.md)). It is anotherim-js 0.11-rc2, a pre-release. It loads nothing from outside. Guests' links do not work in it yet.
- **Registering on ejabberd with Dino:** the form's first line is the link to the page that solves the proof of work. Dino
  shows that line alone, and it had no link.
- **A gateway can touch less of your users' data**, on ejabberd and Prosody. Of what a user's account keeps for its apps
  (PEP) the Telegram gateway reads and writes the bookmarks alone; the Delta Chat one also publishes OpenPGP public keys.
  Before, both could read and change all of it, everybody's OMEMO device lists too. Nor can a gateway send a made-up notice
  of such a change in a user's name, on any of the three servers. The rights are in the server's image, so they come with
  `make env ... IMAGE=<this release's>` and then `make up`; nothing else is to be set. A server of your own with our
  packages keeps the rights you gave (docs/ejabberd.md, "The patches").
- **Prosody: no push is lost while the push service is away** or still starting. A message rings the phone when it is back
  within two minutes, a call within one. Before, that notice was lost.
- **Prosody: a mention in a group room (MUX) rings** a member who asked for mentions alone, also after signing out. Before,
  it never did.
- **ejabberd: a phone stays in its rooms while it sleeps.** Its session is held for a day until a push the person hears
  of. Before, any message with a text cut that to five minutes, also one that made no push, and the phone then missed
  the mentions in rooms it had only joined. Only for our apps. It costs memory for phones that sleep in busy encrypted
  rooms ([docs/scale.md](docs/scale.md#sleeping-phones)).
- **ejabberd: a room rings the phone though a desktop stands in it.** Before, a desktop left on in a room, or merely online
  with the rooms of MUX, kept every message there from a phone whose app is closed. Now only a desktop that is used does,
  for two minutes, as with direct messages. Only for our apps, in rooms they have in their bookmarks.
- **ejabberd: an old line of a room no longer rings a sleeping phone.** It did when a desktop signed in and was busy for more
  than five seconds while its rooms sent their last lines.
- ejabberd in a cluster: while nodes are updated one after the other, an old node logs errors that name `seen_here`,
  `disabled_here` or `sent_here`, the last for every message somebody writes into a room. They end with the update.
- **Prosody: a phone rings for its rooms while a desktop of the same person is on.** A desktop left standing in a room, or
  online outside a group room (MUX), made the phone silent for that room once its app was closed. Now only a desktop that is
  used does: typing or reading there holds the phone for two minutes, and what was read does not ring.
- **Prosody: your own line in a room does not ring your own phone** two minutes later, its app asleep. It did when you wrote
  from another device and did nothing more there.
- Prosody goes on serving while a line in a large room is sealed for many phones. Before, it stood still, for 1,000 phones
  about a minute.
- Prosody: if reloading the guests' module fails, the guests who are in are signed out. Before, they stayed without their
  limits.
- **Turning Telegram on or off disconnects nobody on ejabberd** any more: the server goes on running.
- Said in the documentation now: after the first `make up`, `ejabberdctl started` waits until the administrator's account
  can be made.
- **Two accounts of one server on one phone, on Prosody:** a message in a room both are in rang for one of them only, and a
  message from a contact both have could come up to 20 seconds late for the second. Each is told now.
- **A mention in an encrypted room rings a closed app,** on all three servers, with apushd 0.6. With the room on "mentions only" the phone
  heard nothing, since the server cannot read who is mentioned. Now it wakes the phone without a sound, and the app rings
  if the person is named. It needs an app that asks for it. When the sender's app says that somebody is mentioned the
  phone is woken at once, else at most once a minute. `mod_apush`'s new option, 60 seconds, 0 turns it off: `sealed_window`
  on ejabberd, `apush_sealed_window` on Prosody. See [docs/push.md](docs/push.md).
- **You choose the push service, with one setting:** `PUSH_SERVICE=apushd` (the default, ours), `apushd-public` (ours, for
  the accounts of other servers too) or empty for none. You can change it at any time and back: keys and registrations
  stay. A client that names its own push service on another server is pushed with each of them. With none, `push.<domain>` is
  closed to other servers, and a push service of your own choice, such as Monal's fpush, can take the name. On all three
  servers. ([docs/push.md](docs/push.md#which-push-service))
- `PUBLIC_PUSH=1` is `PUSH_SERVICE=apushd-public` now. The old name is taken, on the command line and in a deployment there is.
- **A limit on the size and structure of a message.** One from a client, another server or a component that is larger than
  256 KiB, has more than 4096 elements or is nested deeper than 64 levels is refused to its sender (`policy-violation`)
  before it is stored or passed on. A presence past it is dropped; what is published to a node is held to twice the
  elements and to the levels, any other request or answer (iq) to the levels. On all three servers, with Openfire the
  image's main, not the released 5.1.2. The three numbers are settings
  ([docs/settings.md](docs/settings.md), "The size of a message", which also says what is not held to them). On an
  ejabberd or a Prosody of your own: `ejabberd-mod-message-bounds`, and `message_bounds` in our Prosody package.
  The limit holds for the gateways too: a longer text from Delta Chat or Telegram does not arrive; files do.
- **New defaults, each a pre-release and named by its exact tag:** `mux:0.4.0-rc2`, `tackygram:0.7.0-rc2`,
  `apushd:0.6.0-rc2`. MUX 0.4 lets an ordinary client make rooms there, and only with apushd 0.6 does a mention in an
  encrypted room wake a phone. A deployment keeps the images it names; `make env` prints the commands that take these.
- **After a crash of the server's process everything comes back by itself.** Before, the server did, but pushes, the group
  rooms (MUX), the Telegram gateway and, on Prosody and Openfire, the TURN server stayed cut off until `make down` and
  `make up`. Each part now has a network of its own and finds the server by its name. (The Delta Chat gateway, whose image
  is not released, still shares the server's.)
- **For an operator, at this update:**
  - `make env` before `make up`, as always; `make up` says so if it was left out. The first `make up` takes the whole
    deployment down once and up again. On Prosody it needs this release's image.
  - You start with `docker compose ... up -d` by hand: once `make env`, `make down`, then your own line.
  - You have an override file: a part's ports are published by the part now, not by the server. Lines that close or
    narrow them under `ejabberd:`, `prosody:` or `openfire:` do nothing any more, **so those ports are open on every
    address until you move the lines to `mux:`, `tackygram:` or `turn:`**. A `command:` of your own for `tackygram:` needs
    `-host <server>` ([docs/telegram.md](docs/telegram.md)).
  - A component of your own with `network_mode: service:<server>` goes on working; better, let it connect to
    `ejabberd`, `prosody` or `openfire` by name.
- These parts can no longer reach the server's admin API: it listens on the server's own loopback, which they do not
  share.
- **The Matrix gateway inside ejabberd (`mod_matrix_gw`, `MATRIX_GW=1`) is removed**, switched off since 20261225.0. Its
  place is matrigram's ([docs/matrix.md](docs/matrix.md)). A deployment that had it goes on without it, and
  `make env` says so in one sentence, also when `MATRIX_GW=1` is still given. Its key in `secrets.env`
  (`MATRIX_KEY`) and its table `matrix_gw` are left alone; a new deployment gets neither.
- **Prosody's package has the version `1:202612.1`:** the `1:` tells apt that it is newer than 20261225.0 and .1.
- **Packages:** there is no new `ejabberd-mod-matrix-gw`. An installed one stays until `ejabberd-mod-megolm` is upgraded, and
  apt then removes it. Take it out of `ejabberd.yml` first (docs/ejabberd.md).
- `mod_apush` no longer rings for that gateway's Matrix calls. `mod_megolm` hands out one-time keys as before.
- **A limit on the files an account keeps: 1 GiB, on all three servers.** Before, ejabberd and Openfire had none and
  Prosody 1 GiB a day. An account past it keeps every file, and a new one is refused with a text the client can show. Files
  already there count, so **somebody who has sent more than 1 GiB sends no more after this update** until you give them more
  room or delete their old files. `make env UPLOAD_QUOTA=5G` (or `unlimited`, as it was) sets it for everybody.
- **`quota.sh`: an account's own limits**, for files and for messages, read and changed while the server runs, the same
  commands and JSON for the three servers; what the gateways' files take; an account's files older than so many days
  counted and deleted (docs/accounts.md, "The quotas"). `MESSAGE_QUOTA` sets the 128 MiB of messages for everybody.
- **People may delete files they uploaded**, from any of their devices, once their client can: the servers announce and take
  the request proposed for XEP-0363 (xsf/xeps 1584, not adopted yet; a server and its clients may have to follow a later
  text). Nobody else can, whoever has the link. `make env UPLOAD_DELETE=0` turns it off; in our packages for somebody
  else's server it is off until turned on.
- **Openfire: files sent before this release count for nobody.** Openfire did not write down whose they were.
- **Prosody: a file under 10 MiB that takes more than ten minutes to send arrives.** Before, it was refused at its end.
- Prosody's limit of 1 GiB a day is gone. It held a gateway's files too; now nothing does, on any server.
- ejabberd: an upload begins within 10 minutes of being asked for, not 5 hours; it may take as long as it takes. A new
  option of `mod_http_upload`, `slot_timeout` (`ejabberd/patches/ejabberd-http-upload-slot-timeout.patch`).

#### Openfire

- **`SERVER=openfire` is no longer experimental.** It is still built from Openfire's main branch, with our patches; what it
  does not have is in [docs/servers.md](docs/servers.md).
- **No message is late, lost or doubled at a login.** Of 160 messages written at the moment their receiver signed in 25 to
  29 came only at the next login. With 300 messages waiting, 15 of 1,520 were never handed over, all in the archive; and
  two devices that signed in together got every waiting message twice. Now all come at once, once, in order (measured on
  PostgreSQL; patch 09).
- **Its own rooms go on ringing** a phone whose app is closed, if the person has the room bookmarked to be entered by
  itself. Before, they fell silent some minutes after the phone did. This is for another.im's apps; a registration of
  another client is pushed as before. A room one was banned from or has left does not ring.
- **A room only the desktop knows does not ring the phone** (another.im's apps): it has to be bookmarked or on one of the
  phone's own lists. Before, looking into a large room on the desktop rang the phone for every line.
- **Rooms made in Dino and Gajim work without a hand:** a new room is open at once, and Gajim's keep their history.
- Bookmarks as XEP-0402 has them: the second one was refused.
- What a person shares with one named contact, that contact can read. Openfire had shut out the very one who was named. Who was
  named before must be named again.
- A mention in a MUX room is in the person's archive too.
- A request to a name nobody has is answered with an error. The gateways waited in vain.
- A message its sender marked as private (Carbons) goes to one device of each side, not to all.
- A chat with somebody at a component is in the archive, whether or not the component calls itself a gateway.
- A bookmark for a room with an address over 100 characters was lost, and took with it the bookmarks
  written just before. Up to 600 characters are kept now, and a longer one is refused.
- A phone whose line breaks off hard, as when it changes networks, keeps its session and its place in the rooms for five
  minutes. Before, only a line that ended cleanly was held.
- Of several changes a client sends at once to one item (a read mark, a bookmark), the last one stays. Any could before.
- A bookmark is taken on nodes made by an older release too; no client needs to change the node first.
- A room whose name has more than 50 characters before the `@` is refused. Before, it was gone after a restart.
- A picture somebody has taken away is gone from the vCard too.
- With tackygram 0.7 Telegram's groups appear by themselves; with 0.6 they come as invitations, as before.

## 20261225.1 — 2026-12-25

**Any standard client can log in.** With 20261225.0 a client that knows neither SCRAM-SHA-256 nor -512, as Dino 0.5,
could not log in to any of the three servers. Update as always: `make env ... IMAGE=<this release's>`, `make up`.

- **Who has to do something: people with an account on ejabberd made with 20261225.0, or moved from 0.1.x, who want to
  use Dino.** Their password has to be set once more; it may be the same one (README, "Login"). Until then Dino says
  "Wrong username or password", though it is right. Every other client logs in as before, and on Openfire and Prosody
  Dino logs in to every account at once.
- **ejabberd and Openfire** offer SCRAM-SHA-1, the mechanism every XMPP client must know (RFC 6120), beside SCRAM-SHA-256
  and -512. ejabberd keeps its hash from now on, whenever a password is set; Openfire always has. PLAIN stays off.
- **Prosody** keeps one hash, SCRAM-SHA-256's, so it offers PLAIN beside it, inside TLS alone, as a stock Prosody does. The
  password of a client that takes it passes through the server at its login and is not stored; Dino does not tell its
  user that.
- Clients that know SCRAM-SHA-256 take it as before, with channel binding where they have it: another.im's apps too.
- **Openfire: Dino could not send an encrypted message to somebody who was not a contact yet** ("This contact does not
  support OMEMO encryption"). Dino opens its device list to everybody by the form Openfire gives it, and Openfire refused
  its own form. A patch of its core (`openfire/patches/07-pubsub-empty-collection`), meant for Openfire itself.
- `make check` asks the uploads' address (`UPLOAD_URL`, by default `https://upload.<domain>/`): WRONG when nothing answers
  there. Without the TLS proxy README's "Uploads" asks for, nobody can send a file or a picture, and nothing said so.
- README, "Login": what other clients need, Conversations' way to an account (an invitation) among it.

## 20261225.0 — 2026-12-25

**In short, for whoever comes from 0.1.1.**

*What is new for the people on a server:* their accounts, history and rooms in PostgreSQL; pushes that are held while
the push service is away instead of lost (on ejabberd), a grace period per chat, and phones of other clients told "New message"
without a word of it; more names nobody can take for the server's own voice; with the group rooms (MUX) in place of
the server's own, rooms an ordinary client can make.

*What is new for the operator:* one `make env` that chooses the server (ejabberd on 26.12, Prosody, or Openfire), more
domains on one server, the rooms' service, federation with everybody, nobody or a list, and a cluster of three with
the parts run once; `make check` for DNS, ports and certificate; `make show`; our modules as packages for a Prosody
or an ejabberd of one's own.

*What an operator must do or know:*
- A 0.1.x deployment is not moved by an image or by `make update`. It stays on `IMAGE=...:0.1`, or is moved by hand
  (README, "Moving a 0.1.x deployment"); everybody then signs in once more with their password.
- Back up before any update; the way back is that backup.
- Once a deployment has started, the choices that decide where data lies are fixed (the server, the rooms' service,
  the database's place, the mode, a domain taken out).
- The server's image is named by its release's tag, and a deployment keeps every image it names: a newer release is
  `make env ... IMAGE=...`, then `make up`. `make env` and `make show` say when the tree would take a newer one.
- `make up` now stops and starts the whole deployment when the server's container has to be made anew (a new image;
  on ejabberd the group rooms turned on or off; on Prosody any part): everybody is disconnected for about half a
  minute. A part turned off has its containers taken away, its volumes kept.
- A cluster whose hosts lose each other for more than about a minute stays parted until a node is restarted: look
  at `make status` after any trouble with the network between them (README, "Modes and cluster").

*What is not in it:* the Delta Chat gateway (deltagram) and the Matrix gateway (matrigram) have their places and no
released image, so `make env` answers "not available yet"; ejabberd's own Matrix gateway is switched off. Openfire is
experimental. With the group rooms as the only rooms, MUX is a pre-release (0.4.0-rc1). The cluster ran on three
hosts of one machine, not on three machines. Everything ran with Podman; Docker has not been run by us.

- **From the review of this release**: the invitation page's handler is not mounted; failed logins are limited (20 in a row from one address, then ten minutes; it slows simple guessing and no more, does nothing behind rootless Podman or a proxy with a private address, and is off in a cluster: README, "Ports"). The 0.1.x move keeps its files in one directory nobody else can enter, refuses an empty or cut file before anything is written, stops at an error and is never run twice. `ROOMS=` given empty no longer turns a started deployment's rooms back, nor `FEDERATION=` a closed server open. `make env` checks `DOMAIN` and `IP`, writes `settings.env` and `compose.env` whole, and refuses a cluster host made from a copied state without `SEED`. `make up` fetches missing images before it takes anything down. `make check` tells an expired certificate and a self-signed one, and with `make status` a cluster whose hosts lost each other. Prosody's first admin is invited under a person's name, since `admin` is reserved there.
- **`MODE=cluster` runs MUX and the gateways once.** Every host of a cluster made as the README says (the first's `state/<domain>/` copied) ran a MUX and a gateway of its own. Now the host without `SEED` runs them (`PARTS_HERE`, 1 there and 0 on the others, which keep their settings and secrets), outside its node, connected to any node of `CLUSTER` (the private addresses of all). **A host with `SEED` that ran one loses that service at its next `make env`**; `PARTS_HERE=1` keeps it there, with `PARTS_HERE=0` on the first. `make forget NODE=...` takes a node that is lost for good out of the cluster; the first host made anew needs `SEED=`. `compose.cluster.yaml` publishes the component port 5352 on the private address too.
- `ejabberd.yml`: `mod_push`'s `include_body` is the fixed text `New message` (it was `false`), as ejabberd's default, written out so that no real body can ever go: other clients' App Servers can tell a message from a receipt again. Our apps' pushes do not change.
- **`mod_apush` (ejabberd) works at a public App Server**, as `prosody/mod_apush` does: a server with the module and no apushd of its own, whose accounts' apps push through `push.another.im`, gave them silent wake-ups only, where stock `mod_push` gave a notice. The account's disco#info names `https://ns.another.im/push/apush/0`, so libtacky (1.5 on) gives the server its key and lists; the App Server gets the sealed summary, `secret` and `apushTag` (kept back before, and refused without). The package's README no longer sets `mod_push`'s `include_body: false`: **a server on the .debs takes that line out** (the default is the fixed text "New message", never the message's), or an app without the feature, and other clients at such a push service, are only woken.
- **`SERVER=openfire` is experimental in this release** (the owner): it is built from Openfire's main branch, not from a released version; with `TACKYGRAM=1` a user's Telegram groups come there as invitations until tackygram 0.7 is the stable one. Its plugins load on the released 5.1.2 too.
- **Openfire: uploads have no limit per account.** Only a file's 100 MiB; they are not in the account quota and nothing removes them. README, "Uploads", says how to give them a file system of their own.
- **Openfire: the guests' anonymous login is on only while our plugin fences them.** `make env MUX=1` turned it on because the plugin's file was there; a plugin that did not load would have left it open, without the fence, the proof of work or the limits. Now it is off at every start, the plugin turns it on last and off again when it stops (`plugin.anotherim.guests.on`, for an Openfire of one's own too: its README). Leave the guests' proof of work on: without it apps on libtacky 1.5.0-rc1 or older cannot log a guest in there.
- **Openfire: MUX knows a guest by the name Openfire gives it**, a UUID (`compose.openfire-mux.yaml`, `-anonymous-users`). Without that a guest who came into a room by its link in the way of an ordinary client became a member of it.
- **Fixed once started** (the owner, 2026-12-24). A choice that decides where data lies or who an address is cannot be changed once the deployment has started: `SERVER`, `ROOMS`, the database's place (`SQL_HOST`, `SQL_PORT`, `SQL_DATABASE`), a domain taken out of `MORE_DOMAINS`, `MODE`, a cluster's `UPLOAD_DIR`, and with MUX as the rooms a domain taken out of `ROOMS_DOMAINS`. `make env` refuses such a change before it writes anything, says what would be left behind and names the procedure, or that there is none yet. Another database, a move to a cluster and a domain taken out passed without a word before. Until the first `make up` everything may be changed (`state/<domain>/unstarted`, a new empty file, marks that); **a deployment made before counts as started**. `CONVERTED=1` once says the data was moved by hand (`ROOMS_CONVERTED=1` still does for the rooms). The parts on and off, images, ports, certificates, limits, `FEDERATION`, `PUBLIC_PUSH` and adding a domain stay free. `make show` lists both. The rooms' conversion and the import from other servers are written and not released: no text names a directory that is not here.
- **The server's image is named by its release's tag, never by `:latest`.** `make env` writes `IMAGE=<name>:<the tag>` into a new deployment, and a deployment keeps the image it names until another is given (it was set anew to the default at every `make env`). `make publish` pushes at a release tag alone, that one name; `:latest` stays the 0.1 line's, whose deployments an image of this line cannot start on. The tests ask for `IMAGE=` instead of falling back to `:latest`.
- With `ROOMS=mux` a new deployment's MUX is `mux:0.4.0-rc1`, a pre-release: these rooms are whole only with the 0.4 line, where an ordinary client can make one. `make env` says so. `MUX=1` beside the server's own rooms stays on `mux:0.3`. A deployment keeps the MUX image it names until another is given (it was set anew to the default at every `make env`), and one that is `ROOMS=mux` on an older image is told which makes rooms by joining possible.
- A deployment keeps apushd's image and the Telegram gateway's too until another is given, and `make env` and `make show` say for each image (the server's, apushd's, a part's) when this tree would take another than the deployment names, with the words that update it. **A `MUX=1` deployment still on `mux:0.2` or an older 0.3 should take `mux:0.3`: 0.3.3 was a security release.**
- Image defaults name their release lines, no `:latest` anywhere: MUX `mux:0.3` (0.3.3 now, a security release), the Telegram gateway `tackygram:0.6` (0.6.6 now), apushd `apushd:0.5` (0.5.3 now). `make update` brings a line's patches; a deployment that named `:latest` keeps it until another is given, and is told which image this tree would take.
- **`ROOMS=mux`: a room made by joining** (`ROOMS_BY_JOIN`). An ordinary client makes a room by entering an unused address only where MUX is told to allow it; the frame did not tell it. Now it does for a deployment made new with `ROOMS=mux` (`MUX_POLICY_CREATE_BY_PRESENCE` in MUX's env, from MUX 0.4.0 on; an older MUX ignores it). A deployment that had rooms of the server's own gets `ROOMS_BY_JOIN=0` until its old rooms are converted, and the operator turns it on.
- **matrigram's place.** `MATRIGRAM=1` is the Matrix gateway beside the server, with any of the three: the component `matrix.<domain>` with a secret of its own and no privilege, tcp 8448, one JSON file of configuration. It has no released image yet, so it is answered "not available yet" unless `MATRIGRAM_IMAGE=` names one. A deployment without it gets no new line. Not run: there is no build.
- **More reserved names, and a list of the deployment's own.** No client registers one of the 119 names of the file `reserved-names` (roles, the server's own voice, its services), where 0.1.1 had twelve; `state/<domain>/reserved-names` stands in its place when it is there. ejabberd by the ACL `role_names`, Prosody by the community module `mod_block_registrations`, Openfire by our plugin. Accounts that are there stay. Run live on each of the three with this list, a part of its names tried (README, "Reserved names").
- **ejabberd 26.12**, one release and one series of fourteen patches (`ejabberd/patches/`; `patches-master/` is gone) for the image, built from source at upstream's tag, and for the .debs, for ProcessOne's package. The base is the newest release from now on, not a commit of master. Its security fixes with it: a retraction from a chat's peer removes only that peer's messages, the archive of a password-protected room is its occupants', WebSocket streams have the stanza limits, and the rest of upstream's list. A cluster's distribution listens on the container's addresses as before (upstream's default is now the loopback) and its nodes share one key (`entrypoint.sh`).
- Upgrading a server on the .debs: README "Upgrading a .deb server from 26.09", `make test-deb-upgrade`. **Take `anonymous_username` out of `ejabberd.yml` first**: the option is gone (guests are named by digits alone) and ejabberd refuses the file with it. The packages are now versioned `26.12+<date>.<time>.<hash>`; `ejabberd-mod-apush` no longer needs `ejabberd-patch-captcha-pow`. The occupant ids of the rooms change once with 26.12 (.debs; the image had them already).
- `mod_tombstones` on SQL keeps its tombstones on a schema without `server_host` too (`sql_schema_multihost: false`, the default of ProcessOne's package): the upsert found no index there, so each removal logged "Tombstone for ... not kept" and the name stayed free.
- The rule that an invited account's own invitations ask for the CAPTCHA is an option now, `mod_invites`' `captcha_if_inviter_invited` (offered upstream, #4715): on in this repository's `ejabberd.yml`; **a server on the .debs adds the line after installing the new packages**.
- `mod_client_access` keeps the remembered clients in SQL where `default_db` is `sql`: those in Mnesia are copied at the first start and that table is dropped, so **a rollback starts with an empty list**. `db_type: mnesia`, set before that start, avoids it (the module's README).
- `mod_guests` knows the guests' names as digits alone; `anonymous_username`'s shapes are gone.
- `make modules SERVER=prosody`: our six Prosody modules as one package for a Prosody of your own, `prosody-modules-anotherim_<version>_all.deb` (Debian 13's 13.0.1 or packages.prosody.im's 13.0.9), with its checksum; it enables nothing (`prosody/MODULES.md`). A module without what it needs says so once in the log and does nothing. `mod_account_quota` works on SQLite too, `mod_guests`' sweep on every storage.
- **The Matrix gateway is switched off** (`mod_matrix_gw`; the owner, 2026-12-24): `make env MATRIX_GW=1` is refused, and `make env` on a deployment that had it on turns it off, saying so, with its signing key and its rows kept. What is written in the users' Matrix rooms meanwhile does not arrive. `mod_megolm` stays on, and the group rooms' Megolm channels with it. The module, its .deb and its rigs stay for now (`MATRIX_GW_TEST=1`, which the rigs set).
- **`MORE_DOMAINS`: more domains on one server** (ejabberd; for the migration that joins servers): `hosts` is a list, a module's names are its host's (`@HOST@`), each domain has its accounts and rooms; push (`push.<first>`, listed in every domain's service discovery), the guests and the administrator are the first domain's; uploads are one HTTP name, each further domain's service on the first's address with the domain after the path and a directory of its own; a zone a domain, `make check` and the certificate's names over all. The parts say that they serve the first domain. Prosody and Openfire refuse it. One domain is as before to the byte. `make test-domains`.
- `ROOMS=mux` with `MORE_DOMAINS`: one MUX a domain (`conference.<each>`, its own secret, store and container; `ROOMS_DOMAINS` names the domains that have one, the first always; voice and guests with the first domain's alone).
- `mod_account_quota` asks the access rule `quota`: a file `state/<domain>/quota-exempt.yml` (the ACL `quota_exempt`) names the accounts it is not for; without the file, everybody as before.
- **`ROOMS=mux`: the group rooms in place of the server's own** (the owner, 2026-12-24): MUX is `conference.<domain>`, the server's `mod_muc` (Prosody's `muc`) is not loaded and there is no `mux.<domain>`; it implies `MUX=1`. Meant for MUX 0.4.0 on, where an ordinary client can make a room; `make env` says so. On ejabberd, Prosody and Openfire. A change of `ROOMS` on a deployment there is leaves its rooms behind and is refused once the deployment has started (the conversion is written, not released yet), unless `ROOMS_CONVERTED=1`. `ROOMS=muc`, the default, is today's to the byte. `make test-rooms`.
- **A deployment is chosen, part by part** (the owner, 2026-12-24): `make env` is a frame that reads descriptions. A server is `<server>/server` with its hooks, a part `components/<name>/component` with its hooks, and adding one is adding a directory (`docs/components.md`). New choices: `PROTOCOLS` (`xmpp`; `imap`: the Delta Chat gateway, not mail hosting; `matrix`, which nothing serves while the Matrix gateway is switched off), which turns the parts on and off beside their own switches, and `FEDERATION` (`on`, `off`, or a list of domains with their subdomains; ejabberd all three, Prosody on and off; `make test-federation`). `make show` prints what there is to choose and what a deployment is. `make check` compares the records, ports and certificate a deployment needs with what is there, asking DNS and the deployment alone. An existing `state/<domain>/` goes on unchanged, byte for byte (`make test-compat`); every variable and target of before is as it was.
- **Prosody is officially supported beside ejabberd**: `make env SERVER=prosody` makes a deployment of Prosody 13.0.9 (`make image SERVER=prosody`, the image `anotherim-server-prosody`), then the same `make up`, `down`, `logs`, `status`, `dns`, `certs-selfsigned`. With `mod_apush` and apushd, SASL2, Bind 2 and FAST, PostgreSQL bundled or yours, `CERTS=acme` (lego beside it), uploads, the bytestreams proxy, the account quota, rooms with archive and moderation, TURN (eturnal beside it), MUX with its guests, the Telegram and Delta Chat gateways with their privileges. Registration is by invitation only. What only ejabberd has (a cluster, the Matrix gateway, the proof of work for registration, CAPTCHA rooms, MUC/Sub) is in README "What each server has"; the settings of those are refused. The image is stock Prosody plus modules. `SERVER=ejabberd` is the default and nothing changes for a deployment there is; there is no migration between the two. `make test-prosody`.
- `prosody/mod_guests`, three faults a review found, on somebody's own Prosody above all: a guest is counted against `guests_max` when it binds, not when it logs in (a thousand anonymous logins that dropped their connection closed the door to every guest until a restart); another host's own anonymous logins (`authentication = "anonymous"`, a Jitsi Meet's guests) go on as before with the module loaded, where each failed with a traceback, and unloading puts Prosody's own back; the sweep at a start removes only the guests the module wrote down (the store `guests`) each read back from it first and none when it does not answer, where it could take the data of an account made by hand under a name of sixteen digits or more. **Guests left by an older version's crash are not swept by this one.** The module has tests of its own now, run by the image's build.
- `prosody/mod_guests`, after a second reading: it registers nothing for the whole server any more, so another host's or another module's anonymous logins (Jitsi Meet's, which want a token) are theirs alone in whatever order they load, and unloading has nothing to put back; a guest's name is drawn once, where a backend that says yes to every name (OAuth, Dovecot) held the whole server in a loop at the first guest; a login that has not bound a resource within a minute is closed and what it left is removed (over SASL2 the client's row stayed for good); `guests_max` is looked at again at the bind; unloading the module ends the guests that are in, and a reload keeps them.
- `prosody/mod_account_quota` counts an account's own client's publish to its own nodes alone: a publish from another server no longer costs the storage's sums before it is refused.
- `prosody/mod_apush` names the kind (`apushKind`) on every publish that is not a message, for a registration without a device key too: a call (`voip`, with the placeholder body as before) and a wake-up (`wake`) had no field of ours there, and apushd 0.6 takes such a publish for a stock module's (a message if it has a body, else a wake-up held with others).
- `prosody/mod_apush` opens a MUC/Sub wrapper: a member of a group room (MUX) with no session in it is rung for the room's messages (mentions only, mutes and the sender's own copy as for any room message; a wrapper is taken from a room's bare address alone). Before, another.im's app was the one registration that stayed silent there. README, "How they differ": on Prosody take `ROOMS=mux` for rooms that ring.
- `prosody/mod_apush`: a call for a registration without a device key goes out as a message (the placeholder body); it was a wake, which rings no phone.
- `prosody/mod_apush`: an iPhone's second registration, PushKit's (calls alone), beside its alerts' in one session: a call to a closed app rings, at the server's own apushd (another server's public path sends no PushKit).
- `tls-sync.sh` (MUX's and the Telegram gateway's copy of the certificate) looks every 10 seconds until there is a certificate: with `CERTS=acme` and a new deployment the first copy came an hour after the start.
- **`prosody/mod_apush`: mod_apush for Prosody 13** (a tester, 2026-12-22: Prosody's mod_cloud_notify woke his phone for every stanza, "1 new message" each). A module beside Prosody's own `mod_cloud_notify` that decides each push of an another.im registration as `mod_apush` does here: no push for receipts, chat states, markers, corrections, reactions, retractions, OMEMO 2 signals; mutes, mentions-only and quiet rooms; the summary sealed to the device's key (pure Lua X25519 and AES-256-GCM over Prosody's util.crypto) with the roster name or bookmark, the count, ids and the collapse tag; one push per message, the push window, the grace period, read and call-end pushes, and a push for what a session does not acknowledge within 5 s (Prosody 13's mod_smacks reports one per 30 s ack request). Its accounts' apps register through `push.<domain>`'s public path, which passes the sealed summary (apushd 0.5 on); the account's disco#info names `https://ns.another.im/push/apush/0` for them (libtacky 1.4.3). Install: its README. `make test-prosody-apush` (tests/prosody-apush.sh) on the push-public rig; `push-public/prosody-typical.cfg.lua` now builds `modules_enabled` before assigning it (Prosody 13 keeps a copy, so `PROSODY_PUSH_EXTENSIONS=1` never loaded the extensions) and `PROSODY_APUSH=1` loads the module.

- **A ping no longer cuts an in-band registration** (issue #6): Gajim pings the stream some 29 s after the registration form, while its user still has the proof of work solved on the web page, and ejabberd ended the stream with `not-authorized`. Once a client has asked for the form, `mod_tombstones` (our module that already watches in-band registration) answers its ping to the server. Any other stanza before authentication still ends the stream, and `negotiation_timeout` (120 s from the connection) still bounds it, pings or not. **The .deb on a server: ejabberd-mod-tombstones.**
- **`mod_apush`: pushes made while apushd is not connected are held, not lost** (push review 2026-12-22, M4): an apush registration's message (the latest per chat, up to `deferred_max`) or XEP-0353 call (up to 60 s) is sent once `push.<domain>` is connected again, unless it was read, muted or ended meanwhile or the app is open. **The .deb on a server: restart ejabberd, nothing to configure.**
- `mod_apush`: a summary's name and nick are cut to 128 characters and a message, archive or call id over 128 bytes is left out, and a summary past apushd's limit still is not pushed, so no sender can make apushd drop the envelope and push "New message" with nothing in it (M3).
- `mod_apush`: a read position or a `<displayed/>` marker for a message older than the newest pushed reads the chat up to that message, not "now", and keeps the newer notices; another server's room's non-numeric ids are compared by push order (ML1, ML2).
- **`mod_apush`: the grace period is per chat** (the owner, 2026-12-14: while he chatted on the laptop the phone got no push for 14 minutes, then a burst of stale ones). Reading, writing or typing in a chat on one device holds that chat's pushes to the others; a message of any other chat is pushed at once (the window, mute and mentions rules as before). A XEP-0352 `<active/>` holds only the chat that session last read, wrote or typed in, none before. A deferred push whose message is older than the new `deferred_max` (seconds, 120) when the grace period ends is dropped. **The .deb on a server: nothing to do; `deferred_max` is optional.**
- **PostgreSQL for everything that lasts** (`default_db: sql`, `sql_type: pgsql`, `auth_method: sql`): accounts, rosters, the archive, PEP, rooms, push registrations, FAST tokens, invitations, tombstones; mnesia keeps only RAM state (`default_ram_db: mnesia`). SQLite and the mnesia single mode are gone from the image. `make env` adds a bundled PostgreSQL 17 (`compose.postgres.yaml`, its volume `postgres`, password generated into `secrets.env`), or uses yours with `SQL_HOST` (`SQL_PORT`, `SQL_DATABASE`, `SQL_USER`, `SQL_PASSWORD`, `SQL_SSL`; `make pg-schema` prepares it); `SQL_POOL` per node (10). The entry point waits for PostgreSQL before ejabberd starts. `ejabberd/sql/*.sql` (but migrations) is applied to a fresh database. **An image deployment: `make env` before `make up`; its old mnesia/SQLite data moves by `ejabberdctl export2sql` (README "PostgreSQL"), not automatically.** The tests run on PostgreSQL (a `$NAME-pg` sidecar, or the compose service).
- **A cluster**: `make env MODE=cluster NODE=<private IPv4> [SEED=<first node>] UPLOAD_DIR=<shared dir>` makes this host one node of several on one PostgreSQL (`compose.cluster.yaml`): `ejabberd@<NODE>`, the distribution on one port (`ERL_DIST_PORT`, 4370; no epmd) and the component listeners published on the private address (`COMPONENT_LISTEN`), the shared cookie `ERLANG_COOKIE` in `secrets.env`, a node with a `SEED` joins its cluster at start once, `make leave`, `make status` lists the cluster, `make dns NODES=...` gives one SRV target per node; `CERTS=acme` is refused there. The image's ejabberdctl.cfg raises Erlang's ports (1048576) and processes (2000000) and adds `+zhft 10000 +sbwt none`; compose's `nofile` is `NOFILE` (524288). `make test-cluster`: three nodes on one host (README "Modes and cluster").
- **The Matrix gateway on SQL and in a cluster** (`mod_matrix_gw`, `MATRIX_GW=1`; the module's README, "What the gateway keeps" and "In a cluster"): everything it keeps (rooms and their events, aliases, files, keys, sent events, delayed events, avatars) is rows of one SQL table, `matrix_gw`, made at start (and in `ejabberd/sql/modules.sql`); an older gateway's Mnesia tables are copied in at the first start and deleted there. It needs SQL now (`sql_type`, as the image and production have). On several nodes a room is one process cluster-wide, a node's rooms come back on another when it goes down, one connection per Matrix server, delayed events fire once, a remote file is fetched once. **The .deb on a server: nothing to do but the upgrade; the first start copies the tables (its log says how many rows).**
- `mod_guests`: the start-up sweep finds a crashed guest's leftovers in the SQL tables too (rosters, private storage, vCards, last activity), not only in mnesia's; on PostgreSQL it asks only for guest-shaped names.
- Nodes started at once on an empty PostgreSQL no longer race making the tables (one stopped with `relation ... already exists`): `ejabberd-sql-schema-lock.patch` (image and `ejabberd-patch-captcha-pow`, which now diverts `ejabberd_sql_schema` too, thirty-four files) has ejabberd's schema updates take an advisory lock, as `mod_apush`, `mod_client_access` and `mod_tombstones` do for their tables. The cluster's nodes may start together (README "Modes and cluster").
- `mod_tombstones`: a tombstoned name registered through an invitation on SQL is answered with the conflict "used before" again, not not-allowed.
- `make test-ping` expects mod_stream_mgmt's 60-second `ack_timeout` (the configuration's since 2026-10-29), not 15.
- Removed: the people directory component (`people.<domain>`): `directory/` (the component, its suites, `docs/directory-0.md`, its image), `compose.directory.yaml`, `make directory-image`, `directory-publish`, `directory-import`, `directory-test`, `make env`'s `DIRECTORY*` settings and its component listener on 5352 (`PEOPLE_COMPONENT`). No standard or interop gain justified carrying it; one non-standard part less. Upgrade: `make env` (same settings) drops `compose.directory.yaml` from `compose.env` and the `PEOPLE_COMPONENT` map from `secrets.env`; `make up` with `--remove-orphans` (or `docker rm`) removes a running directory container, and `state/<domain>/directory/` and the `directory` volume may be deleted. Clients keep XEP-0055 search for any directory that offers it.
- Added, commented out: stock `mod_vcard` search (XEP-0055 on `vjud.<domain>`, optionally LDAP-backed with `ldap_search_fields`) in `ejabberd.yml` for organisations that want a name directory. Off by default: it is not opt-in, lists every account with a vCard name and is searchable over federation (README.md, "User directory").
- Removed: the UnifiedPush gateway (the owner, 2026-12-12: not needed): `UP_GATEWAY*` at `make env`, `compose.up-gateway.yaml`, `make test-up-gateway`, `docs/up-gateway.md`, `up.<domain>` in apushd's settings and on the push component listener. A deployment made with `UP_GATEWAY=1` needs only `make env` (same settings, the `UP_GATEWAY*` lines are dropped) and `make up`; the operator may delete `apushd/up.key`, the volume `apushd-up`, the `up` DNS records, the TLS proxy to 8091 and the `up.<domain>` entry of `EJABBERD_MACRO_PUSH_COMPONENT` in `secrets.env`. Apps using a UnifiedPush distributor (ntfy) as their push target through apushd are not affected.
- `mod_apush`: the notification hints are one namespace, `https://ns.another.im/hints/0` (`<silent/>`, `<no-push/>`; disco `https://ns.another.im/hints/0#sealed-signals`). The old names (`silent/0`, `push-hint/0`, `push/sealed-signals/0`) are still read and advertised for one release, then removed.
- Issue #7 (a contact's new avatar missed by a client that was offline when it changed) is fixed since 0.1.0 (`mod_pubsub`, upstream's c1119a136); `pep_last_items_tests` (eunit, image and .debs) now runs the contact's session through the user's probe and presence in both orders.

## 0.1.1 — 2026-12-24

- **The administrator's name was for the taking.** The ACL `admin` was the name `admin` alone, and nothing kept a client from registering it: on a server whose operator had not yet made the account (`ejabberdctl register admin <domain> <password>`, a step the README names for later), the first stranger to register `admin` in band was the administrator, with the ad-hoc administration commands (XEP-0133) over plain XMPP from outside: any account's password, its removal, the node's restart and shutdown. Shown on the published 0.1.0 image. Now the ACL is `admin@<domain>`, the whole address, and the access rule `register` refuses the names of a role (`admin`, `administrator`, `root`, `sysadmin`, `sysop`, `support`, `abuse`, `security`, `postmaster`, `hostmaster`, `webmaster`, `noc`) to in-band registration and to an invitation's, which go through that rule; `ejabberdctl register` still makes them. `make test-admin-name` (tests/admin-name.sh, 26 checks).
- **For a deployment made with an older image**: pull the image of the 0.1 line (`IMAGE=...:0.1` in `compose.env`, or `:latest`, which is that line's still; `make up` alone fetches no newer one) and `make up`; nothing in `state/` changes, and an administrator called `admin@<domain>` stays one. Make sure the account is yours: `ejabberdctl register admin <domain> <password>`; if it exists and you did not make it, `ejabberdctl change_password admin <domain> <password>`, `ejabberdctl kick_user admin <domain>`, and look in the log for other accounts whose passwords were changed: give those users new ones (README, "The admin").

## 0.1.0 — 2026-12-12

The minimized server: ejabberd upstream master 2897ef11a (26.09.196) with nine patches (the 26.09 .debs: twenty-one),
six modules of ours (`mod_apush`, `mod_client_access`, `mod_guests`, `mod_tombstones`, `mod_megolm`,
`mod_account_quota`) and the Matrix gateway fork. Gone since v2026.11.07: `mod_asip`, `mod_schedule`,
`mod_component_iq`, `mod_s3_upload`, `mod_pep_quota` (now `mod_account_quota`), the urn:tacky names, MUX's old name,
the gateway's stale upstream patch series and about 1,500 lines of docs. Hardened after an audit of what stays: a
guest cannot have a room relay for it, TURN relays to no private address, every component has a listener and a
secret of its own, federation has a stanza limit. **A compose deployment: `make env` (same settings) before `make up`**
(new component secrets and ports).

- ejabberd.yml: the access rule `local`, which no option names (the ACL `local` stays), is gone; no behaviour change.
- `mod_apush` no longer looks for `mod_schedule`'s release marker (`tacky_scheduled`), which nothing sets any more; its own namespaces are plain names, not one-element lists.
- `mod_guests` no longer names `mod_schedule`'s namespace: with the module gone, a guest's schedule iq to the domain is refused by the domain allow-list as any unknown iq; `make test-guests` drops its schedule probes.
- Removed: `mod_asip` (the SIP phone gateway), `mod_schedule` (server-side scheduled messages) and `mod_component_iq` (the owner, 2026-12-12: ship less). Their sources, eunit suites and coverage lines, the image's beams, the packages `ejabberd-mod-asip`, `ejabberd-mod-schedule` and `ejabberd-mod-component-iq` (`make module-deb` builds eight .debs now), their ejabberd.yml blocks (the commented-out `ejabberd_sip` listener and `mod_asip`, `mod_schedule`, `mod_component_iq`) and `make test-sip`, `make test-schedule` and `make test-cluster` (which tested `mod_schedule` on two nodes) are gone. `mod_component_iq` is redundant beside the patched `mod_privilege` (processone/ejabberd#4651, in `ejabberd-patch-captcha-pow` and upstream's master). The domain no longer advertises `https://ns.another.im/schedule/0`; held messages in the `schedule` table are not sent (the table stays in Mnesia, unused). Nothing else changes. On a server with the .debs: take `mod_asip`, `mod_schedule` and `mod_component_iq` (and an `ejabberd_sip` listener) out of `/opt/ejabberd/conf/ejabberd.yml`, `ejabberdctl reload_config` (or restart ejabberd), then `apt remove ejabberd-mod-asip ejabberd-mod-schedule ejabberd-mod-component-iq`.
- ejabberd.yml: dead and default-valued lines removed, no behaviour change: the `c2s` rule (its ACL `blocked` was never defined) and its listeners' `access`, the unused rules `trusted_network` and `delta_gateway`, the components' `access: all` and the push listener's `global_routes: false`, TURN's `auth_type`/`auth_realm` (S1).
- Federation (5269): a stanza over 512 KiB is refused and each incoming s2s connection is shaped to 100 kB/s (`s2s_shaper`, `fast`), as stock ejabberd sets it; both were unlimited (M3).
- TURN no longer relays to loopback, private, shared (100.64/10) or link-local peers (`turn_blacklist` on both 3478 listeners): any account's credentials could reach the container's own services, the host's LAN and cloud metadata (H1). A LAN-only deployment whose clients sit in those ranges removes its range there.
- `mod_guests`: an IPv4 guest on a `::` listener (IPv4-mapped) counts against `max_logins_per_ip` by its own address; all of them shared one bucket before (A2-2).
- `mod_guests`: a guest can no longer have a room relay its text to any JID: a message with a `muc#user` mediated invite or decline (or a `muc#user` the codec cannot read) and a MucSub subscribe naming another JID are refused `not-allowed` (A2-1).
- Removed: `ejabberd/modules/mod_matrix_gw/upstream/`, a stale patch series of the Matrix gateway fork that nothing built or tested; its upstream form is processone/ejabberd PR #4672.
- `make test-matrix-deb` no longer runs the Matrix rig on the image with the package (`IMAGE=`): it copied 26.09's beams into a path the master image lacks and could not pass since 2026-11-30. The package on ProcessOne's 26.09-1 and its federation version are checked as before.
- Removed: MUX's old name, kept for one release after the 2026-11-23 rename: `make env` no longer reads it, migrates its `secrets.env` component line or writes its lines into `state/<domain>/mux/env`.
- `state/<domain>/` is 0700 (`make env`, `make certs-selfsigned`), so the TLS key in `certs/`, readable by everyone for ejabberd's uid 9000, is no other host user's to read (audit A1 L1); the containers reach their files through their mounts and do not need the directory.
- `make env`: the Telegram gateway's master key and the Delta Chat DKIM key are made under a temporary name and get their final one only once handed to the container's user, so a run that stopped half-way (the hand-over container failing) is redone by the next one instead of leaving a key the gateway cannot read, or no `dkim.txt` for `make dns` (audit A1 L5).
- `make env` keeps every setting it is not given (audit A1 M5): `CERTS`, the parts (`TACKYGRAM`, `DELTAGRAM`, `DIRECTORY`, `MUX`, `MATRIX_GW`, `UP_GATEWAY`, read from `compose.env`'s file list, so existing deployments need nothing), `POW_DIFFICULTY`, `REGISTRATION_TIMEOUT`, `UPLOAD_URL`, `ACME_URL`, `ANONYMOUS_POW` and `MUX_WEB`, as `PUBLIC_PUSH` and the gateways' settings already were. A re-run with only `DOMAIN` and `IP` no longer drops ACME renewal, a gateway or the guests. Turning a part off is now `PART=0` (`MUX=0`); leaving it out keeps it.
- Security (audit A1 H2): every component has a listener and a secret of its own, so apushd, the directory or a gateway can no longer connect as, or send as, `telegram.<domain>` or `delta.<domain>` and use their XEP-0356 privileges. apushd stays on 5347 with its secret (`push.<domain>`, `up.<domain>`), MUX on 5348; the Telegram gateway moves to 5350, the Delta Chat gateway to 5351, the people directory to 5352, each with a new secret. Upgrade: `make env` (same settings) adds the maps to `secrets.env` and rewrites the gateways' and the directory's env, then `make up`.
- The people directory takes a listing as XEP-0077 registration (`jabber:iq:register`, advertised): a get answers the form (name, phone, code; `<registered/>` and the current values once listed), a submitted form lists under the same rules and rates as before, `<remove/>` unlists; a value it does not take is `not-acceptable`. Any client that registers with services (Gajim, Psi) can list a user, and libtacky from 1.3.11 lists this way. The `https://ns.another.im/directory/0` `<listing/>`/`<unlist/>` iqs and feature are deprecated, answered for one release for libtacky 1.3.10 and older (`directory/docs/directory-0.md`).
- `mod_apush` drops two more names of ours: libtacky's own `https://ns.another.im/poll/0` (a `<vote/>` is no longer taken as quiet, nor a correction carrying its `<poll/>` as a close that pushes; polls are `urn:fluux:poll:0` since libtacky 1.2.0 and vote by XEP-0444 reactions, which stay quiet) and the Matrix gateway's `https://ns.another.im/matrix-e2e/0`. A Matrix call invite is now read where the gateway sends it, the `https://ns.another.im/megolm/0` `<event type='m.call.invite'/>` (mod_matrix_gw_call); master read only the old name, so a Matrix call rang as a plain message or not at all.
- `mod_pubsub`, two of upstream's fixes (in the image and in `ejabberd-patch-captcha-pow`, which now diverts `mod_pubsub` too, thirty-two files): a user's last PEP items reach a local contact that comes online (c1119a136: they went with the contact's probe, before its caps were known, and were dropped with a big roster; Conversations then missed OMEMO keys), and `ignore_pep_from_offline` works again for local contacts; the last item of a node a user is subscribed to explicitly comes from the owner's bare JID, not the pubsub service (a816495f8). README "Patched ejabberd".
- Removed: `mod_s3_upload` (the owner, 2026-12-12). XEP-0363 is the release's own `mod_http_upload` now: ejabberd keeps the files in the new volume `uploads` (`/opt/ejabberd/upload`) and serves the slots' URLs itself, under `UPLOAD_URL` as before (`https://upload.<domain>/files/`), from a new plain-HTTP listener on 5445 that compose publishes on the host's loopback (`UPLOAD_PORT`) for the operator's TLS proxy, as the UnifiedPush gateway's endpoints are; also `/files` on 5443 for a deployment without one. 100 MiB, the same access rule `upload`, CORS for any origin, an account's files deleted with it; the path names a SHA-1 of the uploader's JID. No S3 store, key (`EJABBERD_MACRO_S3_*` in `secrets.env` are no longer read; remove them) or lifecycle rule any more; files already in a bucket stay there and their links keep working while the bucket does. `make dns` lists `upload`'s A/AAAA. The Matrix gateway's `upload_url` defaults to `mod_http_upload`'s `get_url`/`put_url`. `make test-login` puts and reads a file. README "Uploads".
- `mod_account_quota` (new, in the image and as the package `ejabberd-mod-account-quota`; it replaces `mod_pep_quota` of this same unreleased round and keeps its PEP check): one storage quota per account, `limit` 128 MiB by default (ejabberd.yml sets it), over what the server keeps for it -- PEP, the vCard, private storage, the offline spool and the message archive (`mod_mam` on SQL), not uploads. Soft (the owner, 2026-12-12): every `cleanup_interval` (1 h) an account past the limit loses its oldest archived messages until it is within it again; PEP, the vCard, private storage and the spool are never deleted. A PEP publish that would take PEP + vCard + private storage past the limit is refused with `<resource-constraint/>` (type wait) before it is stored; the archive and the spool never cause a refusal. The archive is measured by the database (`octet_length` of the `xml` column, one aggregate per page of `cleanup_batch` accounts on the `(server_host, username, timestamp)` index) and trimmed in pages of `delete_batch` rows. `ejabberdctl account_quota_usage USER HOST`, `account_quota_cleanup`, `account_quota_cleanup_account USER HOST`. One PEP item stays at most `mod_pubsub`'s 250000 bytes (saved GIFs and apps above it go as several items or by upload). ejabberd.yml also sets `mod_pubsub`'s `max_items_node` to 10000 (was ejabberd's 1000), so that the nodes the apps grow do not drop their oldest items below the quota. Nothing to migrate: an account already past the limit loses its oldest history at the first cleanup. README "What the server does", `ejabberd/modules/mod_account_quota/README.md`; `make test-account-quota` tests it live.
- `mod_apush`: a notice no longer stays on a phone for a chat read on another device (the owner, 2026-12-08, since the grace period went to 120 s and deferred its pushes). A message push that goes late -- not acknowledged, picked as a session goes pending, deferred by the grace period -- is not sent for a message the user read or wrote the chat after it came (its read push had gone before it, or none); and the account's own XEP-0490 read position reaches a session that is XEP-0352 inactive at once instead of waiting in `mod_client_state`'s PEP queue, so a device that keeps its session (Android's "Stay connected"; a hidden desktop) hears a room read elsewhere. No option changes.
- Removed: the urn:tacky:* names, deprecated since 2026-11-21 (the owner's ruling of 2026-12-07: no own namespaces but `https://ns.another.im/`). `mod_apush`, `mod_schedule`, `mod_client_access`, `mod_guests`, the Matrix gateway (`mod_matrix_gw_ns` gone) and the people directory read, advertise, answer and send the `https://ns.another.im/` names alone. Clients on libtacky 1.2.x / app 0.8.x lose here: push hints, quiet and sealed-signal handling and the poll and live-location kinds in pushes, scheduled messages, the client-access extension elements, the gateway's MatrixRTC iq, the directory's listing iq (and, with apushd's own branch, the Web Push key, FCM module and register command). apushd's register secret keeps its HMAC label `urn:tacky:push:register:0`, a crypto label never sent.
- An optional UnifiedPush gateway over XMPP (`UP_GATEWAY=1` at `make env`, off by default), as Conversations has `up.conversations.im`: apushd's second component `up.<domain>`, for Conversations, Monocles and Cheogram as UnifiedPush distributors (`http://gultsch.de/xmpp/drafts/unified-push`), and its endpoints `https://up.<domain>/push/<token>` behind the operator's TLS proxy (`compose.up-gateway.yaml` publishes 127.0.0.1:8091, `UP_GATEWAY_PORT`; `UP_GATEWAY_URL`). This server's accounts only unless `UP_GATEWAY_OPEN=1` (federation; `UP_GATEWAY_DENY`). Sealed tokens (`apushd/up.key`), 4096 bytes, a rate per endpoint, nothing of a push kept, the revocations in the volume `apushd-up`. `make dns` lists `up`, `make test-up-gateway` tests it end to end; README "UnifiedPush gateway", `docs/up-gateway.md`. Needs an apushd with the gateway (apushd `feat/up-gateway`).
- Fixes from the final review FR13:
  - The Megolm key claim (`mod_megolm`) no longer lets anyone empty a device's pool of one-time keys between its connects (S1). A pool key of one device goes to one claimer at most `keys_per_claimer` times an hour (new, 3) and to all claimers at most `keys_per_hour` times an hour (new, 25, half the fifty a device keeps); `keys_per_minute` is now 20 a minute per account (was 100). A remote server's accounts count as one claimer, the server. Past any budget the device's fallback key is answered, as before. The counters are per node (S8, documented).
  - The claim and the gateway's key answers read the `megolm/0` and `#otk` nodes only when their access model is open, as megolm/0 asks (S6): a node left at PEP's default is no device to strangers or the federation.
  - The Matrix gateway answers `/user/keys/query` for at most 1000 users at a time, and counts the users asked by it and by `/user/devices`, 5000 a minute per origin and 20000 in all (S3).
  - A kick or a ban takes away a CAPTCHA pass in the .debs as well (`ejabberd-muc-captcha-kick.patch`, upstream's 715e21bc1; S2). A room records passes only when it is captcha-protected, and keeps at most 10000 of them (`ejabberd-muc-captcha-pass-bound.patch`, both sets; S4).
  - The image's ejabberd.yml: `oauth_access` allows the admin alone (S7), and `mod_invites` has `max_invites: 10` (S9; prod already sets it).
  - One hop for invitations (S9, the owner's ruling; `ejabberd-invite-preauth-captcha.patch`, both sets): a token stands in for the proof of work only when its inviter did not register through an invitation itself. An invited account's invitations still work, but the accounts they make solve the proof of work.
- The image is upstream ejabberd's master at a pinned commit (8dabd0932, 26.09.179), built from source with the patches master does not have yet (`ejabberd/patches-master/`: a subscribe's CAPTCHA solve for the grace period, the resumption wait, XEP-0191's `<blocked/>`, no archive or carbon of a blocked message, the members-only room, the web proof of work, the invitation without a CAPTCHA); the challenges' proof of work, the room CAPTCHA's grace period, the MUC/Sub subscribe, mod_privilege, SASL ANONYMOUS and SASL2 for anonymous logins are upstream's own there, and so are the PEP events of a contact approved last (mod_caps, #4663, in place of the roster probe) and the guests' ACL (`anonymous_user: true`, #4670, in place of the anonymous_username option: the image's guests have upstream's names, digits alone, and compose.mux.yaml's `-anonymous-users` is `^[0-9]{16,}$`). The release lives in `/opt/ejabberd-26.09.179`. The .debs are unchanged: ProcessOne's 26.09-1 with `ejabberd/patches/`, built by `ejabberd/deb.Dockerfile`.
- The proof of work solved in a web browser (`ejabberd-captcha-pow-web.patch`, in `ejabberd-patch-captcha-pow` and the image): a client that cannot compute `captcha_pow` in band opens the challenge's page `/captcha/<id>` (linked from the message's body and OOB and from the challenge's and the registration form's instructions), where the page's script solves it and shows the answer to paste into the client's field, or sends it for a room join or a stranger's subscription request; `mod_register_web` with `captcha_pow` alone registers through the same proof of work (before, it registered with no CAPTCHA at all). The image serves `/captcha` on 5443.
- An invitation registers in band with no CAPTCHA (`ejabberd-invite-preauth-captcha.patch`, in `ejabberd-patch-captcha-pow` and the image): with a valid, unused XEP-0401/XEP-0445 token on the stream, `mod_register`'s form is the plain username and password and `mod_invites` takes the submit without the proof of work, so Conversations registers from an invitation link (`xmpp:<domain>?register;preauth=<token>`). A token used or expired meanwhile is refused at the submit. The patch package diverts one file more (`mod_invites_register`, thirty-two).
- Dropped `xmpp-scram-gs2-y.patch` from both patch sets (`ejabberd-patch-captcha-pow` and the image): SCRAM without -PLUS refuses the gs2 flag `y` on a WebSocket again, as upstream does. Taking it there weakened channel binding for the whole server: a man in the middle holding a certificate the client accepts strips -PLUS on 5222, the client that can bind says `y`, and the proxy relays the exchange to the WebSocket listener, which had no binding to check and took it (processone/xmpp#123, closed). A client sends `n` where it is offered no -PLUS (libtacky does over WebSocket). The patch package diverts thirty-one files now: on upgrade its postinst gives `xmpp_sasl_scram.beam` back to the release and drops that diversion.
