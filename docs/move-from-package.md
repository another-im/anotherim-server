# Moving ejabberd from the package to the image

This is a plan for the person who looks after the server. Today ejabberd runs
from ProcessOne's Debian package, with PostgreSQL. After the move the same
ejabberd runs from our container image, on the same machine.

Only the program changes. The database, `ejabberd.yml`, the certificates and
the keys stay where they are, and both versions use them. That is why going back
takes seconds and loses nothing.

If you are setting up a new server, you want [install.md](install.md) instead.

## The plan

| | what you do | service | time |
|---|---|---|---|
| **Before**, steps 1–6 | check the server, get the image, write the systemd unit, make a backup | runs as usual | about half an hour; do it in advance if you like, but repeat step 6 just before the move |
| **The move**, steps 7–9 | stop the package, start the image | **down** | 5 to 16 seconds in our tests by script; by hand allow two minutes |
| **After**, steps 10–13 | check the numbers, then try it with a real phone | runs | 15 minutes |

You can stop at any point before step 7: nothing has changed yet. If something
goes wrong later, use [the way back](#the-way-back).

Pick a quiet hour, but one when somebody with a phone is awake to help test.
Tell people that their apps will reconnect once. Nobody has to sign in again.
A call in progress may drop.

### Do not use this plan if

- **your ejabberd is not 26.12.** The image has 26.12. Update the package first,
  on another day ([from 26.09](https://dev.another.im/another-im/anotherim-server/src/commit/e51ab2411681150aa3e9f09e25b588955921346a/docs/ejabberd.md#from-2609-to-2612-with-packages));
- you run a cluster. We have not tried it;
- accounts come from PAM, or the database is reached over ODBC;
- `ejabberd.yml` starts a program of yours (`captcha_cmd`, `extauth_program`).
  The image does not contain it.

If you have patched ejabberd or added modules, build your own image `FROM` ours
with those files in it, and use its name as `IMAGE` below.

### Names used here

`chat.example.org` is the domain, `chat-image` the new systemd unit, and
`/srv/chat` the directory for its files and the backup.

## Before the move

Work as root, in one shell, and keep it open until the end: later steps use the
variables set here. Compare what you see with what the step says. If it differs,
stop and find out why before you go on.

```sh
E=podman                                      # or docker
IMAGE=dev.another.im/another-im/anotherim-server:2026.12-10
H=$(readlink -f /opt/ejabberd); U=$(id -u ejabberd); G=$(id -g ejabberd)
M=$(ps -ww -o args= -C beam.smp | grep -o -- '-mnesia dir [^ ]*' | tr -d '"' | awk '{ print $3 }')
B=/srv/chat/backup
install -d -m 755 /srv/chat; install -d -m 700 $B
echo "home $H, user $U:$G, Mnesia $M"
```

This prints the home directory, the user and the Mnesia directory, for example
`home /opt/ejabberd, user 995:995, Mnesia /opt/ejabberd/database/ejabberd@localhost`.
**If one of them is empty, or Mnesia is not under `/opt/ejabberd`, stop.**

### Step 1. Check the version

```sh
ejabberdctl status        # ejabberd 26.12.0 is running in that node
```

### Step 2. Find what else controls ejabberd

Look for scripts, timers and certificate hooks that restart ejabberd:

```sh
grep -rlE 'ejabberdctl|ejabberd\.service|(start|stop|restart|reload) ejabberd' \
    /etc/cron* /etc/systemd/system /etc/containers /etc/letsencrypt /usr/local 2>/dev/null
```

You get a list of files, or nothing.

- `systemctl ... ejabberd` in any of them must say `chat-image` once the move is
  done. Write them down now.
- A unit with `Requires=ejabberd.service` stops together with the old server.
  Change that before the move.
- `ejabberdctl` keeps working, so scripts that only call it can stay as they are.

### Step 3. Find files outside /opt/ejabberd, and note the ports

```sh
grep -nE '^[^#]*[" ]/(etc|srv|var|home|usr|mnt)/' $H/conf/ejabberd.yml
ss -Hltnp | grep beam | awk '{ print $4 }' | sort -u | tee $B/ports
```

The first command shows lines of `ejabberd.yml` that point outside
`/opt/ejabberd`, such as an uploads directory. The container sees such a
directory only if you mount it, so list each one in `X`:

```sh
X=""                      # or: X="-v /srv/uploads:/srv/uploads -v /etc/letsencrypt:/etc/letsencrypt:ro"
```

If the path is a link, mount the directory it leads to as well: all of
`/etc/letsencrypt`, not only `/etc/letsencrypt/live/...`.

The second command shows the ports ejabberd listens on and saves them for step
10. We have not tried ports below 1024.

### Step 4. Get the image and test your configuration with it

This starts no server and opens no port. The image only reads your
`ejabberd.yml` and says whether it understands it.

```sh
$E pull $IMAGE
$E run --rm --entrypoint cat $IMAGE /etc/passwd |
    sed "s/^ejabberd:x:[0-9]*:[0-9]*:/ejabberd:x:$U:$G:/" > /srv/chat/passwd
grep "^ejabberd:x:$U:$G:" /srv/chat/passwd            # one line
cat > /srv/chat/check.sh <<'S'
r=$(ls -d /opt/ejabberd-*); cd /tmp
export EJABBERD_CONFIG_PATH=/opt/ejabberd/conf/ejabberd.yml ERL_CRASH_DUMP=/dev/null
"$(ls $r/erts-*/bin/erl)" -boot "$(ls $r/releases/*/start_clean.boot | sed 's/\.boot$//')" \
    -noshell -kernel logger_level none -pa $r/lib/*/ebin -mnesia dir '"/tmp"' -eval '
[application:ensure_all_started(A) || A <- [crypto, p1_utils, fast_yaml, xmpp, yconf, idna, jose]],
application:load(ejabberd), ejabberd_hooks:start_link(),
case ejabberd_config:load() of
  ok -> io:format("THE IMAGE TAKES THE FILE: ~B modules~n", [length(ejabberd_option:modules())]);
  E -> io:format("REFUSED: ~ts~n", [ejabberd_config:format_error(E)]) end, halt().' 2>&1 |
    grep -E "^THE IMAGE|^REFUSED" || echo "THE CHECK ITSELF FAILED"
S
run="--user $U:$G -v /srv/chat/passwd:/etc/passwd:ro -v $H:/opt/ejabberd $X"
$E run --rm -i --network none $run --tmpfs /tmp --entrypoint sh $IMAGE < /srv/chat/check.sh
```

The last line must be `THE IMAGE TAKES THE FILE: ... modules`. Otherwise stop.
`REFUSED: ... unknown ejabberd module: mod_x` means that the image does not have
that module. Remove it from the old server first, or add it to an image of your
own.

The `passwd` file gives the user inside the container the same number as on the
host. File owners stay as they are, and the old server can still read everything.

### Step 5. Write the systemd unit

It is only written here, not started.

```sh
cat > /etc/systemd/system/chat-image.service <<U
[Unit]
Description=ejabberd from the image
Wants=network-online.target
After=network-online.target postgresql.service docker.service ejabberd.service
Conflicts=ejabberd.service

[Service]
ExecStartPre=-$(command -v $E) rm -f chat-image
ExecStart=$(command -v $E) run --rm --name chat-image --network host --log-driver none --ulimit nofile=65536:65536 $run -e SPOOL_DIR=$M $IMAGE
ExecStop=$(command -v $E) stop -t 60 chat-image
TimeoutStopSec=90
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload; systemctl cat chat-image | grep ^ExecStart=
```

It prints the start command; check that your user number and directories are in
it. Three things in this unit matter:

- `--network host`: the new server uses the same ports, still finds a database on
  `localhost`, and sees the real addresses of clients.
- `Conflicts=` with `After=`: the two servers never run at the same time.
  Starting one stops the other first.
- `ExecStartPre=`: removes a container left over from a power cut.

### Step 6. Back up and write down the numbers

Do this right before the move. The database is assumed to be called `ejabberd`.

```sh
df -h $B; su postgres -c 'psql -At -d ejabberd -c "show server_version" \
    -c "select pg_size_pretty(pg_database_size(current_database()))"'      # the dump is smaller than this
cat > $B/counts.sql <<'Q'
select 'users', count(*) from users union all select 'contacts', count(*) from rosterusers
union all select 'rooms', count(*) from muc_room union all select 'push', count(*) from push_session;
Q
su postgres -c 'psql -At -d ejabberd' < $B/counts.sql | tee $B/counts
ejabberdctl connected_users_number | tee $B/online
parts() { ss -Htnp state established | grep beam | awk '{ print $3 }' | grep -E '^(127\.|\[::1\]|\[::ffff:127\.)' |
    grep -E ":($(sed 's/.*://' $B/ports | paste -sd '|'))\$" | sort | uniq -c; }
parts | tee $B/parts                # this machine's programs that are connected: how many, to which port
cp -a $H/conf $B/conf
su postgres -c 'pg_dump -Fc ejabberd' > $B/database.dump
su postgres -c 'pg_restore -l' < $B/database.dump | grep -c 'TABLE DATA'       # 30 or more
```

Check that there is more free space than the size of the database. The last line
must be 30 or more. In our tests 4.7 GB took under two minutes.

The server keeps running, so the dump holds what was there when it began. You
need it only if the database gets damaged; the way back does not use it. It
contains everybody's messages, so keep it private.

## The move

**The server is down from here until step 9 has finished.**

### Step 7. Stop the old server

```sh
date; systemctl stop ejabberd; systemctl is-active ejabberd      # inactive
systemctl mask ejabberd                                          # Created symlink ...
pgrep -u ejabberd -a beam.smp                                    # nothing
```

**Go on only if the last command prints nothing.** Two servers running on one
Mnesia directory destroy it.

### Step 8. Copy the Mnesia directory

It can be copied safely only now, while nothing writes to it.

```sh
cp -a "$M" $B/mnesia
```

### Step 9. Start the image

```sh
systemctl start chat-image
for _ in $(seq 60); do ejabberdctl status >/dev/null 2>&1 && break; sleep 1; done
ejabberdctl status; date                                         # ejabberd 26.12 is running in that node
```

The server is up again. If it has not started within a minute, look at
`journalctl -u chat-image -n 50` and take [the way back](#the-way-back). Look for
the cause afterwards, with the old server running.

## After the move

### Step 10. Compare ports and numbers, read the log

```sh
ss -Hltnp | grep beam | awk '{ print $4 }' | sort -u | diff $B/ports -      # nothing
su postgres -c 'psql -At -d ejabberd' < $B/counts.sql | diff $B/counts -    # nothing; "push" may differ by a few
tail -n 200 $H/logs/ejabberd.log | grep -E '\[(error|critical)\]'           # nothing you cannot explain
```

### Step 11. See that everything has come back

After a minute run `parts`. It must show the same ports as `$B/parts`: these are
the gateways and the push service. Restart any that is missing.

After five minutes compare `ejabberdctl connected_users_number` with
`$B/online`. Phones that are asleep come back later, so expect fewer at first.

### Step 12. Try it with a phone

- [ ] the app comes back without asking for the password
- [ ] an old chat and a room show their history
- [ ] an old picture opens, and a new one can be sent
- [ ] with the app closed, a new message rings the phone
- [ ] a call connects
- [ ] a message to another server arrives, and so does the answer

**Go back if** the numbers of step 10 are lower than before, fewer than half of
the people are online after ten minutes, or a gateway stays away after a restart.

### Step 13. Make it permanent

```sh
systemctl enable chat-image      # it starts with the machine
apt-mark hold ejabberd           # ejabberd set on hold.
```

Until you do this, the image does not start by itself after a reboot.

**Do not run `apt remove ejabberd`.** It deletes the user and the cookie, and the
package is your way back.

## The way back

Works at any point, also days later. It took 5 to 8 seconds in our tests.

```sh
systemctl disable --now chat-image
systemctl unmask ejabberd; systemctl start ejabberd
ejabberdctl status                   # ejabberd 26.12.0 is running in that node
```

Messages written in the meantime are kept, because both servers use the same
database and directory. Also undo what you changed in step 2, and run
`apt-mark unhold ejabberd`.

**This works until you install an image with a newer ejabberd than the package.**
A newer version may change the database at its first start. After that the only
way back is a dump, and everything written since is lost. Make a fresh dump right
before such an update.

## Living with the image

- **Updates.** Pull the new image and test it as in step 4. Put its name into
  `chat-image.service`, then run `systemctl daemon-reload` and
  `systemctl restart chat-image`.
- **Security fixes** no longer come with the package. Follow the releases of this
  repository.
- **Configuration** is still your `ejabberd.yml`, and `ejabberdctl reload_config`
  works as before. Our own modules do nothing until you name them there
  ([ejabberd.md](ejabberd.md)).
- **`ejabberdctl`** on the host belongs to the old package. Once the image has a
  newer ejabberd, use `podman exec chat-image ejabberdctl` (or `docker exec`).
- **Logs** are in the same file as before, and in `journalctl -u chat-image`.
- **The backup** can go once you are sure you will not need it:
  `rm -r /srv/chat/backup`.

## Why `make env` is not used

`make env` sets up a complete new deployment. It cannot take over a database
that already exists:

- it keeps the domain in every table, and a package's database usually does not;
- it offers stronger login methods, and accounts stored with SHA-1 only cannot
  use them, so some apps would be refused;
- it does not take over the login tokens in Mnesia, so apps would ask for the
  password;
- your own rules, ports and limits are not in it.

So do not run `make env` or `make pg-schema` on such a server.
