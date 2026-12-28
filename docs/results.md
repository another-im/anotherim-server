# What was run, and how much of it is ours

The tests behind each row are in [tests.md](tests.md).

## The runs

Checks passed / failed, with Podman, on 28 December 2026. Bold: the whole suite of that part; plain: a part of it. Rows
without a mark ran on this release's images. (5): ran on 2026.12-7, earlier that day, and not again: ejabberd's and Prosody's
images differ from its by the Delta Chat gateway's rights alone. (1): ran on 2026.12-5 or on its images of the days before, and
not again since. (2): on an earlier release still. What changed since is in [CHANGELOG.md](../CHANGELOG.md). (3): with a
stand-in for the phone, not the ntfy app. (4): the part's own tests, for its release, 28
December; tackygram's on the servers of 2026.12-6, Prosody with 2026.12-7's mend.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** | **125/0** | **170/0** |
| the proof of work before a registration, an invitation and a room | **64/0** (5) | **62/0** (5) | **62/0** |
| a picture in place of the proof (`CAPTCHA_TYPE=image`) | **30/0** (5) | **30/0** (5) | **30/0** |
| who may register, by each way | **37/0** (5) | **38/0** (5) | **35/0** |
| a login token given in the second the password was set | **3/0** (5) | **3/0** (5) | **3/0** |
| what a gateway sends in somebody's name: on their devices and in the archive | **5/0** | **6/0** | **6/0** |
| an account deleted, by the person and by the operator | **19/0** | **19/0** | **17/0** |
| a deleted account's name given to somebody else | **34/0** | **42/0** | **37/0** |
| the space for messages, and what people are told about it | **14/0** (5) | **14/0** (5) | **14/0** |
| pushes | **101/0** | in the first row | **53/0** |
| pushes by fpush, Monal's (`PUSH_SERVICE=fpush`) | **68/0** (5) | **68/0** (5) | **65/0** |
| pushes by ntfy (`WITH_NTFY=yes`) (3) | **46/0** (5) | **47/0** (5) | **46/0** |
| MUX as the rooms (`WITH_MUX=yes`) | **37/0**, pushes **43/0** | **35/0**, pushes **28/0** | **34/0** |
| MUX as the rooms, with Telegram | **42/0** | in the first row | in the first row |
| LiveKit for the calls (`WITH_LIVEKIT=yes`), two devices of our own in a voice channel | **44/0** | **41/0** | **41/0** |
| guests | **65/0** | in the first row | in the first row |
| the limit on files, deleting them | **70/0** (5) | **66/0** (5) | **64/0** |
| files in an S3 store (`UPLOAD_STORE=s3`) | **67/0** (5) | **65/0** (5) | **65/0** |
| the limit on a message's size: the server's rooms, MUX's | **69/0** (5), **75/0** | **67/0** (5), **73/0** | **66/0**, **72/0** |
| the web client 1.5.0-beta3 in Chromium | **24/0** (5) | **24/0** (5) | **22/0** |
| each container killed, every part comes back (without mail) | **50/0** | **54/0** | **54/0** |
| update from 2026.12-7, and back | **33/0** | **34/0** | **38/0** |
| parts turned on and off on a running server | **35/0** | **36/0** | **35/0** |
| PostgreSQL goes away, falls silent, and comes back | **15/0** (5) | **21/0** (5) | **12/0** |
| messages to and from another server, an ejabberd | - | **15/0** (5) | - |
| `TLS_CERTS=acme`, against a test authority | **9/0** (5) | - | - |
| several domains | **66/0** | - | - |
| a cluster: three nodes, three hosts | **114/0** (5), **52/0** (2) | - | - |
| a cluster whose nodes lose each other: the healthy ones, joining again | 18/0, **16/0** (5) | - | - |
| a cluster, and the host of its PostgreSQL goes away | **19/0** (5) | - | - |
| an account deleted in a cluster | **8/0** (5) | - | - |
| nodes of a cluster stopped, killed and replaced while people write | **22/0** | - | - |
| a rolling upgrade of a cluster from 2026.12-7 | **52/0** | - | - |
| moving here from an ejabberd on Mnesia, 26.09 and 26.12, stopped with and without an orderly end: every table counted | **35/0** (1) | - | - |
| moving here from an ejabberd on Mnesia stopped without an orderly end, ten times | **47/0** (1) | - | - |
| moving here: an ejabberd 26.09, a Prosody 13 on PostgreSQL and one on its files with two domains, then two nodes more beside it | **239/0** (1) | - | - |
| moving here by [the page's](migrate.md) own commands | **49/0**, with S3 **52/0** (1) | - | - |
| moving here, and the database goes away at each step | **21/0** (1) | - | - |
| moving here: four other sets of servers | **135/0**, **144/0**, **83/0**, **43/0** (1) | - | - |
| moving here: the old PostgreSQL's and Prosody's own counts against the dump | **41/0** (1) | - | - |
| moving here: dumps made to harm | **183/0** (1) | - | - |
| mail and Delta Chat (`WITH_MAIL=yes`) | **91/0** | **91/0** | **90/0** |
| Nextcloud | **287/0** (2) | 65/0 (2) | **284/0** (2) |
| one sign-on, with our Keycloak | **85/0** (1) | **70/0** (1) | **70/0** (1) |
| one sign-on beside the mail server | **21/0** (1) | **20/0** (1) | **20/0** (1) |
| telephone calls, with an Asterisk as the company | **156/0** | **153/0** | **153/0** |
| [Dino 0.5.1, Conversations 2.21.5, Psi 2.1](clients.md), by hand | work (2) | work (2) | work (2) |
| MUX 0.4-rc5, its own suite end to end (4) | **282/0** | **272/0** | **80/0** |
| tackygram 0.7-rc4, its own suite (4) | **2244/0** | **2187/0** | **2238/0** |
| tackygram 0.6.6, which older deployments keep | **2200/0** (2) | 0.6.5: 2162/0 (2) | start and stop (2) |

Three rows were run a second time after a mend of the test, and the second run is shown: guests on ejabberd, one person's
day and the deleting of an account on Prosody. Two of them had read a log of which the machine's journal had dropped lines.

The same with Docker: Engine 29.10 and Compose 5.8, on Debian 13 in a virtual machine. Without a mark: on this
release. (a): on 2026.12-5; (b): on images from 26 December or before; these were not run again. (c): on a build of 2026.12-6, 27 December.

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
| modules for ejabberd, Erlang | 6,480 | 7,930 | 99.4 % |
| modules for Prosody, Lua | 5,220 | 5,390 | not measured |
| plugins for Openfire, Java | 13,130 | 9,340 | not measured |
| the parts' own programs (sign-on, Nextcloud's, S3, the CAPTCHA's picture), Go and PHP; the telephone's module is [a repository of its own](https://dev.another.im/another-im/mod_jingle) | 7,340 | 4,540 | not measured |
| the import from other servers, shell, Erlang, Lua and SQL | 3,630 | live tests | - |
| the commands, compose files and images' build | 8,450 | live tests of all: 32,100 | - |
| our changes in others' code, with their tests, lines of the patches | 14,600 | in them | - |
