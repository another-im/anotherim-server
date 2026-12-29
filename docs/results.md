# What was run, and how much of it is ours

The tests behind each row are in [tests.md](tests.md).

## The runs

Checks passed / failed, with Podman, on 28 and 29 December 2026. Bold: the whole suite of that part; plain: a part of it. Rows
without a mark ran on this release's images. (2): on an earlier release. What changed since is in [CHANGELOG.md](../CHANGELOG.md). (1): with a
stand-in for the phone, not the ntfy app. (3): the part's own tests, for its release, 28
December; tackygram's on the servers of 2026.12-6, Prosody with 2026.12-7's mend.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** | **125/0** | **170/0** |
| the proof of work before a registration, an invitation and a room | **64/0** | **62/0** | **62/0** |
| a picture in place of the proof (`CAPTCHA_TYPE=image`) | **30/0** | **30/0** | **30/0** |
| who may register, by each way | **37/0** | **38/0** | **35/0** |
| a login token given in the second the password was set | **3/0** | **3/0** | **3/0** |
| what a gateway sends in somebody's name: on their devices and in the archive | **5/0** | **6/0** | **6/0** |
| an account deleted, by the person and by the operator | **19/0** | **19/0** | **17/0** |
| a deleted account's name given to somebody else | **34/0** | **42/0** | **37/0** |
| the space for messages, and what people are told about it | **14/0** | **14/0** | **14/0** |
| pushes | **101/0** | in the first row | **53/0** |
| pushes by fpush, Monal's (`PUSH_SERVICE=fpush`) | **68/0** | **68/0** | **65/0** |
| pushes by ntfy (`WITH_NTFY=yes`) (1) | **46/0** | **47/0** | **46/0** |
| MUX as the rooms (`WITH_MUX=yes`) | **37/0**, pushes **43/0** | **35/0**, pushes **28/0** | **34/0** |
| MUX as the rooms, with Telegram | **42/0** | in the first row | in the first row |
| LiveKit for the calls (`WITH_LIVEKIT=yes`), two devices of our own in a voice channel | **44/0** | **41/0** | **41/0** |
| guests | **65/0** | in the first row | in the first row |
| signing in; the limit on failed logins; the reserved names; the admin API | **73/0**, **12/0**, **31/0**, **16/0** | - | - |
| messages for somebody signed out; the parts' copy of the certificate | **5/0**, **17/0** | - | - |
| the list of signed-in devices, putting one out; a deleted name is not given again; the space of one account | **28/0**, **17/0**, **21/0** | - | - |
| the limit on files, deleting them | **70/0** | **66/0** | **64/0** |
| files in an S3 store (`UPLOAD_STORE=s3`) | **67/0** | **65/0** | **65/0** |
| the limit on a message's size: the server's rooms, MUX's | **69/0**, **75/0** | **67/0**, **73/0** | **66/0**, **72/0** |
| the web client 1.5.0-beta4 in Chromium | **24/0** | **24/0** | **22/0** |
| each container killed, every part comes back (without mail; on ejabberd with the sign-on) | **110/0** | **116/0** | **116/0** |
| update from 2026.12-8, and back | **39/0** | **40/0** | **50/0** |
| parts turned on and off on a running server | **35/0** | **36/0** | **35/0** |
| PostgreSQL goes away, falls silent, and comes back | **15/0** | **21/0** | **12/0** |
| messages to and from another server: open, a list, off | **19/0** | **15/0** | **6/0** |
| a message sent while the server stops | **15/0** | - | **6/0** |
| each of our modules by itself, on the server as its authors release it | **147/0** | **300/0** | - |
| the push plugin alone on a released Openfire, on its four databases | - | - | **168/0** |
| following a room without being in it (MUC/Sub) | **38/0** | **41/0** | **46/0** |
| `TLS_CERTS=acme`, against a test authority | **9/0** | - | - |
| several domains | **66/0** | - | - |
| a cluster: three nodes, three hosts | **114/0**, **52/0** | - | - |
| a cluster whose nodes lose each other: the healthy ones, joining again | 18/0, **16/0** | - | - |
| a cluster, and the host of its PostgreSQL goes away | **19/0** | - | - |
| an account deleted in a cluster | **8/0** | - | - |
| what runs beside a cluster: MUX, Telegram, guests, uploads, certificates, pushes | **67/0** | - | - |
| the limit on files in a cluster, and its files in an S3 store | **15/0**, **32/0** | - | - |
| nodes of a cluster stopped, killed and replaced while people write | **22/0** | - | - |
| a rolling upgrade of a cluster from 2026.12-8 | **52/0** | - | - |
| moving here from an ejabberd on Mnesia, 26.09 and 26.12, stopped with and without an orderly end: every table counted | **35/0** | - | - |
| moving here from an ejabberd on Mnesia stopped without an orderly end, ten times | **87/0** | - | - |
| moving here: an ejabberd 26.09, a Prosody 13 on PostgreSQL and one on its files with two domains, then two nodes more beside it | **239/0** | - | - |
| moving here by [the page's](migrate.md) own commands | **49/0**, with S3 **52/0** | - | - |
| moving here, and the database goes away at each step | **21/0** | - | - |
| moving here: four other sets of servers, of every kind the import reads | **199/0**, **87/0**, **87/0**, **189/0** | - | - |
| moving here: the old PostgreSQL's and Prosody's own counts against the dump | **41/0** | - | - |
| moving here: dumps made to harm | **183/0** | - | - |
| moving here: what an old configuration says, where the rooms are, an import taken back | **26/0**, **36/0**, **17/0** | - | - |
| moving here: how long a large archive takes to read, and its memory | **3/0** | - | - |
| mail and Delta Chat (`WITH_MAIL=yes`) | **91/0** | **91/0** | **90/0** |
| Nextcloud | **287/0** | **282/0** | **284/0** |
| one sign-on, with our Keycloak | **80/0** | **65/0** | **65/0** |
| one sign-on beside the mail server | **21/0** | **20/0** | **20/0** |
| pushes: every way a phone registers, with and without our module; phones gone quiet, the push service away | **71/0**, **39/0**, **14/0** | **25/0** | - |
| pushes in the server's own rooms | - | **14/0** | - |
| silent clients; what a gateway learns of an account by asking, with and without our push module | **9/0**, **17/0**, **16/0** | - | - |
| what waited for somebody signed out in 202612.2 comes once | - | **18/0** | - |
| the archive in partitions, from one that was whole | **38/0** | - | - |
| an S3 bucket that another program filled is taken over | **20/0** | - | - |
| a cluster: a message on its way to a node that dies; when nodes must not restart; cut off as they start, 90 seconds, again and again | **17/0**, **26/0**, not run, not run | - | - |
| beside a cluster: the sign-on, Nextcloud, telephone calls | **34/0**, **32/0**, **49/0** | - | - |
| telephone calls, with an Asterisk as the company | **156/0** | **153/0** | **153/0** |
| [Dino 0.5.1, Conversations 2.21.5, Psi 2.1](clients.md), by hand | work (2) | work (2) | work (2) |
| MUX 0.4-rc6, its own suite end to end (3) | **282/0** | **272/0** | **80/0** |
| tackygram 0.7-rc5, its own suite (3) | **2244/0** | **2186/0** | **2238/0** |
| tackygram 0.6.6, which older deployments keep | **2200/0** (2) | 0.6.5: 2162/0 (2) | start and stop (2) |

A small load, in figures: ejabberd, on one node and on three, 2,000 people at once, 12,000 messages, none lost; Openfire, 60,000 lines for 200 people
who follow a room and are signed out, none missing and none twice.

Three rows were red once, each through its test, and were run again after a mend of it; the second run is shown. What runs
beside a cluster: the test had given one name to two parts, so a push went to the other one. Mail on ejabberd: the test's
client did not read in its archive what had come before it was back. Signing in: the test still asked for a right that the
Delta Chat gateway has not had since 2026.12-8.

The same with Docker: Engine 29.10 and Compose 5.8, on Debian 13 in a virtual machine, none of it on this
release. Without a mark: on 2026.12-8. (a): on 2026.12-5; (b): on images from 26 December or before; these were not run again. (c): on a build of 2026.12-6, 27 December.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| the README's commands on an empty machine, with every port open, a restart of the host, backup and restore | **30/0** | **27/0** | **27/0** |
| LiveKit for the calls (c) | **37/0** | - | - |
| who may register, with the clients' real addresses | **71/0** (a) | - | - |
| mail and Delta Chat | **91/0** (a) | - | - |
| one person's day (b) | **33/0** | **90/0** | **165/0** |
| MUX, Telegram and the web client at once (b) | **43/0** | part of the day | part of the day |
| each container killed, every part comes back (b) | **35/0** | **38/0** | **38/0** |
| parts turned on and off on a running server (b) | **52/0** | **36/0** | **35/0** |
| update from 202612.2, and back (b) | **33/0** | **34/0** | **38/0** |
| from ProcessOne's package to the image, and back, by [the page](move-from-package.md) (b) | **53/0** | - | - |

What `make env`, `setup`, `dns` and `check` write and refuse is also tested on that Debian, where `/bin/sh` is dash and
awk is mawk: `make test-debian`.

On Openfire with Docker one check failed once after an update, a message between two people, and did not in ten more tries;
on 202612.1 a gateway had no answer about one user for eleven seconds, once. Neither cause is known.

Not run for this release:

- `test-nextcloud-uploads` and `test-nextcloud-web`: Nextcloud's files and the chats' in one S3 store, and its page in a
  browser. `test-sso` with an OpenLDAP, a Dex, and beside Nextcloud. They take hours, and the release did not wait.
- `test-megolm`, encrypted channels of MUX, and the long part of `tests/cluster-parted.sh` and `tests/cluster-reunite.sh`: a node cut
  off as it starts, for 90 seconds, and again and again. For the same reason.
- `tests/docker.sh`, `tests/docker-operator.sh` and all of the second table: Docker takes a release's published images, and these were not yet.
- `tests/move-package.sh`, the move from ProcessOne's package: it needs a machine to throw away; it last ran on images
  from 26 December.
- `test-mail-old`, the way from deltagram 0.0.6: the release it starts from is gone from the registry.
- `tests/matrigram.sh` and `tests/cluster-matrigram.sh`: the Matrix gateway is not part of this release.

Never run: rootless Docker; a cluster, fpush or ntfy on Docker; a cluster on separate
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
| plugins for Openfire, Java | 12,970 | 9,220 | not measured |
| the parts' own programs (sign-on, Nextcloud's, S3, the CAPTCHA's picture), Go and PHP; the telephone's module is [a repository of its own](https://dev.another.im/another-im/mod_jingle) | 7,340 | 4,540 | not measured |
| the import from other servers, shell, Erlang, Lua and SQL | 3,640 | live tests | - |
| the commands, compose files and images' build | 8,490 | live tests of all: 33,600 | - |
| our changes in others' code, with their tests, lines of the patches | 15,100 | in them | - |
