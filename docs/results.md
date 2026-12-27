# What was run, and how much of it is ours

The tests behind each row are in [tests.md](tests.md).

## The runs

Checks passed / failed, with Podman, on 26 and 27 December 2026. Bold: the whole suite of that part; plain: a
part of it. All three servers' images are new in this release, and the rows ran on them, or on a build of the same day
that differs in nothing a person meets, but where a mark says otherwise. (1): ran on an earlier release, and not again
on this one; what changed since is in [CHANGELOG.md](../CHANGELOG.md). (2): the same, on ejabberd 26.09,
Prosody 13.0 and an earlier build of our Openfire. (3): with a stand-in for the phone,
not the ntfy app. (4): on 2026.12-3's images or the ones of the same day before them.
(5): on 2026.12-4's image, with this release's import as it was on the days before. (6): one run before it failed,
see below. (7): in two runs, one with the mail server's image beside it and one with our own library.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** | **125/0** | **170/0** |
| the proof of work before a registration, an invitation and a room | **64/0** | **62/0** | **62/0** |
| a picture in place of the proof (`CAPTCHA_TYPE=image`) | **30/0** | **30/0** | **30/0** |
| who may register, by each way | **37/0** | **38/0** | **35/0** |
| a deleted account's name given to somebody else | **34/0** | **42/0** | **37/0** |
| pushes | **101/0** | in the first row | **53/0** |
| pushes by fpush, Monal's (`PUSH_SERVICE=fpush`) | **68/0** | **68/0** | **65/0** |
| pushes by ntfy (`WITH_NTFY=yes`) (3) | **46/0** | **47/0** | **46/0** |
| MUX as the rooms (`WITH_MUX=yes`) | **37/0**, pushes **43/0** | **35/0**, pushes **28/0** | **34/0** |
| MUX as the rooms, with Telegram | **42/0** | in the first row | in the first row |
| guests | **65/0** | in the first row | in the first row |
| the limit on files, deleting them | **70/0** | **66/0** | **64/0** |
| files in an S3 store (`UPLOAD_STORE=s3`) | **67/0** | **65/0** | **65/0** |
| the limit on a message's size: the server's rooms, MUX's | **69/0**, **75/0** | **67/0**, **73/0** | **66/0**, **72/0** |
| the web client 1.5.0-beta1 in Chromium | **24/0** | **24/0** | **22/0** |
| each container killed, every part comes back (without mail) | **50/0** | **54/0** | **54/0** |
| update from 2026.12-4, and back | **34/0** | **35/0** | **39/0** |
| parts turned on and off on a running server | **35/0** | **36/0** | **35/0** |
| PostgreSQL goes away and comes back | **9/0** | **12/0** | **8/0** |
| messages to and from another server, an ejabberd | - | **15/0** | - |
| `TLS_CERTS=acme`, against a test authority | **9/0** | - | - |
| several domains | **66/0** | - | - |
| a cluster: three nodes, three hosts | **113/0**, **52/0** (1) | - | - |
| a cluster whose nodes lose each other | **30/0** | - | - |
| nodes of a cluster stopped, killed and replaced while people write | **22/0** | - | - |
| a rolling upgrade of a cluster from 2026.12-4 | **52/0** | - | - |
| moving here from an ejabberd on Mnesia, 26.09 and 26.12, stopped with and without an orderly end: every table counted | **35/0** | - | - |
| moving here from an ejabberd on Mnesia stopped without an orderly end, ten times | **47/0** (5) | - | - |
| moving here: an ejabberd 26.09, a Prosody 13 on PostgreSQL and one on its files with two domains, then two nodes more beside it | **239/0** | - | - |
| moving here by [the page's](migrate.md) own commands | **49/0**, with S3 **52/0** | - | - |
| moving here, and the database goes away at each step | **21/0** (5) | - | - |
| moving here: four other sets of servers | **135/0** (5), **144/0** (5), **83/0** (5), **43/0** | - | - |
| moving here: the old PostgreSQL's and Prosody's own counts against the dump | **41/0** | - | - |
| moving here: dumps made to harm | **183/0** (5) | - | - |
| mail and Delta Chat (`WITH_MAIL=yes`) | **91/0** | **91/0** | **90/0** |
| Nextcloud (4) | **287/0** | 65/0 | **284/0** |
| one sign-on, with our Keycloak | **85/0** (7) | **70/0** (7) | **70/0** (7) |
| one sign-on beside the mail server | **21/0** | **20/0** | **20/0** (6) |
| telephone calls, with an Asterisk as the company (4) | **116/1**, then 10/0 | **113/2**, then 6/0 | **115/0** |
| [Dino 0.5.1, Conversations 2.21.5, Psi 2.1](clients.md), by hand (1) | work | work | work |
| MUX 0.4-rc3, its own suite end to end | **276/0** | **266/0** | 74/0 (1) |
| tackygram 0.7-rc3, its own suite (2) | **2244/0** | **2186/1**, then 292/0 | **2237/0** |
| tackygram 0.6.6, which older deployments keep (1) | **2200/0** | 0.6.5: 2162/0 | start and stop |

The sign-on beside the mail server failed once on Openfire: at a deployment's first start the mail server could not
reach the gateway. It could happen on any server, seldom, and is mended in this release; the run after the mend counts.
The telephone's failed checks were the test's own and an image's health check; each was run again after its mend.
tackygram's was the test's own: its scripted Telegram gave two messages out of order. That part was run again on the
release's image after the mend; the full run was on a build of the same day, before its last small changes.

The same with Docker: Engine 29.10 and Compose 5.8, on Debian 13 in a virtual machine. Without a mark: on this
release. (a): on 2026.12-3's images, (b): on images from 26 December, before 2026.12-3's last changes, (c): with 202612.1
or 202612.2; these were not run again.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| the README's commands on an empty machine, with every port open, a restart of the host, backup and restore | **30/0** | **27/0** (b) | **27/0** (b) |
| who may register, with the clients' real addresses | **71/0** | - | - |
| mail and Delta Chat | **91/0** | - | - |
| one person's day | **33/0** (c) | **90/0** (c) | **165/0** (b) |
| MUX, Telegram and the web client at once | **43/0** (c) | part of the day | part of the day |
| each container killed, every part comes back (c) | **35/0** | **38/0** | **38/0** |
| parts turned on and off on a running server | **52/0** (c) | **36/0** (b) | **35/0** (b) |
| update from 202612.2, and back | **33/0** (a) | **34/0** (b) | **38/0** (b) |
| update from 20261225.1 to 202612.1, and back (c) | **34/0** | **35/0** | **34/0** |
| from ProcessOne's package to the image, and back, by [the page](move-from-package.md) (c) | **53/0** | - | - |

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
| modules for ejabberd, Erlang | 6,110 | 7,660 | 99.4 % |
| modules for Prosody, Lua | 5,090 | 5,190 | not measured |
| plugins for Openfire, Java | 13,030 | 9,230 | not measured |
| the parts' own programs (sign-on, Nextcloud's, S3, the CAPTCHA's picture), Go and PHP; the telephone's module is [a repository of its own](https://dev.another.im/another-im/mod_jingle) | 7,340 | 4,530 | not measured |
| the import from other servers, shell, Erlang, Lua and SQL | 3,630 | live tests | - |
| the commands, compose files and images' build | 8,330 | live tests of all: 30,200 | - |
| our changes in others' code, with their tests, lines of the patches | 13,200 | in them | - |
