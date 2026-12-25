# Moving a 0.1.x deployment

0.1.0 and 0.1.1 keep accounts in mnesia and the archive in SQLite. This line
keeps both in PostgreSQL, so a deployment is moved by hand, with the steps
below. You do not have to: a 0.1.x deployment on `IMAGE=...:0.1` goes on
working.

**What comes along:** accounts with their passwords, contacts, the whole
archive, messages waiting for somebody offline, vCards, bookmarks, OMEMO keys,
avatars, block lists, rooms with history, owners and members, uploads, push
registrations.

**What does not:** device tokens, so everybody signs in once more with their
password; OAuth tokens; unused invitations. Dino 0.5 logs in only after the
account's password is set once more ([accounts.md](accounts.md), "Logging in").

**Not tried:** a 0.1 deployment with MUX or a gateway; `CERTS=acme` (expect a
new certificate to be asked for); graphical apps; push and calls after the
move; more than 17 accounts and 300,000 archived messages.

The server is away from step 3 to the end of step 6. The import of 300,000
messages took under half a minute. In the commands, `<project>` is
`COMPOSE_PROJECT_NAME` in `state/<domain>/compose.env`. Run them all in one
shell, in the directory the deployment is run from.

1. **A full copy first.** It is the way back. The copy and all that follows go
   into `move-files`, which no other user can enter: it will hold every
   password verifier and every message.

   ```sh
   mkdir -m 0700 move-files
   E=docker                           # or podman: the engine this deployment runs on (the one make uses)
   make down DOMAIN=<domain>
   copy() { $E run --rm -v "$1:/v:$2" -v "$PWD/move-files:/b:z" docker.io/library/python:3-slim tar -C /v "$3" "/b/$4.tar" .; }
   copy <project>_database ro -cf database        # <project>: COMPOSE_PROJECT_NAME in compose.env
   copy <project>_uploads ro -cf uploads
   copy "$PWD/state/<domain>" ro,z -cf state      # (cp would lose the group that apushd reads its files by)
   tar -tf move-files/database.tar | grep -q ejabberd.sqlite || echo "database.tar is NOT the deployment's volume: stop here"
   make up DOMAIN=<domain>
   ```

   If it says "stop here", the engine or the project's name is wrong and the
   copy is of an empty volume. (To put a volume back, empty it, then
   `copy <project>_database rw -xpf database`.)
2. **The export, with the 0.1 server running.** `ejabberdctl export2sql` does
   not work on 0.1.x; this calls the same export inside the server:

   ```sh
   C="$E compose --env-file state/<domain>/compose.env"
   $C exec -T ejabberd sh -c 'echo "ejd2sql:export(<<\"<domain>\">>, \"/opt/ejabberd/database/export.sql\")." |
       $(ls /opt/ejabberd-*/erts-*/bin/erl_call) -n ejabberd@localhost -c "$(cat /opt/ejabberd/.erlang.cookie)" -e' < /dev/null   # answers {ok, ok}
   $C exec -T ejabberd cat /opt/ejabberd/database/export.sql < /dev/null > move-files/export.sql
   echo; echo "accounts on the server: $($C exec -T ejabberd ejabberdctl registered_users <domain> < /dev/null | wc -l)"
   echo "accounts in export.sql: $(grep -i '^insert into users(' move-files/export.sql | awk -F"'" '{ print $2 }' | sort -u | wc -l)"
   $C logs ejabberd 2>&1 | grep "Failed export"      # says nothing when all is well
   ```

   The two numbers must be the same, and the last line must print nothing.
   Otherwise do not go on; the 0.1 server still runs.
3. **Stop it and take this tree**, right after step 2. What changes in between
   does not come along.

   ```sh
   $C down
   git checkout <this release's tag>
   ```
4. **The archive**, which is in SQLite:

   ```sh
   $E run --rm --network none -v <project>_database:/db:ro \
       -v "$PWD/ejabberd/move-01/archive.py:/archive.py:ro,z" docker.io/library/python:3-slim \
       python3 /archive.py /db/ejabberd.sqlite > move-files/archive.sql      # <project>: COMPOSE_PROJECT_NAME in compose.env
   ```
5. **The new deployment on the same state directory, and its tables.** Nobody
   can reach the server yet. This `make env` takes this line's images.

   ```sh
   make env DOMAIN=<domain> IP=<address> MOVED_FROM_01=1
   make pg-schema DOMAIN=<domain> SERVER_TABLES=1      # says: made; the server is not running
   ```
6. **The import, and the first start.** The chain stops at the first error and
   then starts no server.

   ```sh
   P='psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
   { grep -qi '^insert into users' move-files/export.sql && tail -n 1 move-files/archive.sql | grep -qx 'COMMIT;' ||
       { echo "export.sql has no accounts, or archive.sql is cut: nothing was imported; make them again (steps 2 and 4)"; false; }; } &&
   $C exec -T postgres sh -c "$P -1 -f -" < move-files/export.sql &&
   $C exec -T postgres sh -c "$P -f -" < move-files/archive.sql &&
   $C exec -T postgres sh -c "$P -1 -f -" < ejabberd/move-01/sequences.sql &&
   make up DOMAIN=<domain>
   ```

   If it says a file is empty or cut, nothing was written: make the file again
   (step 4; for `export.sql` the way back, then step 2). If it stops later, read the error and start from an empty
   database: `$C down`, `$E volume rm <project>_postgres`, then step 5 and this
   one. The archive is never imported twice.
7. **Take the files away**, once you are sure you will not go back:

   ```sh
   $E run --rm -v <project>_database:/v docker.io/library/python:3-slim rm -f /v/export.sql
   rm -rf move-files
   ```

   The mnesia files and the SQLite file in the old volume `database` are no
   longer used.

**The way back.** The 0.1 deployment then has what it had. `$C` and `copy` are
those of the steps.

```sh
$C down
git checkout v0.1.1
mv state/<domain> move-files/state.new
mkdir -m 0700 state/<domain>
copy "$PWD/state/<domain>" rw,z -xpf state
make up DOMAIN=<domain>
```

Before a second try remove what the first left: `$E volume rm
<project>_postgres` and `move-files/state.new`.
