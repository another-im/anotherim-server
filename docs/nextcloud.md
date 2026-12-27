# Files (Nextcloud): experimental

`WITH_NEXTCLOUD=yes` puts [Nextcloud](https://nextcloud.com) beside the server, with
ejabberd, Prosody and Openfire alike, at `https://cloud.<domain>`. Everybody
with an account signs in with their XMPP address and password and has a place
for files. Set how much: `QUOTA_FILES=1G`. What they do in the first
minute, to give to them: [nextcloud-first-minute.md](nextcloud-first-minute.md).

The files lie in an S3 store ([store.md](store.md)): RustFS, which comes with it, or
one of yours. **It is a trial. RustFS is young, and here it runs on one disk and can
repair nothing: your backup is the only protection.** Do not let it hold the only
copy of anything.

## Turning it on

```sh
make env DOMAIN=<domain> IP=<address> WITH_NEXTCLOUD=yes
make dns DOMAIN=<domain> IP=<address>      # now with cloud.<domain>
make up  DOMAIN=<domain>                   # the first start takes some minutes
```

For a store of your own instead of RustFS add `S3_ENDPOINT` and its fellows
([store.md](store.md)) to the first line, now: the files are not moved later.

Then pass `cloud.<domain>` to it from your TLS proxy. With nginx:

```nginx
server {
    listen 443 ssl;
    server_name cloud.chat.example.org;
    ssl_certificate     /etc/letsencrypt/live/cloud.chat.example.org/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/cloud.chat.example.org/privkey.pem;
    client_max_body_size 1g;
    location / {
        proxy_pass http://127.0.0.1:5449;
        proxy_request_buffering off;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto https;
    }
}
```

- `X-Forwarded-For` is needed. Wrong passwords are counted by it; without it
  ten different ones of anybody's shut everybody out for an hour.
- `proxy_request_buffering off` is needed too. Without it nginx stores whatever
  anybody sends, a gigabyte each, before Nextcloud is asked who they are.
- Files past 1 GB go in pieces, as Nextcloud's own apps send them.
- When the chat server's certificate is not from a public authority, or that of a store
  of yours, add `TLS_CA_BUNDLE=<its CA>` to `make env` ([settings.md](settings.md));
  after `make certs-selfsigned` that is `state/<domain>/ca.pem`.

## Settings

| setting of `make env` | what it does | default |
|---|---|---|
| `QUOTA_FILES` | what each person may store, here and in chats together; `unlimited`, or `0`: nothing ([accounts.md](accounts.md), "The quotas"). **With a limit, Nextcloud empties a person's trash and old versions before their two weeks** when files here and in chats fill it; the files themselves stay | `unlimited` |
| `NEXTCLOUD_TOTAL` | the most for everything together; past it uploads are refused | `20G` |
| `NEXTCLOUD_KEEP_FREE` | an upload that would leave less than this free on the disk is refused; the chat's database may be on it | `2G` |
| `ENABLE_NEXTCLOUD_LINKS` | `yes`: public links, always with a password and gone after seven days | `no` |
| `NEXTCLOUD_PORT` | the port on the host's loopback, for your proxy | 5449 |
| `NEXTCLOUD_MEMORY` | the most Nextcloud itself may take | `1g` |

They are put back at every start, so change them here and not on the web page.
One person's own number is set by `scripts/quota.sh`, once for chats and Nextcloud.

```sh
scripts/quota.sh <domain> set ann files 5G                # at once, here and in chats
components/nextcloud/ctl.sh <domain> usage          # who stores how much
components/nextcloud/ctl.sh <domain> usage ann      # ann's files, and what she has on the XMPP server
components/nextcloud/ctl.sh <domain> off ann        # shut her out; her files stay
components/nextcloud/ctl.sh <domain> on ann         # and back
components/nextcloud/ctl.sh <domain> delete ann     # her files too, for good
components/nextcloud/ctl.sh <domain> same ann       # her chat account was made anew: she has her files again
```

## What to know

- **With one sign-on** ([sso.md](sso.md)) Nextcloud's page has a button, "Sign in with
  your company account". Who has their account shut is out here too, with every
  browser and device, the next time its background job runs, a device up to ten
  seconds later. So is who made a new
  password on the page, and the former holder of an account you gave to another,
  whose files the new one does not get.
  Who signs in here with the new password before the job has run is asked once more.
  Seen on the three servers.
- **An account removed on the XMPP server, or a changed password:** browsers and
  devices that are signed in **stay signed in**. After either, and when a password
  was stolen, run `ctl.sh <domain> off <name>`: it signs all of them out for good.
  `on` then lets the person sign in anew.
- **A deleted account's name given to somebody else** does not open the files of
  the one before: the new person is refused, and the page says why. Then
  - `ctl.sh <domain> delete <name>` deletes the old files, and the new person comes in.
    Until it is through nobody signs in under the name. If it breaks off, run it again;
  - `ctl.sh <domain> same <name>` is for the same person, whose account was made
    anew: **whoever signs in next under the name has the files.**

  Nextcloud knows them apart by a mark in the account's private storage on the chat
  server, which goes when the account is deleted. It is in the chat server's backup,
  so a restore brings it back. Only who began with Nextcloud after that backup was
  made needs `same`, and who empties or changes the mark in their private storage.
- **Every sign-in with the chat password asks the chat server.** Nextcloud's apps
  do not: they get a password of their own. For a program that has only name and
  password make one on the page too (Settings, Security).
- **Nobody has a limit of their own until you set one**, so one person can fill
  `NEXTCLOUD_TOTAL`, after which nobody can store. Give `QUOTA_FILES`, a small one where
  anybody can register.
- Names with other characters than a to z, digits and `. _ -`, or longer than 64
  characters with the domain, cannot sign in; Nextcloud's log says so, the page
  only that the password is wrong. The same goes for some passwords with emoji.
- **The page shows as much room as chats leave:** with a limit of 1 GB and 300 MB sent in
  chats it says 700 MB. The number there may be five minutes old; an upload is refused
  by the right one. Files sent in chats are never shown in Nextcloud, whose key does
  not open their bucket. Messages have a limit of their own ([accounts.md](accounts.md)).
- Deleted files and old versions stay for two weeks at most and are not in the
  quota. They are tidied every five minutes to about as much as the quota has
  left, **so they go earlier when the person's chats fill the room**; until then they
  can take more. `NEXTCLOUD_TOTAL` counts them. It too is measured every five minutes
  and can be passed in between; RustFS itself stops at twice of it. In a store
  elsewhere set such a limit on the bucket yourself, not a lower one. An upload in pieces that is
  never joined is in no person's quota for a day either.
- An upload that does not say its size, as macOS Finder's, is refused (411).
- A password is in no database and no log of Nextcloud's.
- Wrong passwords are bounded before the XMPP server is asked: ten an hour from an
  address, twenty at an account. A phone left with an old password repeats one
  and the same: that is one try, and shuts nobody out. Nextcloud counts besides,
  for links' passwords and `admin`: 300 in half an hour from an address.
- While the XMPP server is away nobody new signs in: they are told to try again
  later (503), and it does not count against them. Who is signed in goes on.
- With several `DOMAINS` only the first domain's accounts can sign in.
- **Shut:** the app store, sharing with other Nextclouds, a list of who has an
  account, sign-up. Nextcloud and RustFS ask nobody for updates and send nobody
  statistics, so new versions are yours to look for.
- Nextcloud has no way to the XMPP server's containers. Only the small sign-in
  program has, and it can do nothing there but ask whether a password is right, and
  with that password read or write the account's mark.
  Somebody who broke into Nextcloud would still reach the internet, and what this
  host offers to everybody.
- It took 430 MB of memory with one person using it, RustFS 100 of them, and
  takes 3.3 GB of disk before the first file. Leave 1.5 GB and 6 GB free.
- The administrator is `admin`, an account of Nextcloud's own. The password is
  in `state/<domain>/nextcloud/admin-password` and is read at the first start
  only. **While that start installs, for a minute or so, this password and the one
  of Nextcloud's database stand in the host's process list.** Where other people can
  log in to the host, change the administrator's afterwards, on the page.

## In a cluster

With several ejabberd hosts ([cluster.md](cluster.md)) Nextcloud runs on one of them,
the one with `ENABLE_CLUSTER_PARTS=yes`; its proxy and the record of `cloud.<domain>` belong to
that host.

- Its files need a store all hosts have, so `S3_ENDPOINT` ([store.md](store.md)):
  RustFS is refused in a cluster.
- It asks whichever node lives for a password. When one goes, or has lost its
  database, signing in goes on with the next. All of them together have 12 seconds:
  when several are slow or cut off at once, a right password may be told to come later.
- A node that is cut off from the others keeps the passwords it knew for up to two
  hours: until then an old one, or a removed account's, may still be right there.
- Take a host that is lost for good out of `CLUSTER_NODES`. While a node cannot be
  asked, a name nobody has gets "come later" and a wrong password "wrong", so a
  stranger can find out who has an account.
- When its own host is lost, so are its database and settings: they are in that host's
  [backup](update-backup.md) alone. Without them the files in the store are worth nothing.

## Without the internet

Once the images are there Nextcloud starts, restarts and works in a LAN alone. No
part of it asks for a name outside the deployment, and its pages load everything
from `cloud.<domain>`. The LAN needs its own DNS for that name, and a certificate
its browsers and apps trust. The apps come from the shops or from nextcloud.com:
fetch them before.

## Backup

[The server's backup](update-backup.md) takes Nextcloud whole with everything
else: run that. The files are in the volume `rustfs` under numbers; their names,
owners and folders are in `nextcloud-db`. **One without the other is worth
nothing**, so see that the list it prints has both. A store of your own
(`S3_ENDPOINT`) is not in it: save the bucket at the same time, by your own means.

## Restore

This puts Nextcloud's three volumes, its settings and its bucket in RustFS back
from one backup, over what is there or where nothing is left. What other parts
keep in RustFS is not touched. **Files and changes since the backup are lost.** On a
new host first do what [update-backup.md](update-backup.md), "On a new host",
says. Use the tree the backup was made with. If the part is off, turn it on with
`make env`. Paste the lines at the head of that page, then:

```sh
B=backup/20261225-031500          # the one to restore
IP=203.0.113.7                    # the server's address, as at make env
( set -e
  for v in nextcloud nextcloud-data nextcloud-db rustfs; do tar -tf $B/$v.tar >/dev/null; done
  tar -tf $B/rustfs.tar | grep -x ./nextcloud/
  tar -tf $B/state.tar | grep -x ./nextcloud/env
  make down DOMAIN=$D
  $E run --rm -i -v "$PWD/state/$D:/v:z" $TAR sh -c 'rm -rf /v/nextcloud && tar -C /v -xpf - ./nextcloud' < $B/state.tar
  make env DOMAIN=$D IP=$IP WITH_NEXTCLOUD=yes       # takes the settings that came back with it
  for v in nextcloud nextcloud-data nextcloud-db; do
      $E run --rm -i -v ${P}_$v:/v $TAR sh -c 'find /v -mindepth 1 -delete && tar -C /v -xpf -' < $B/$v.tar
  done
  $E run --rm -i -v ${P}_rustfs:/v $TAR sh -c 'rm -rf /v/nextcloud && tar -C /v -xpf - --no-recursion ./ --recursion ./nextcloud' < $B/rustfs.tar
  echo "NEXTCLOUD IS RESTORED"
  make up DOMAIN=$D
)
```

Without the line "NEXTCLOUD IS RESTORED" do not start it: read the error and run
this again. The backup is only read. With a store of your own leave out the lines
with `rustfs` and put the bucket back yourself. To have the chat back meanwhile: `make env
... WITH_NEXTCLOUD=no`, `make up`.

**Run `ctl.sh <domain> off <name>` again for everybody you shut out since the
backup**: the passwords of their devices are back with it.

## Updating

`make update` and `make up` keep the versions this tree names, and `make update`
brings the sign-in program's fixes. A newer tree names
newer ones: back up, take the tree, then `make env` and `make up`. Nextcloud goes
up one major version at a time and never back. The store comes with
its own updates ([store.md](store.md)).

## When it does not start

`docker compose --env-file state/<domain>/compose.env logs nextcloud` says why:

| it says | do |
|---|---|
| the store of the files does not answer or does not open its bucket | RustFS: see `logs rustfs`; a full disk is the first guess. A store of your own: the answer stands behind it |
| config.php is damaged | **everybody's files are still there: remove nothing.** Put that one file back, below |
| an error of PHP's in config.php | it is damaged too: the same |
| the store of the files is not the one it filled | the volume `rustfs` was lost, or `S3_ENDPOINT` names another place: restore all of it, or put the setting back |
| the store has the files of another | the store is there and the rest was lost: restore all of it. Do not empty the store |
| it is in maintenance mode, after an update that was cut short | start it again: `make down`, `make up`. The start goes on with the update and ends that mode |
| no config.php and the store is empty | if anybody ever used it, both were lost: restore all of it. If this was its first start: remove it, then `make up` |

Lines in RustFS's log about a scan that did not finish are harmless while files
are being written: it tries again. So are the first cron's lines `Could not
resolve OCA\...`: the jobs of apps that are turned off here, each named once.

While RustFS is away people see their list of files, and an error for each one
they open or send. What was not taken has to be sent again.

## A damaged config.php

A crash at the wrong moment can leave Nextcloud's `config.php` empty. It hardly
ever changes, so the one from any backup of the same Nextcloud version will do, and
nothing stored since is lost. Paste the lines at the head of
[update-backup.md](update-backup.md), then:

```sh
B=backup/20261225-031500          # the newest one
( set -e
  tar -tf $B/nextcloud.tar | grep -x ./config/config.php
  $E run --rm -i -v ${P}_nextcloud:/v $TAR tar -C /v -xpf - ./config/config.php < $B/nextcloud.tar
  echo "config.php IS BACK"
  dc restart nextcloud nextcloud-cron
)
```

## Turning it off

```sh
make down DOMAIN=<domain>
make env  DOMAIN=<domain> IP=<address> WITH_NEXTCLOUD=no
make up   DOMAIN=<domain>
```

Its data stays, and `WITH_NEXTCLOUD=yes` brings everything back. While it is off **the
server's backup does not take its data**: make one before.

## Removing it

**This deletes everybody's files, for good.** What other parts keep in RustFS stays.
Turn it off first, as above. Paste the lines at the head of
[update-backup.md](update-backup.md), then:

```sh
( set -e
  $E volume rm ${P}_nextcloud ${P}_nextcloud-data ${P}_nextcloud-db
  $E run --rm -v "$PWD/state/$D:/v:z" $TAR rm -rf /v/nextcloud
  make down DOMAIN=$D
  $E run --rm -v ${P}_rustfs:/v $TAR rm -rf /v/nextcloud /v/.rustfs.sys/buckets/nextcloud
  make up DOMAIN=$D
  echo "NEXTCLOUD IS REMOVED"
)
```

With a store of your own leave out the line with `rustfs` and empty the bucket there.

## What was tried, and what not

By our tests, on one machine, with Podman, on 25 and 26 December 2026:

| seen working | on |
|---|---|
| signing in, wrong passwords and their bounds, the chat server away, quotas, links, shutting an account | ejabberd, Prosody, Openfire |
| a deleted account's name given to somebody else: no file for them, by any way in; `delete`, also broken off in the middle and run again; `same`; `scripts/free-name.sh` | the same |
| with one sign-on (our own Keycloak): the button, signing in with the page's password, sessions ending when somebody leaves or makes a new password, no files of who had the account before | the same |
| one limit for these files and those sent in chats | the same, and three nodes of an ejabberd cluster |
| backup and restore by this page's lines, a damaged `config.php`, removing it; the store away for a while; a newer version of our app | ejabberd, Prosody, Openfire |
| 32 requests at once, each with the chat password: nobody is refused. On ejabberd and Openfire that costs little, on Prosody up to 10 seconds a request | the same |
| the chat server's PostgreSQL away: somebody new is told to come later, not that the password is wrong | ejabberd |
| the page in a real browser (31 files sent), an app's way of signing in, a file given to somebody, all of it without the internet | ejabberd |
| the chat's files and Nextcloud's in one RustFS: neither sees the other's, each restored alone | ejabberd |
| the files in another S3 store: Garage, behind a certificate that `TLS_CA_BUNDLE` alone knows | ejabberd |
| each container killed; all of them stopped and started in three orders | ejabberd |
| an update of Nextcloud from 35.0.3 to 35.0.4 and of RustFS from 1.0.7 to 1.1.0 | ejabberd |
| in a cluster of three nodes: signing in, also after the node that was asked is killed or has lost its database; all three away | ejabberd |

**Not tried:** Docker; two machines, for the cluster too; the real phone and desktop
apps; a certificate of a public authority; many people at once; a provider
other than Keycloak together with Nextcloud, or one sign-on with it in a cluster.

## Licences

`components/nextcloud/signin/` is deltagram's `xmppcheck`, GPL-3.0. All else here,
the app in `components/nextcloud/app/` too, is MPL 2.0 as the rest of this
repository. Nextcloud itself is AGPL-3.0 or later, RustFS Apache-2.0.
