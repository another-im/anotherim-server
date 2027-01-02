# What was run, and how much of it is ours

The tests behind each row are in [tests.md](tests.md).

## The runs

Checks passed / failed, with Podman. Bold: the whole suite of that part. Without a mark: on this release's images and with its parts, on
2 January 2027 (the ids of the images begin with `234f23c9016a` for ejabberd, `e92135aff82e` for Prosody and `fefa547d55d1` for Openfire).
(5): on 30 December 2026 with 2026.12-10, not run again for this release. (4): on 28 and 29 December with 2026.12-9, in rows where no
part that changed since takes part, not run again. (2): on an earlier release; what changed since is in [CHANGELOG.md](../CHANGELOG.md).
(1): with a stand-in for the phone, not the ntfy app. (3): the part's own tests, for its rc9, 30 December, on the servers of 2026.12-9.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** | **125/0** | **170/0** |
| the proof of work before a registration, an invitation and a room | **64/0** (5) | **62/0** (5) | **62/0** |
| a picture in place of the proof (`CAPTCHA_TYPE=image`) | **30/0** (4) | **30/0** (4) | **30/0** |
| who may register, by each way | **37/0** | **38/0** | **35/0** |
| a login token given in the second the password was set | **3/0** (4) | **3/0** (4) | **3/0** |
| what a gateway sends in somebody's name: on their devices and in the archive | **5/0** (4) | **6/0** (4) | **6/0** |
| an account deleted, by the person and by the operator | **19/0** (4) | **19/0** (4) | **17/0** |
| a deleted account's name given to somebody else | **34/0** | **42/0** | **37/0** |
| the space for messages, and what people are told about it | **14/0** (4) | **14/0** (4) | **14/0** |
| pushes | **101/0** | in the first row | **53/0** |
| pushes by fpush, Monal's (`PUSH_SERVICE=fpush`) | **68/0** | **68/0** | **65/0** |
| pushes by ntfy (`WITH_NTFY=yes`) (1) | **46/0** | **47/0** | **46/0** |
| MUX as the rooms (`WITH_MUX=yes`), and its pushes | **37/0**, **43/0** | **35/0**, **28/0** | **34/0** |
| MUX as the rooms, with Telegram | **42/0** | in the first row | in the first row |
| LiveKit for the calls (`WITH_LIVEKIT=yes`), two devices of our own in a voice channel | **44/0** | **41/0** | **41/0** |
| encrypted channels of MUX (Megolm), our library's devices | **40/0** | - | - |
| the Matrix gateway (`WITH_MATRIX=yes`) beside a real Synapse | **22/0** | **22/0** | **22/0** |
| the Matrix gateway in a cluster, its node killed and stopped | **20/0** | - | - |
| guests | **65/0** | in the first row | in the first row |
| signing in; the limit on failed logins; the reserved names; the admin API | **73/0**, **12/0**, **31/0**, **16/0** (4) | - | - |
| messages for somebody signed out; the parts' copy of the certificate | **5/0**, **17/0** (4) | - | - |
| the list of signed-in devices, putting one out; a deleted name is not given again; the space of one account | **28/0**, **17/0**, **21/0** (4) | - | - |
| the limit on files, deleting them | **70/0** (4) | **66/0** (4) | **64/0** |
| files in an S3 store (`UPLOAD_STORE=s3`) | **67/0** (4) | **65/0** (4) | **65/0** |
| the limit on a message's size: the server's rooms, MUX's | **69/0** (4), **75/0** | **67/0** (4), **73/0** | **66/0**, **72/0** |
| the web client 1.5.0 in Chromium | **24/0** | **24/0** | **22/0** |
| each container killed, every part comes back (without mail; on ejabberd with the sign-on) | **110/0** | **116/0** | **116/0** |
| update from 2026.12-10, and back | **39/0** | **40/0** | **50/0** |
| update from 2026.12-10 with tackygram 0.6.6 to 0.7, on a bookmarks node another app made small: the groups bookmarked, nothing asked again, no invitation | **8/0** | **8/0** | **9/0** |
| parts turned on and off on a running server | **35/0** | **36/0** | **35/0** |
| PostgreSQL goes away, falls silent, and comes back | **15/0** (4) | **21/0** (4) | **12/0** |
| messages to and from another server: open, a list, off | **19/0** (4) | **15/0** (4) | **6/0** (5) |
| a message sent while the server stops | **15/0** (4) | - | **6/0** |
| a client signs in with the name of a session that is still there | - | - | 18,944 times, 0 without an answer, 0 shown offline, 0 old seats left in a room (5) |
| each of our modules by itself, on the server as its authors release it | **147/0** (4) | **300/0** (4) | - |
| the push plugin alone on a released Openfire, on its four databases | - | - | **168/0** |
| following a room without being in it (MUC/Sub) | **38/0** (4) | **41/0** (4) | **46/0** |
| `TLS_CERTS=acme`, against a test authority | **9/0** | - | - |
| several domains | **66/0** | - | - |
| a cluster: three nodes, three hosts | **114/0** (5), **52/0** (4) | - | - |
| a cluster whose nodes lose each other: the healthy ones, joining again; cut off as they start, 90 seconds, again and again | **18/0**, **16/0**, **58/0**, **13/0** (4) | - | - |
| a cluster, and the host of its PostgreSQL goes away | **19/0** (4) | - | - |
| an account deleted in a cluster | **8/0** (4) | - | - |
| what runs beside a cluster: MUX, Telegram, guests, uploads, certificates, pushes | **68/0** | - | - |
| the limit on files in a cluster, and its files in an S3 store | **15/0**, **32/0** (4) | - | - |
| nodes of a cluster stopped, killed and replaced while people write | **23/0** | - | - |
| a rolling upgrade of a cluster from 2026.12-8 | **52/0** (4) | - | - |
| a cluster: a message on its way to a node that dies; when nodes must not restart | **17/0**, **26/0** (4) | - | - |
| beside a cluster: the sign-on, Nextcloud, telephone calls | **34/0**, **32/0**, **49/0** (4) | - | - |
| moving here from an ejabberd on Mnesia, 26.09 and 26.12, stopped with and without an orderly end: every table counted; without an orderly end, ten times | **35/0**, **87/0** (4) | - | - |
| moving here: an ejabberd 26.09, a Prosody 13 on PostgreSQL and one on its files with two domains, then two nodes more beside it | **239/0** (4) | - | - |
| moving here by [the page's](migrate.md) own commands, and with S3 | **49/0**, **52/0** (4) | - | - |
| moving here, and the database goes away at each step | **21/0** (4) | - | - |
| moving here: four other sets of servers, of every kind the import reads | **199/0**, **87/0**, **87/0**, **189/0** (4) | - | - |
| moving here: the old PostgreSQL's and Prosody's own counts against the dump | **41/0** (4) | - | - |
| moving here: dumps made to harm | **183/0** (4) | - | - |
| moving here: what an old configuration says, where the rooms are, an import taken back | **26/0**, **36/0**, **17/0** (4) | - | - |
| moving here: how long a large archive takes to read, and its memory | **3/0** (4) | - | - |
| mail and Delta Chat (`WITH_MAIL=yes`) | **91/0** | **91/0** | **90/0** |
| Nextcloud | **287/0** (4) | **282/0** (4) | **284/0** (5) |
| Nextcloud's files and the chats' in one S3 store | **21/0** (4) | **21/0** (4) | **21/0** (5) |
| Nextcloud behind the page's nginx, in Chromium; with its store on another host | **26/0**, **28/0** (4) | **26/0** (4) | **26/0** (5) |
| one sign-on, with our Keycloak | **80/0** (4) | **65/0** (4) | **65/0** (5) |
| one sign-on beside the mail server | **21/0** (5) | **20/0** (5) | **20/0** (5) |
| one sign-on beside Nextcloud | **43/0** (4) | **43/0** (4) | **43/0** (5) |
| one sign-on with an OpenLDAP; with a Dex; with a Dex whose identifiers are names | **24/0**, **29/0**, **14/0** (4) | **23/0**, **28/0**, **13/0** (4) | **23/0**, **28/0**, **13/0** (5) |
| pushes: every way a phone registers, with and without our module; phones gone quiet, the push service away | **71/0**, **39/0**, **14/0** (4) | **25/0** (4) | - |
| pushes in the server's own rooms | - | **14/0** | - |
| silent clients; what a gateway learns of an account by asking, with and without our push module | **9/0**, **17/0**, **16/0** (4) | - | - |
| what waited for somebody signed out in 202612.2 comes once | - | **18/0** (4) | - |
| the archive in partitions, from one that was whole | **38/0** (4) | - | - |
| an S3 bucket that another program filled is taken over | **20/0** (4) | - | - |
| telephone calls, with an Asterisk as the company | **156/0** | **153/0** | **153/0** |
| [Dino 0.5.1, Conversations 2.21.5, Psi 2.1](clients.md), by hand | work (2) | work (2) | work (2) |
| MUX 0.4-rc9, its own suite end to end (3) | **284/0** | **274/0** | **82/0** |
| tackygram 0.7-rc9, its own suite (3) | **2244/0** | **2185/0** | **2237/0** |
| matrigram 0.1-rc9, its own suite beside a real Synapse (3); a day and an hour away | **410/0**, **52/0** | **411/0** | **399/0** |
| tackygram 0.6.6, which older deployments keep | **2200/0** (2) | 0.6.5: 2162/0 (2) | start and stop (2) |

A small load, in figures: ejabberd (4), on one node and on three, 2,000 people at once, 12,000 messages, none lost; Openfire, 60,000 lines for 200 people
who follow a room and are signed out, none missing and none twice.

One row of 2 January was red once: mail and Delta Chat on Prosody, where a person could not sign in to their mail within 15 seconds
after the mail side was started again without a name server. It was green when run again, and the cause is not known. Two more
were red through the way they were run, two runs side by side on one machine that took the same network and the same port, and
green when run alone.

The same with Docker: Engine 29.10 and Compose 5.8, on Debian 13 in a virtual machine, on 2 January 2027 with this release's images and
its parts, loaded into the machine under the names they have in the registry, as a pull gives them. (b): on images from 26 December.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| the README's commands on an empty machine, with every port open, a restart of the host, backup and restore | **30/0** | **27/0** | **27/0** |
| one person's day | **33/0** | **125/0** | **170/0** |
| MUX, Telegram and the web client at once | **42/0** | part of the day | part of the day |
| each container killed, every part comes back | **50/0** | **54/0** | **54/0** |
| parts turned on and off on a running server | **35/0** | **36/0** | **35/0** |
| update from 2026.12-10, and back | **39/0** | **40/0** | **50/0** |
| update from 2026.12-10 with tackygram 0.6.6 to 0.7, as above | **8/0** | **8/0** | **9/0** |
| who may register, with the clients' real addresses | **71/0** | - | - |
| LiveKit for the calls | **36/0** | - | - |
| mail and Delta Chat | **91/0** | - | - |
| from ProcessOne's package to the image, and back, by [the page](move-from-package.md) (b) | **53/0** | - | - |

What `make env`, `setup`, `dns` and `check` write and refuse is also tested on that Debian, where `/bin/sh` is dash and
awk is mawk: `make test-debian`, 11/0. The tests without a server, on 2 January 2027: 13 suites, all green (the frame's own, 661/0).

On Openfire with Docker one check failed once after an update, a message between two people, and did not in ten more tries;
on 202612.1 a gateway had no answer about one user for eleven seconds, once. Neither cause is known.

Not run for this release:

- The rows marked (4) and (5) above. Of what changed since, Openfire now writes personal and pubsub items at once; the rows
  that test that most (each container killed, the day, the update) ran again.
- `tests/move-package.sh`, the move from ProcessOne's package: it needs a machine to throw away; it last ran on images
  from 26 December.
- `test-mail-old`, the way from deltagram 0.0.6: the release it starts from is gone from the registry.

Never run: rootless Docker; a cluster, the Matrix gateway, fpush or ntfy on Docker; a cluster on separate
machines, calls between different networks, pushes of other people's clients to a
real phone, the web client in Firefox, Safari or a phone's browser; an import from an
ejabberd before 23.01.
This deployment runs Openfire on PostgreSQL; its embedded
database is for a trial and no more.

## Lines of code

How much of it is ours, in lines of code without comments (cloc). Covered: the
part of our lines that the unit tests in the image's build run.

| | code | its unit tests | covered |
|---|---|---|---|
| modules for ejabberd, Erlang | 6,490 | 7,950 | 99.4 % |
| modules for Prosody, Lua | 5,620 | 5,470 | not measured |
| plugins for Openfire, Java | 13,000 | 9,250 | not measured |
| the parts' own programs (sign-on, Nextcloud's, S3, the CAPTCHA's picture), Go and PHP; the telephone's module is [a repository of its own](https://dev.another.im/another-im/mod_jingle) | 7,340 | 4,540 | not measured |
| the import from other servers, shell, Erlang, Lua and SQL | 3,640 | live tests | - |
| the commands, compose files and images' build | 8,490 | live tests of all: 33,800 | - |
| our changes in others' code, with their tests, lines of the patches | 16,200 | in them | - |
