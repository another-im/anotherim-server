# Moving from another server

You have a chat server already, or several, and want to come here. The people
keep their addresses and passwords, and find their contacts, history, rooms and
files. It is done **once, by `make setup`**.

**The new server is one ejabberd.** With `SERVER=prosody` or `SERVER=openfire` an import is
refused. So it is into a cluster (`ENABLE_CLUSTER=yes`), with MUX as the rooms (`WITH_MUX=yes`), with one
sign-on (`WITH_SSO=yes`) and with a PostgreSQL of your own (`SQL_HOST`).

What is marked † no test has shown yet.

## What can be moved

| from | kept in |
|---|---|
| ejabberd 21.12† or later; tried: 23.01, 24.12, 26.09 and 26.12 | Mnesia, PostgreSQL, or both |
| Prosody 0.12 or 13 | its own files, PostgreSQL, SQLite |

One server or several, of one kind or of both. Not possible, and refused by name
before anything is copied: an Openfire; accounts in LDAP or another program, whose
passwords nobody can bring along; an ejabberd on MySQL or SQLite.

| comes along | |
|---|---|
| yes | accounts with their passwords, contacts, block lists, vCards, bookmarks, OMEMO keys, waiting messages, the archive, rooms with owners, members, settings and history, the files people sent |
| no | sessions and sign-in tokens, so people sign in once more by password; invitations: old links are dead; Prosody's administrators; what ran beside the server (gateways) |

Nobody is renamed: an address comes as it is, or not at all.

## The steps

You need root on the old host and on this one, and disk space of three times the
old data†. The old server runs until step 4.

**1. Look at the old server.** Copy the directory `migrate/` of this repository
there and ask:

```sh
migrate/export-ejabberd.sh inspect       # or export-prosody.sh
```

It says what there is, in numbers, what stays behind, and "it can be moved" or
why not. It copies nothing. If ejabberd runs in a container, the first lines of
the script say how to name it.

**A Prosody deletes history and files after a week** unless told otherwise. Set
`archive_expires_after = "never"` for the chats, `muc_log_expires_after = "never"` for the
rooms and `http_file_share_expires_after = "never"` for the files now, not on the day.

**2. The dump,** on the old host (a Prosody's: `migrate/export-prosody.sh /srv/move/one`):

```sh
migrate/export-ejabberd.sh /srv/move/one
```

At its end it prints the command that puts **the files people sent** beside the
dump, into `/srv/move/one/files` (`rsync` has to be there). Run it, or make that directory empty if there are
none. Then bring all of it to the new host, into the same place, as the user who runs `make`
there:

```sh
rsync -a --delete /srv/move/one/ you@new.example.org:/srv/move/one/
```

`--delete` matters the second time: what the dump no longer has must not lie there.
It holds every message and password hash, and is for its owner alone: keep it so.

**3. A dry run,** on the new host, in this repository. It changes nothing:

```sh
make setup DOMAIN=chat.example.org IP=203.0.113.7 IMPORT=/srv/move/one IMPORT_DRY_RUN=yes
```

It says what comes, what stays behind and why, and as `PROBLEM` what you have to
decide, with the word that decides it ([below](#what-it-asks)). Do so until it says
"nothing stands in the way".

**4. The day.** Lower the TTL of the DNS records to 300 a day before, and tell
people when. Then:

0. Work in `tmux` or `screen`, so that a lost connection breaks nothing off.
1. Stop the old server **in order**, and see that it does not start again. An ejabberd:
   `ejabberdctl stop`. One in a container, both commands, in this order:

   ```sh
   docker update --restart=no ejabberd        # else Docker starts it again at once
   docker exec ejabberd ejabberdctl stop
   ```

   Not `docker stop` or `podman stop`: they kill ProcessOne's, and its tables are left open.
   Was it killed? Copy its Mnesia directory first, before anything starts on it again
   ([why](migrate-details.md#an-ejabberd-that-was-killed)).
2. Step 2 once more, on the same directory, `rsync --delete` too. For an ejabberd with a
   database put `PGPASSWORD=<its password>` in front of the export: a stopped server does
   not tell it. The check says of each dump when it was made, and if the old server ran then.
3. The command of step 3 without `IMPORT_DRY_RUN=yes`, with everything you want of the new
   server ([README](../README.md)):

   ```sh
   make setup DOMAIN=chat.example.org IP=203.0.113.7 IMPORT=/srv/move/one ADMIN_USERNAME=boss
   ```

   It brings everything in while nobody can reach the server, compares it with the dump and that
   with what the old server had by its own count, and
   ends with "everything accounted for". Then it goes on as every setup: it prints
   the DNS records and stops until they lead here.
4. Enter the records, and give the same command again.

**If it fails, or you stop it, nothing of the import is left** and the same
command begins it anew.

**The way back** is free until people write here: start the old server, put the
DNS records back. An ejabberd that was killed and not stopped: a copy of its Mnesia directory first. After that, going back loses what was written since. Keep the
old host until you are sure.

### How long the old server is off

| messages | the old server is off | of it the dump | the import | before, the dry run |
|---|---|---|---|---|
| 100,000 | 1.5 minutes | 5 s | 1.5 minutes | 1 minute |
| 1 million | 5 minutes | 19 s | 5 minutes | 1.5 minutes |
| 3 million | 9 minutes | 51 s | 8 minutes | 3 minutes |

Measured with made-up short messages of 1,000 people, from one ejabberd on PostgreSQL, on a machine that was busy
with other work; the database had 2 CPUs. Longer messages take longer. **Not in it:** copying the dump
and the files to the new host, the new server's own first start, and the DNS, until it leads to the new host
everywhere. Prosody and an ejabberd on Mnesia have not been measured. Your own dry run says
how your host compares: here the import took 2 to 3 times as long as that.

## Several servers into one

Name every dump. An ejabberd and two Prosodys, say:

```sh
make setup DOMAINS=one.example.org,two.example.org,three.example.org IP=203.0.113.7 \
    IMPORT="/srv/move/one /srv/move/two /srv/move/three" IMPORT_DRY_RUN=yes
```

- `ann@one.example.org` and `ann@two.example.org` stay two people. Contacts and rooms
  across the old servers go on. Each keeps the archive she had: a message between
  two of them is in both, as before.
- **The same domain on two servers** is possible. An address only one of them has comes
  from there. For one that both have you say which: `keep ann@one.example.org two`.
  What the other had under it, messages, contacts and files, stays behind: two are never made one.
- A source is known by the name of its directory.
- Several `DOMAINS` have limits of their own: one administrator, one name for uploads, the
  Telegram gateway for the first domain
  ([federation-domains.md](federation-domains.md)).

## What it asks

| word | |
|---|---|
| `IMPORT="DIR..."` | the dumps |
| `IMPORT_DRY_RUN=yes` | only look, and write a list to begin with: `state/<domain>.import/list` |
| `IMPORT_LIST=FILE` | who comes, and from where: a line `keep ADDRESS [SOURCE]` or `drop ADDRESS [SOURCE]`. Who is not named comes |
| `IMPORT_ACCEPT="..."` | the losses and risks you agree to, one by one, in the words the dry run printed. There is no word for all of them |

The dry run's list has every account and room with its last day and size. Lines
that begin with `?` are to be decided; they stand first. Edit it and give it back.
Everybody of a domain from one source, here from `two`:

```sh
sed -i 's/^? \(\(.*[@.]\)\?one\.example\.org two\t\)/keep \1/; /^? \(.*[@.]\)\?one\.example\.org /d' LIST
```

A line with a domain alone is what belongs to the address itself: shared contact groups, pubsub
nodes, reserved nicknames.

Who is dropped stays in others' contact lists, offline for good. The name is closed, so
that nobody registers it and is taken for the old owner.

| it says | |
|---|---|
| `DOMAINS=...` | give that to `make setup`: all the domains, the main one first |
| `LEGACY_SCRAM=yes` | the same: an old server kept a form of the password that many clients can use only so ([accounts.md](accounts.md), "Logging in") |
| `admin` | an account of a source has the name of your administrator and would be the administrator here, with its old password. Accept it if it is you; else drop it, or take another `ADMIN_USERNAME` |
| `rooms:ADDRESS` | rooms at an address they cannot keep ([below](#where-the-rooms-are)). They stay behind |
| `nodes:ADDRESS` | pubsub nodes at another address than `pubsub.<domain>`. They stay behind |
| `files:SOURCE` | the files people sent are not beside the dump, or not all. Without them their links are dead |
| `table:NAME` | the old ejabberd has a table this server does not know. It stays behind |
| `fewer:NAME`, `fewer:HOST:NAME` | less came into the dump than the old server had by its own count ([how](migrate-details.md#the-old-servers-own-count)). Make the dump again. Only of an ejabberd's Mnesia can a few be people's own doing since the first dump |
| `mnesia:NAME`, `lost:HOST:KIND` | so many entries were damaged on the old server and cannot be read |

## Where the rooms are

**The rooms keep their addresses**, whatever they are: `muc.`, `rooms.`, `chat.`, several of
one domain. You need not give them: setup reads them out of the dumps, and the dry run
says them.

- New rooms are made at one address of each domain, the main one: `conference.<domain>` if the
  old server had rooms there, else the one it had, or of several the one with
  the most rooms. No `conference.<domain>` is served beside another main address.
- Every address needs its DNS records and a place in the certificate; `make dns` prints them.
- An address below none of the source's domains, such as `rooms.example.net` for
  `chat.example.org`, comes only by your word that the name is yours:
  `ROOMS_ALSO=rooms.example.net=chat.example.org`.
- An address at which this server has something itself (`upload.`, `pubsub.`, `proxy.`, `push.`, a
  gateway's) cannot have rooms too: `IMPORT_ACCEPT=rooms:ADDRESS` leaves them behind.
- To choose the main address yourself: `ROOMS_AT=rooms.chat.example.org`. Later it changes by `make env` with
  `ROOMS_AT`, `ROOMS_ALSO` and `CONVERTED=yes`: no room is lost as long as every address the
  rooms have stands in one of the two.

## What people notice

- They are away while step 4 runs. Clients reconnect by themselves once the DNS has
  changed†.
- From a Prosody: a client may load its history once more, and show
  some messages twice†.
- Whose phone got pushes from an old ejabberd or Prosody goes on getting them†. An
  app that is not opened within 30 days of the move gets none until it is.
- A message larger than this server takes from anybody (256 KiB, 4,096 elements, 64
  levels; [settings.md](settings.md), "The size of a message") stays behind. The
  report counts them.

## The files

They lie in this server's own upload directory then and count for who sent them.
With `UPLOAD_STORE=s3` they come to the disk too; `make uploads-to-s3` moves them
into the store afterwards ([uploads.md](uploads.md)).

**Old links open when the old name leads here**: a DNS record to this host, its
certificate, and a place in your proxy: [migrate-details.md](migrate-details.md#old-links).

## Afterwards: the dumps go

They hold every message and what is needed to guess at passwords. When you are sure:

```sh
rm -rf /srv/move
```

on both hosts, and in every backup that took them along; `state/<domain>.import` too. On
a disk that others will get, that alone is not enough: wipe the disk, or keep
`/srv/move` on an encrypted one from the start.
More, such as a server in a container and accounts nobody can sign in to: [migrate-details.md](migrate-details.md).
