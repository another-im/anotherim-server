# Accounts, logins, names

`ejabberdctl`, `prosodyctl` and `openfirectl` below run in the server's
container:

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl ...
docker compose --env-file state/<domain>/compose.env exec prosody prosodyctl ...
docker compose --env-file state/<domain>/compose.env exec openfire openfirectl ...
```

## The administrator

`make setup` makes it, under the name you give as `ADMIN_USERNAME`
([install.md](install.md#what-make-setup-does)). Nobody can register that name in an app.
It stays the administrator's when you run `make env` later. A new password for it:

```sh
... exec ejabberd ejabberdctl change_password ann <domain> <password>
... exec prosody prosodyctl passwd ann@<domain>
... exec openfire openfirectl password ann         # type it, then Enter
```

**If you made the deployment with `make env`,** do this right after the first `make
up`, once the server is up (`make status DOMAIN=<domain>`).

- **ejabberd**: `admin@<domain>` is the administrator, and only you can make it:

  ```sh
  docker compose --env-file state/<domain>/compose.env exec ejabberd \
      ejabberdctl register admin <domain> <password>
  ```

- **Prosody**: no name is an administrator's by itself. This prints a link that
  registers one, under a person's name. Do not take `admin`: it is a reserved
  name, and the link would not work.

  ```sh
  docker compose --env-file state/<domain>/compose.env exec prosody \
      prosodyctl shell invite create_account --admin ann@<domain>
  ```

- **Openfire**: the account `admin` is there from the first start. Its password
  is `ADMIN_PASSWORD` in `state/<domain>/openfire.env`, and is set to that again at every
  start. (After `make setup` that line is empty. The administrator is
  `ADMIN_USERNAME` alone, also in the console; an account `admin` beside it has no rights
  and a password nobody knows.)

Take a long random password (`openssl rand -base64 24`). The administrator can
set everybody's password, and nothing else stops a patient guesser. The
administrator may also run XEP-0133's commands from a client: passwords,
removing accounts, restarting the server.


## Making accounts

With one sign-on, `WITH_SSO=yes` ([sso.md](sso.md)), people get
their accounts at their first sign-in there. Nobody registers, invites or changes a
password in an app then; the rows "you make the account", "a new password", "remove
it" and "list them" stay yours.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| people register in an app | with an invitation, unless you choose otherwise: [below](#who-may-register) | the same | the same |
| an invitation from you | `scripts/invite.sh <domain>`, on the host | the same (good for a week) | the same |
| you make the account | `ejabberdctl register <name> <domain> <password>` | `prosodyctl adduser <name>@<domain>` | `openfirectl register <name>` |
| a new password | `ejabberdctl change_password <name> <domain> <password>` | `prosodyctl passwd <name>@<domain>` | `openfirectl password <name>` |
| remove it | `ejabberdctl unregister <name> <domain>` | `prosodyctl shell user delete <name>@<domain>` | `openfirectl unregister <name>` |
| list them | `ejabberdctl registered_users <domain>` | `prosodyctl shell user list <domain>` | `openfirectl users` |

- People with an account invite others in the app, ten accounts each. With
  `ENABLE_INVITES=no` only administrators do; others can still invite a contact who
  has an account. A deployment on Prosody from 202612.2 keeps what it had there, 0
  unless it was set.
- **Conversations** cannot register by a proof of work: it does not know it, and says
  only "Registration failed". Send its users [an invitation](#an-invitation), or ask
  for [a picture](#the-captcha) instead.
- **Gajim, Dino and Psi** show a form whose first line is a link to a web page. The
  page solves the proof of work and shows an answer; paste it into the form.
  There are 120 seconds to finish it. The page is the server's own, on port 5443,
  and works without the internet.
- On Prosody `prosodyctl shell invite create_reset <name>@<domain>` prints a link
  with which a person chooses a new password. It is for somebody who no longer
  has the account in the app: where it is still there, Conversations says "This
  account already exists" and does nothing.
- `prosodyctl shell user clients <name>@<domain>` lists who has access to an
  account.
- An account may have ten sessions at once on ejabberd.
- **With Nextcloud** ([nextcloud.md](nextcloud.md)) a new password and a removed
  account reach the chat alone: browsers and devices signed in to Nextcloud stay so,
  and the files are there. After either run
  `components/nextcloud/ctl.sh <domain> off <name>`. Whoever is given the name later
  does not get them.

### Who may register

`REGISTRATION` at `make env` says who makes an account in an app. It means the
same on each server, and you can change it at any time. A new deployment is
`restricted`, by invitation.

| `REGISTRATION` | who |
|---|---|
| `closed` | nobody; you make the accounts |
| `restricted` | who has one of the ways in `REGISTRATION_VIA` |
| `open` | everybody, robots too, without a proof and without a limit. Only with `ENABLE_FEDERATION=no`: other servers would soon block yours |

`REGISTRATION_VIA` names one or more ways. Who has one is not asked for another.

| way | who |
|---|---|
| `invite` | who has [an invitation](#an-invitation) |
| `captcha` | everybody after [a CAPTCHA](#the-captcha): a device that has worked for some seconds, or a person who reads a picture |
| `lan` | who comes from your own network, without a proof |

```sh
make env DOMAIN=<domain> IP=<address> REGISTRATION_VIA="invite captcha"
make up  DOMAIN=<domain>
```

- **One account an address in ten minutes** (`REGISTRATION_INTERVAL`), by every way
  but an administrator's invitation or yours (`scripts/invite.sh`): who uses one up does not
  wait. The ten minutes begin anew with each account, also with that one. A try that
  fails does not count. Where the server does not see the clients' addresses (rootless
  Podman, a proxy), that is one account in ten minutes for everybody else:
  [The clients' addresses](certificates-dns-ports.md#the-clients-addresses).
- With `captcha`, the invitations of somebody who was invited himself ask for the
  CAPTCHA too. Without it they simply count.
- With `ENABLE_INVITES=no` invitations made before by people who are no
  administrators stop working too.
- Without `invite` among the ways, or with `closed`, no invitation makes an account,
  and a link for a new password does nothing.
- With `WITH_SSO=yes` it is `closed`, and another word beside
  it is refused. It stays `closed` when you turn that off, until you say otherwise.
- After `closed`, `REGISTRATION=restricted` alone means by invitation again.
- `ENABLE_CAPTCHA=no` asks nobody for anything. A room whose owner wanted a CAPTCHA
  then lets everybody in.

**`lan`** needs your networks: `REGISTRATION_LAN="192.168.0.0/16 fd00::/8"`. They
are not guessed. Everybody on them counts, on the guests' Wi-Fi too. An address is
never taken for yours when it may be somebody else's: one of the container's own
network, the host's, the router's, or one that comes over the WebSocket. So nobody
counts where clients' addresses are hidden, and `make env` refuses `lan` with
rootless Podman, Docker Desktop and in a cluster. **Do not use `lan` with a TCP
proxy on another machine of your network in front:** the server cannot tell the
proxy from a person, and would let in everybody. `make check` asks the server for
a form from the host, and must not get one without a proof. Tried with
Docker 29 on Debian 13, by IPv4 and, with the `daemon.json` of [install.md](install.md),
by IPv6; without that file nobody counts by IPv6. Not tried: Podman as root.

### The CAPTCHA

One kind for the whole server, for registrations and for
[rooms whose owner wants one](rooms.md#a-room-behind-a-captcha):

| `CAPTCHA_TYPE` | what is asked | who can answer |
|---|---|---|
| `pow`, the default | the device computes for some seconds (`CAPTCHA_DIFFICULTY`) | our apps by themselves; others on a web page, whose answer goes into the app |
| `image` | the six characters in a picture | apps that show such a picture, as Conversations and ours do; others on the web page |

`ENABLE_CAPTCHA=no` asks nothing.

**A picture stops few robots.** A common program that reads text (tesseract 5.5) got 11 of
200 of ours right, as they came, and one trained for them will get most. The proof of
work costs a robot its time at each account, and an invitation keeps it out:
with the choice, take those.

- **Who cannot see the picture** needs an invitation, or an account made by you. There is
  no version to listen to.
- Capitals or small letters are the same. A picture is good for one answer. At a
  registration there are two minutes for it, counted from when the app connected: the server then closes a connection that has
  not signed in, so that strangers cannot hold many. In a room it is five. After a wrong answer, or too late, the app asks for a new form. An address may have 60 pictures a minute.
- With `image` there is no `CAPTCHA_DIFFICULTY`, and `make env` refuses one. Guests go on with
  a proof of work of their own ([guests.md](guests.md)): they have no form a picture could stand in.
- An image of the server from before 2026.12-5 does not know `image`. `make up` does not start it.

### An invitation

On the host, with any of the three servers:

```sh
scripts/invite.sh chat.example.org
```

It prints a link such as `xmpp:chat.example.org?register;preauth=...`, and with the
web client on a second one for a browser,
`https://web.chat.example.org/i/#xmpp%3A...`. Both are one invitation and make one
account together. Send one of them, or a QR code of it, by any way you trust: whoever
opens it first has the account.

- **The first is for an app.** It is no web address, so some mail programs and
  messengers do not make it a link one can press; then a QR code is easier.
- **The second opens the web client** ([web.md](web.md)), once that is set up. The
  person makes the account there, in the browser. The secret stands behind the `#`,
  which a browser sends to nobody, so no web server's log has it.

With the first the person installs Conversations, opens the link on the phone, or presses the
QR code's sign on Conversations' first screen and scans it. Conversations says
"You have been invited to chat.example.org", asks for a name, then shows a
password, which can be changed there, and is in. Dino 0.5 and Psi 2.1 do nothing
with such a link: there people register by `captcha`
(`REGISTRATION_VIA="invite captcha"`), or you make the account.

With more domains: `scripts/invite.sh chat.example.org b.example.org`, on ejabberd.

## Logging in

another.im's apps make a long random password at registration, keep it, and
log in with a token per device. A session on a token may not change the
password, so a stolen token never takes the account.

**A new password signs every other device out**, at once: its session, its
token and its push. Only the device that changed it stays, and is asked for the
new password at its next login. Push for a device the server does not know ends too. If you
set the password, everybody is out. So a
lost phone is shut out by a new password, or by itself in the list of devices
([below](#who-sees-the-devices)).

Other clients (Conversations, Dino, Gajim) log in with address and password.

- **"Could not change password" in Conversations**: from its second login on it
  too uses a token, so the server refuses the change. Best: change it in a client
  that logs in with the password (Gajim, Psi) or in another.im's app, or set it
  yourself with the command of the table above ("a new password"). Conversations is
  signed out then and says "Unauthorized" beside
  the account in "Manage accounts". The person opens the account there, types the
  new password and presses "Connect"; nothing is lost. Removing the account in
  Conversations and adding it again also works, in the session right after, but
  its OMEMO key and the history on the phone are lost.
- **"Wrong username or password" in Dino 0.5 on ejabberd**, though it is right:
  the account is from before 202612.1, and has no
  SCRAM-SHA-1 form of its password. Set the password once more; it may be the
  same one. The person does it in a client that gets in, or you do it with
  `ejabberdctl change_password`. In that case the password stands in your
  shell's history. A client that keeps trying is shut out after twenty
  attempts, with everybody behind its address, for ten minutes
  ([certificates-dns-ports.md](certificates-dns-ports.md)). On Prosody and
  Openfire there is nothing to do.
- **Prosody** takes PLAIN inside TLS from clients that do not know
  SCRAM-SHA-256, Dino 0.5 among them. The password then passes through the
  server at each login. It is not stored. Dino does not tell its user.
- ejabberd and Openfire never take PLAIN. The SCRAM-SHA-1 form they keep makes
  a weak password easier to guess for somebody who has stolen the database.

**Accounts from another server** ([migrate.md](migrate.md)) often have the
SCRAM-SHA-1 form of their password alone, and no form can be made from
another. On ejabberd give `make env ... LEGACY_SCRAM=yes` for them; it is kept, and
`0` ends it. Clients that sign in the old way are then offered SCRAM-SHA-1 and
nothing stronger, since the server cannot know yet who asks. Newer clients
(SASL2) are offered what the account has, and ours store the stronger forms at
their first sign-in. A password that is set anew has all three. How many
still have the old form alone:

```sql
SELECT server_host, count(*) FROM (SELECT server_host, username FROM users
    GROUP BY 1, 2 HAVING max(type) = 2) t GROUP BY 1;
```

Not built yet: logging in a new device by QR code, and a recovery code.

## Reserved names

No client registers one of 119 names, openly or by invitation: roles
(`admin`, `root`, `postmaster`, `abuse`, `support`), the server's own voice
(`info`, `noreply`, `official`, `moderator`) and its services (`conference`,
`upload`, `push`, `xmpp`). The list is the file
[`reserved-names`](../reserved-names). You may make such accounts yourself.
Accounts that exist stay.

For a list of your own:

```sh
cp reserved-names state/<domain>/reserved-names      # then edit it: one name a line
make env DOMAIN=<domain> IP=<address>
make up DOMAIN=<domain>
```

It replaces the default list whole. On ejabberd it must keep `admin`. Prosody
refuses look-alikes too, such as `аdmin` with a Cyrillic letter.

With `WITH_MUX=yes` ejabberd also refuses names of 16 digits or more: those are the
guests' ([guests.md](guests.md)).

## Deleted accounts

The name of a deleted account is not registered again, in a client, by an
invitation or by the operator's command, until you free it. What was the account's
on this server goes with it, but for [its files](#a-deleted-accounts-files). But
whoever got the name would get what others still tie to it: the Telegram link, rights
in rooms of other servers, places in people's contact lists, trust in keys. The client
is told "This username was used before and cannot be registered again"; an invitation
stays good for another name.

To give a name to somebody else: delete the account, if it is there still, then on the host,
while the server runs:

```sh
scripts/free-name.sh chat.example.org ann                    # asks once
```

It is the same on the three servers. It first ends what the parts that are on tie to the name, and
frees the name last. When one refuses or does not run, the name stays shut; mend that and give the
command again.

| part | what goes |
|---|---|
| Telegram | the link. The gateway ends it itself when it runs while the account is deleted; if it was off then, the link is there still, and the new person would read the old one's Telegram |
| MUX | rights in rooms, follows, invitation links; messages and rooms stay |
| Nextcloud | all files there, deleted for good; wait a minute more before you give the name away, else the new person may have no room there for up to an hour |
| mail | the mailbox, key and contacts, put aside and not deleted ([how](deltagram.md#mailboxes-of-deleted-accounts)). It takes up to a minute, and the gateway has to run |
| one sign-on | the tie to the person at the provider. Shut them there first: else their next visit makes the account anew |

- Telegram needs its gateway from 0.7-rc3 on, MUX 0.4-rc3. With an older one the name stays shut.
- **A part that is off now** keeps what it had for the day it is on again. The command stops there: turn
  the part on, or add `--leave tackygram` (or `mux`, `nextcloud`, `deltagram`, `sso`) when you know that
  it has nothing of that person.
- Which names are shut: `ejabberdctl list_tombstones <domain>`, `openfirectl tombstones`, `prosodyctl
  shell tombstones list <domain>`.
- The server's own command (`ejabberdctl remove_tombstone`, `prosodyctl shell tombstones free`, `openfirectl
  free`) frees the name alone. While MUX, Telegram or mail is on it refuses.
- A name that somebody has again already is refused: it would take that person's rooms and files.

What else there is to know:

- **On Openfire** what the account left is cleared some seconds after the deletion: personal
  data such as bookmarks, keys and avatar, block lists, messages that waited, contacts,
  pushes; for accounts deleted before this release too, after its first start. `scripts/free-name.sh`
  waits for it, and refuses and names what is left if it does not come about. After a
  deletion by SQL it also names rights in rooms, groups and the administration, and wants
  `--with-rights`. What stays: messages the other person of a chat still has
  in their own archive, and what was said in rooms. Who gets the name does not see them.
- **Free a name just before you give it away**: what somebody writes to it in between can
  reach the next owner.
- **A name that was given to somebody else before 2026.12-3**: let that person change the
  password once; it signs every other device out and ends its notifications. On Openfire
  they still see the messages of the one before.
- **A room whose only owner is gone** stays, with its history and members, without an
  owner. To give it one, on ejabberd: `ejabberdctl set_room_affiliation <room>
  conference.<domain> <name> <domain> owner`; on Prosody: `prosodyctl shell
  "muc:room('<room>@conference.<domain>'):set_affiliation(true, '<name>@<domain>', 'owner')"`.
  On Openfire the administrator becomes the owner by itself, if the room was in use
  since the server started; else, or to name somebody else: `openfirectl api POST
  chatrooms/<room>/owners/<name>`.
- On ejabberd `unregister` of a name that never existed reserves it too.
- Accounts deleted before the module ran are not protected.
- `expire` under `mod_tombstones` in `ejabberd.yml` (such as `365days`) lets
  names come back after that time, by themselves: whoever gets one then has what the parts keep.

### A deleted account's files

Files somebody sent are in other people's chats. When the account is deleted:

| | its files | until its name is freed | then |
|---|---|---|---|
| ejabberd | are deleted; their links are dead for everybody | - | - |
| Prosody, Openfire | stay, the links work | yours to count and delete, by the name | nobody's |

While the name is shut:

```sh
scripts/quota.sh chat.example.org files ann                    # how many, by age
scripts/quota.sh chat.example.org files ann 0 --delete         # all of them, for good; 365: those older
```

**To erase what somebody sent, do this before you free the name**; `scripts/free-name.sh` says how many
there are. Afterwards nobody can tell whose they were: whoever has the name later neither has them
nor can delete them, and they are in no account's quota. You can delete those by age alone:

```sh
scripts/quota.sh chat.example.org files --nobody               # how many, by age
scripts/quota.sh chat.example.org files --nobody 365 --delete  # those older than 365 days
```

**On Openfire nobody's files are also those of living people** in a deployment that began before 202612.1: until
then Openfire did not write down whose a file is ([uploads.md](uploads.md)). `--nobody 365 --delete` deletes these too, when
they are older than 365 days.

It is the same for accounts deleted under an older release. `scripts/quota.sh <domain> list` shows what
nobody's files take, under `null`.

## The quotas

**A new deployment has no limits**, and one person can fill the disk. Set them for
everybody with `make env ... QUOTA_FILES=1G QUOTA_MESSAGES=128M` and `make up`. A
deployment from before 2026.12-3 has just these, and keeps them.

| | what | for everybody | an account past it |
|---|---|---|---|
| `files` | what it sent in chats, and with [Nextcloud](nextcloud.md) its files there too, in one sum | `QUOTA_FILES` | keeps all its files; a new one is refused, and the client is told why |
| `messages` | the archive, with the messages of the [rooms they follow](rooms.md#following-a-room), offline messages, personal data (PEP, vCard, private storage) | `QUOTA_MESSAGES` | loses its oldest archived messages, once an hour; a new avatar, bookmark or the like that does not fit is refused |

An account can have limits of its own, before the server's, also where there are none for everybody. On the host, while
the server runs:

```sh
scripts/quota.sh chat.example.org get ann                  # her limits, and what she uses
scripts/quota.sh chat.example.org set ann files 5G         # 500M, 5G, unlimited; 0: she sends no files
scripts/quota.sh chat.example.org set ann messages 256M    # 1M or more, unlimited
scripts/quota.sh chat.example.org reset ann files          # the server's limit again
scripts/quota.sh chat.example.org reset ann                # ... for both
scripts/quota.sh chat.example.org list                     # who has limits of their own; what the gateways' files take
scripts/quota.sh chat.example.org files ann                # her files by age
scripts/quota.sh chat.example.org files ann 365            # those older than 365 days, counted
scripts/quota.sh chat.example.org files ann 365 --delete   # ... and deleted
```

- **Lowering `messages` deletes history for good.** When a limit is under what
  the account keeps, `set` and `reset` refuse and say so; `--yes` at the end
  does it. Lowering `files` deletes nothing.
- **The person is told in the chat, once at 80 and once at 95 per cent**, by a message from the server's own
  address, in English: what is used, and that the oldest messages go when it is full. It comes with the hourly run,
  so up to an hour late, and again only after the use was five points below that mark.
- On Prosody the archive alone is measured against `messages`, and by itself: no
  history goes to make room for personal data. `used` counts everything.
- What goes first is the oldest message of the account, from whatever chat: who
  follows loud rooms loses old private chats sooner. Give them more, or let them
  turn following off in the app.
- A change holds at once and survives a restart. The limits are in the
  server's database, so a backup has them and a cluster's nodes agree. They go
  with the account.
- With more domains write `ann@b.example`, and `list b.example`.

**With Nextcloud** the limit on files is one for both. `get` shows the two parts, `chats`
and `cloud`; a refusal in a chat names them too: "(1 GiB: chats 700 MiB, Nextcloud 324
MiB)". Each side holds the limit by itself, from what the other last said it has:

- Whoever sends to both at the same moment can pass the limit by what was under way,
  at the very worst by what was free. After that both refuse.
- While one side is away the other goes on, and what is there counts on.
- A file announced in a chat and never sent counts, in Nextcloud too, until it can no
  longer come: ten minutes, five on Openfire, and a minute more.
- For the first minute after somebody's first sign-in Nextcloud does not know what
  they have in chats, nor a limit of their own.
- In Nextcloud a file counts for the person who owns it, also when others put it
  into a folder they share. That shows after five minutes at most.
- The numbers are in `state/<domain>/files`, in a cluster in `.board` in `UPLOAD_DIR`:
  links that lead nowhere, `ls -l` shows a number each. They are counted anew from the
  files at least every hour: nothing there needs a backup or a repair.
- On Prosody that count goes through one person's files in one go, also where there is no
  limit, and Prosody does nothing else meanwhile: at most a thousandth of the time.

With one sign-on the provider may say a person's limits
([sso.md](sso.md#how-much-each-may-keep)); `scripts/quota.sh` then says so and changes nothing.

**For a program**, a billing system for instance: each command answers one line
of JSON and 0, or the reason on stderr and 1.

```json
{"account":"ann@chat.example.org","files":{"limit":5368709120,"own":true,"used":73400320},"messages":{"limit":134217728,"own":false,"used":1048576},"uploads":{"limit":5368709120,"own":true,"used":73400320}}
```

Sizes are bytes, a `limit` of `null` is unlimited, `own` says whether it is the
account's own. `uploads` is what `files` was called in 202612.1 and .2: as a word
and in the JSON it is there until 2027.02. `scripts/quota.sh` calls the server's own command, which you may call
yourself; no port is opened for it:

| ejabberd | Prosody | Openfire |
|---|---|---|
| `ejabberdctl account_quota_get ann <domain>` | `prosodyctl shell quota get ann@<domain>` | `openfirectl quota-get ann` |
| `account_quota_set ann <domain> files 5G no` | `quota set ann@<domain> files 5G` | `quota-set ann files 5G` |
| `account_quota_reset ann <domain> files no` (or `all`: both) | `quota reset ann@<domain> files` (or `all`) | `quota-reset ann files` (or `all`) |
| `account_quota_list <domain>` | `quota list <domain>` | `quota-list` |
| `account_quota_files ann <domain>`, `account_quota_files_delete ann <domain> 365 no` | `quota files ann@<domain> [365]` | `quota-files ann [365]` |
| - | `quota nobodys_files <domain> [365]` | `quota-files --nobody [365]` |

`yes` as the last word (on ejabberd in place of `no`) is scripts/quota.sh's `--yes` and
`--delete`. On ejabberd the admin API below has the same commands; each answers
the JSON as a string.

What the messages take by part, and trimming them now:

| | usage | trim now |
|---|---|---|
| ejabberd | `ejabberdctl account_quota_usage <name> <domain>` | `ejabberdctl account_quota_cleanup`, or `account_quota_cleanup_account <name> <domain>` |
| Prosody | `prosodyctl shell quota usage <name>@<domain>` | `prosodyctl shell quota trim <domain>` |
| Openfire | `openfirectl quota <name>` | `openfirectl quota-cleanup [<name>]` |

## Who sees the devices

Each user sees their sessions, tokens and push registrations in the app, and
ends them there. Ending one takes its token and its push away; only the
password lets that device back. A device not connected is remembered for 30
days, without its address.

## A directory of users

There is none. An organisation where everybody is meant to be found can turn on
ejabberd's own search (XEP-0055, `vjud.<domain>`): in `ejabberd/ejabberd.yml`,
under `mod_vcard`, replace `search: false` with the commented lines below it,
build an image and give it to `make env`.

**Not on a public server.** It lists everyone who wrote a name into their
vCard, asks nobody, has no limit, and answers other servers' users too: a gift
to spammers. Gajim and Psi can search it; Conversations and Dino cannot. With
LDAP, `db_type: ldap` and `ldap_search_fields` make any attribute searchable,
and the vCards are read-only.

## ejabberd's admin API

It listens on port 5280 inside the container and takes the administrator's
OAuth token alone:

```sh
C="docker compose --env-file state/<domain>/compose.env"
$C exec ejabberd ejabberdctl oauth_issue_token admin <domain> 3600 ejabberd:admin
curl -H "Authorization: Bearer <token>" -d '{"host":"<domain>"}' http://127.0.0.1:5280/api/registered_users   # in the container's network
```

`ejabberdctl` does the same without a token.
