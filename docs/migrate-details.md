# Moving from another server: the details

[migrate.md](migrate.md) has the steps. This page has what they leave out. What
is marked † no test has shown yet.

## The old servers

Both export scripts only read. A second run on the same directory brings
the dump up to date.

**ejabberd.** The script asks ejabberd's own `ejabberdctl`: `dump_config` for the
configuration, `backup` for a copy of Mnesia's tables. The copy lies for a moment
in ejabberd's home directory, so there must be room for it. The database is
read by `pg_dump`, with the address and password of the configuration. When
`pg_dump` is in another container, or a newer one is needed:

    CONTAINER=ejabberd PG_HOST=127.0.0.1 PG_DUMP="docker exec -i -e PGPASSWORD postgres pg_dump" \
        migrate/export-ejabberd.sh /srv/move/one

A server that is stopped can only be dumped again, into the directory of an
earlier dump: then Mnesia's files are copied as they lie there. If its data
is also in PostgreSQL, give the password: `PGPASSWORD=...`. What a module keeps, and where, goes by the configuration;
rows an older configuration left in the other place are not taken. Passwords in
the clear, ejabberd's own default, become SCRAM hashes. The rooms of 26.09 and of
26.12 are stored differently; either is read†.

The new host reads Mnesia's tables in a container that has no network and no
server. They are Erlang terms: they are looked at, never run, and one made to
harm could end that container at most. A damaged entry stays behind and is
counted; the check stops until you accept that (`IMPORT_ACCEPT=mnesia:roster`).

### An ejabberd that was killed

Most of what an ejabberd keeps in Mnesia lies in files that are whole only after an orderly
end: accounts, contacts, the archive, waiting messages, vCards. After a kill they are repaired at the
next start, and **Erlang/OTP 21 to 28.5.0.8 can lose rows by that, for good** (OTP-20527): most of
the archive of somebody who writes much, a vCard with a picture. ProcessOne's container of 26.09
kept 39 of 2,000 messages in our test. Up to that start everything is still in the files.

- Stop it by `ejabberdctl stop`, one in a container by the two commands of [step 4](migrate.md#the-steps). `docker stop` and
  `podman stop` kill ProcessOne's, however long they are told to wait.
- If it was killed, copy the directory before anything starts: `docker cp NAME:/opt/ejabberd/database DIR`; of a
  package `/var/lib/ejabberd`.
- The dump can be made of such files. The export says so, and the import counts the rows of each open table by itself and
  goes on only if every one of them was read. The dry run names the tables.

### The old server's own count

A dump says how much the old server itself has, counted apart from the reading. If less of it came into the dump, the
check stops with both numbers (`fewer:NAME`), and the report says `WRONG`.

- An ejabberd's PostgreSQL: the rows of each table, in the very snapshot that `pg_dump` takes. So a server that goes
  on raises no alarm. `psql` is taken from where `pg_dump` is; without it the dump is made and the script says that nothing was counted.
- An ejabberd's Mnesia: the rows of each table at the first dump, of the running server.
- A Prosody: its database by queries of our own, its files by their names and entries. What Prosody cannot read is
  named as `lost:`, and not a second time here. Another storage than its own files, SQLite or PostgreSQL cannot be counted so; the check says that.

A dump of an older export script has no such count (of an ejabberd's PostgreSQL and of a Prosody: before 2026.12-5; of Mnesia: before
2026.12-4). It is taken, and the check says that nothing was compared.
If a count has nothing on a table or a kind that came, the check names it. Counts that no export writes (not a whole number, a name twice) end the import.

**Prosody.** The script goes through Prosody's own storage, so files and SQL are the
same to it. Prosody may run or not. What an earlier storage left lying about is
not seen. An entry that Prosody itself can no longer read is counted, and
the check stops until you accept it: `IMPORT_ACCEPT=lost:two.example.org:messages`.

## Accounts that cannot sign in

An account whose password the source does not have, or has as an empty one, does
not come along. Its history and its place in contact lists do, so its name is
closed: nobody else can register it. To give it to its owner:
`ejabberdctl remove_tombstone NAME DOMAIN`, then `ejabberdctl register NAME DOMAIN
PASSWORD`.

A ban by `ejabberdctl ban_account`, and a disabled account of a Prosody,
stay banned. Accounts that an ejabberd's configuration alone kept out
(`acl: blocked`) are **open** here; `inspect` says how many there are.

## What the import does

Before it, `make env` writes the deployment's settings, and nobody has started it. Then:
the server's first start, for its tables; the check; ejabberd's rows and all
archives, straight into the database; the rest of a Prosody, by the running
server's own functions; the report, which counts and compares; the files. Meanwhile the
server runs in a container without ports.

The dump of an ejabberd's PostgreSQL is restored in a container of its own, without
network, and only the rows of the tables this server knows leave it: whatever else such
a dump brings runs there, and ends there.
The import goes into the PostgreSQL that comes with the deployment. With one of your own
(`SQL_HOST`) it is refused.

Broken off, by itself or by you, it takes back what it had put there: the containers
and volumes of this deployment, and nothing else. When it was killed and
had no time for that, `state/<domain>/importing` says so: `make up` and `make env` refuse, and the
same `make setup` clears up first.

Not possible yet: an import into a cluster.

**Rows that belong to no account** stay behind, counted: what a deleted account or a room that
was not persistent left in the archive. Here somebody could register the name and read it.

## The quota and pushes

Without a quota, as a new deployment is, everybody keeps everything. With
`QUOTA_MESSAGES=128M` given to `make setup` the server deletes the oldest history past
it every hour, and who arrives with more would lose it within the hour. So the import takes
the limit on messages from these accounts. A limit you set later holds for everybody.
`scripts/quota.sh <domain> list` shows them, `scripts/quota.sh <domain> reset ann messages --yes`
gives one the limit back, and the oldest messages go.

A push registration ends 30 days after the app last renewed it. The import renews
all that came along: the 30 days begin with the move.

## Old links

For a further domain of `DOMAINS` write `/files/<that domain>/` where `/files/` stands
below. A file of somebody who did not come along stays behind, and one that is
only the shell of a file whose content is in an S3 store ([uploads.md](uploads.md)).

An ejabberd, whose links were `https://<domain>:5443/upload/...`, its default:
no proxy is needed. The new server has that address itself when you say so, and
puts new files there too†:

    make setup DOMAIN=... UPLOAD_URL=https://@HOST@:5443/upload/ ...

Not with `UPLOAD_STORE=s3`: nothing is given out at port 5443 then, so these old links
are dead.

An ejabberd whose links had another address, such as
`https://upload.one.example.org/...`:

```nginx
server {
    listen 443 ssl;
    server_name upload.one.example.org;
    location / {
        proxy_pass http://127.0.0.1:5445/files/;
        proxy_set_header Host upload.<first domain>;
    }
}
```

A Prosody, whose links do not say who sent a file. The import wrote that into
`state/<first domain>/old-files/`:

```nginx
map $uri $old_slot { ~^/file_share/(?<s>[^/]+)/ $s; }
map $old_slot $old_owner { include /path/to/old-files/upload.two.example.org.map; }
server {
    listen 443 ssl;
    server_name upload.two.example.org;
    location /file_share/ {
        rewrite ^/file_share/(?<old_file>.*)$ /files/$old_owner/$old_file break;
        proxy_pass http://127.0.0.1:5445;
        proxy_set_header Host upload.<first domain>;
    }
}
```

## What does not come along

- Sessions, sign-in tokens and API tokens, invitations. Prosody's roles: this
  server's administrators are its own.
- The archive ids of a Prosody. Here an id is the message's time in
  microseconds. Replies, reactions and read positions that name an old id are
  rewritten; a client that kept old ids for itself asks for its history once
  more and may show some messages twice†.
- In rooms from a Prosody, the occupant ids: a
  client may take one person's older and newer messages for two people's.
- History in a Prosody's room that has no setting for it, where the old server kept none by
  default. The report counts these rooms.
- Rooms that were not persistent, and settings this server has not; the
  report names them.
- What users of an ejabberd had retracted: it had deleted the message
  already.
- Messages past this server's bounds ([settings.md](settings.md), "The size of a
  message"), and items of PEP with twice as many elements: the report counts them.

## The dump

XEP-0227: `server-data.xml` includes `<host>.xml`, that `<host>/<user>.xml`, and
that the account's archive in parts of 100,000 messages,
`<host>/<user>.mam.0001.xml`. In a file name a character outside
`A-Za-z0-9._-` is `=XX`. A message's `<delay/>` has six decimals and is unique in
its archive: it becomes the archive id here. Beside it, one JSON object a
line, what XEP-0227 has no place for:

| file | |
|---|---|
| `rooms.jsonl` | a room: `config`, `affiliations`, `reasons`, `nicks`, `vcard`; its archive in `<host>/<room>.mam.0001.xml` |
| `owners.jsonl` | every account and room: `file`, the archive's `parts`, `n`, `sum` (of the ids modulo 1000003), `bytes`, `last` |
| `extras.jsonl` | of an account: `disabled`, `prefs` (archive preferences), `last`, `push`, `times` (its PEP items') |
| `pubsub.jsonl` | a pubsub service's nodes |
| `uploads.jsonl` | a file: `slot`, `name`, `size`, `type`, `uploader`, `path` on the source |
| `manifest.json` | `format` 1, the hosts, the counts, what the export left out and why |
| `SHA256SUMS` | of every file; a dump that differs is refused |
| `state.json` | the exporter's own, to go on from |

An ejabberd's dump is not in this format: it holds `mnesia.backup` (or `mnesia.tar`), `ejabberd.dump`
by `pg_dump`, and `found`, the part of the configuration that says where what is.
