# What was run, and how much of it is ours

The tests behind each row are in [tests.md](tests.md).

## The runs

Checks passed / failed, with Podman, on 25 and 26 December 2026. Bold: the whole suite of that part; plain: a
part of it. Prosody's and Openfire's images are the same as in 2026.12-3, and so are their numbers. ejabberd's
column ran on this release's new image, but where a mark says otherwise. (1): ran on an earlier release, and not again on this one; what
changed since is in [CHANGELOG.md](../CHANGELOG.md). (2): the same, on ejabberd 26.09,
Prosody 13.0 and an earlier build of our Openfire. (3): with a stand-in for the phone,
not the ntfy app. (4): on 2026.12-3's images or the ones of the same day before them.
(5): this release's import, on 2026.12-4's image.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** | **125/0** | **168/0** |
| the proof of work before a registration, an invitation and a room | **64/0** | **62/0** | **62/0** |
| who may register, by each way | **37/0** | **38/0** | **35/0** |
| a deleted account's name given to somebody else | **34/0** | **42/0** | **37/0** |
| pushes | **101/0** | in the first row | **53/0** |
| pushes by fpush, Monal's (`PUSH_SERVICE=fpush`) | **68/0** | **68/0** | **65/0** |
| pushes by ntfy (`WITH_NTFY=yes`) (3) | **46/0** | **47/0** | **46/0** |
| MUX as the rooms (`ROOMS=mux`) | **37/0**, pushes **43/0** | **35/0**, pushes **28/0** | **34/0** |
| MUX as the rooms, with Telegram | **42/0** (1) | in the first row | in the first row |
| guests | **65/0** | in the first row | in the first row |
| the limit on files, deleting them | **70/0** | **66/0** | **64/0** |
| files in an S3 store (`UPLOAD_STORE=s3`) | **67/0** | **65/0** | **65/0** |
| the limit on a message's size: the server's rooms, MUX's | **69/0**, **75/0** | **67/0**, **73/0** | **66/0**, **72/0** |
| the web client 1.5.0-beta1 in Chromium | **24/0** | **24/0** | **22/0** |
| each container killed, every part comes back (without mail) | **50/0** | **54/0** | **54/0** |
| update from 2026.12-3, and back; Prosody and Openfire from 202612.2 | **33/0** | **34/0** | **38/0** |
| parts turned on and off on a running server | **35/0** | **36/0** | **35/0** |
| messages to and from another server, an ejabberd | - | **15/0** | - |
| `TLS_CERTS=acme`, against a test authority | **9/0** | - | - |
| several domains | **66/0** | - | - |
| a cluster: three nodes, three hosts | **113/0**, **52/0** (1) | - | - |
| a cluster whose nodes lose each other | **30/0** | - | - |
| nodes of a cluster stopped, killed and replaced while people write | **22/0** | - | - |
| a rolling upgrade of a cluster from 2026.12-3 | **52/0** | - | - |
| moving here from an ejabberd on Mnesia, 26.09 and 26.12, killed and stopped in order: every table counted | **35/0** | - | - |
| moving here from an ejabberd on Mnesia that was killed, ten times | **47/0** | - | - |
| moving here: an ejabberd 26.09, a Prosody 13 on PostgreSQL and one on its files with two domains, then two nodes more beside it | **239/0** | - | - |
| moving here by [the page's](migrate.md) own commands | **49/0**, with S3 **52/0** | - | - |
| moving here, and the database goes away at each step | **21/0** | - | - |
| moving here: four other sets of servers | **135/0**, **144/0**, **83/0**, **43/0** | - | - |
| moving here: dumps made to harm | **183/0** (5) | - | - |
| mail and Delta Chat (`WITH_DELTAGRAM=yes`) | **91/0** | **91/0** (4) | **90/0** (4) |
| Nextcloud (4) | **287/0** | 65/0 | **284/0** |
| one sign-on, with our Keycloak (without our own library on ejabberd) | **83/0** | **70/0** (4) | **70/0** (4) |
| telephone calls, with an Asterisk as the company (4) | **116/1**, then 10/0 | **113/2**, then 6/0 | **115/0** |
| [Dino 0.5.1, Conversations 2.21.5, Psi 2.1](clients.md), by hand (1) | work | work | work |
| MUX 0.4-rc3, its own suite end to end | **276/0** | **266/0** | 74/0 (1) |
| tackygram 0.7-rc3, its own suite (2) | **2244/0** | **2186/1**, then 292/0 | **2237/0** |
| tackygram 0.6.6, which older deployments keep (1) | **2200/0** | 0.6.5: 2162/0 | start and stop |

The telephone's failed checks were the test's own and an image's health check; each was run again after its mend.
tackygram's was the test's own: its scripted Telegram gave two messages out of order. That part was run again on the
release's image after the mend; the full run was on a build of the same day, before its last small changes.

The same with Docker: Engine 29.10 and Compose 5.8, on Debian 13 in a virtual machine.
(5): on images from 26 December, before 2026.12-3's last changes. (6): with
202612.1 or 202612.2, and not again. The others: on 2026.12-3's images; nothing ran with Docker
on ejabberd's new one.

| | ejabberd 26.12 | Prosody 13 | Openfire |
|---|---|---|---|
| one person's day | **33/0** (6) | **90/0** (6) | **165/0** (5) |
| MUX, Telegram and the web client at once | **43/0** (6) | in the first row | in the first row |
| the README's commands with every port open, a restart of the host, backup and restore | **30/0** (6) | **27/0** (5) | **27/0** (5) |
| each container killed, every part comes back (6) | **35/0** | **38/0** | **38/0** |
| who may register, with the clients' real addresses | **71/0** | - | - |
| parts turned on and off on a running server | **52/0** (6) | **36/0** (5) | **35/0** (5) |
| update from 202612.2, and back | **33/0** | **34/0** (5) | **38/0** (5) |
| update from 20261225.1 to 202612.1, and back (6) | **34/0** | **35/0** | **34/0** |
| from ProcessOne's package to the image, and back, by [the page](move-from-package.md) (6) | **53/0** | - | - |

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
