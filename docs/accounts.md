# Accounts, logins, names

`ejabberdctl`, `prosodyctl` and `openfirectl` below run in the server's
container:

```sh
docker compose --env-file state/<domain>/compose.env exec ejabberd ejabberdctl ...
docker compose --env-file state/<domain>/compose.env exec prosody prosodyctl ...
docker compose --env-file state/<domain>/compose.env exec openfire openfirectl ...
```

## The administrator

**Do this right after the first `make up`,** once the server is up (`make status
DOMAIN=<domain>`).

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
  is `ADMIN_PASSWORD` in `state/<domain>/openfire.env`.

Take a long random password (`openssl rand -base64 24`). The administrator can
set everybody's password, and nothing else stops a patient guesser. The
administrator may also run XEP-0133's commands from a client: passwords,
removing accounts, restarting the server.


## Making accounts

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| people register in an app | yes, after a proof of work; one per address in 10 minutes | with an invitation; with `OPEN_REGISTRATION=1` as on ejabberd | yes, after a proof of work; one per address in 10 minutes |
| an invitation from you | `./invite.sh <domain>`, on the host | the same (good for a week) | the same |
| you make the account | `ejabberdctl register <name> <domain> <password>` | `prosodyctl adduser <name>@<domain>` | `openfirectl register <name>` |
| a new password | `ejabberdctl change_password <name> <domain> <password>` | `prosodyctl passwd <name>@<domain>` | `openfirectl password <name>` |
| remove it | `ejabberdctl unregister <name> <domain>` | `prosodyctl shell user delete <name>@<domain>` | `openfirectl unregister <name>` |
| list them | `ejabberdctl registered_users <domain>` | `prosodyctl shell user list <domain>` | `openfirectl users` |

- People with an account invite others in the app, ten each. On Prosody an
  invitation from a user adds a contact, and makes accounts only with
  `USER_INVITES=1`. That is off because Prosody sets no limit: one invited
  stranger could make accounts without end.
- An invited person registers without the proof of work. The people they invite
  in turn have to solve it. On Prosody with `OPEN_REGISTRATION=1` and
  `USER_INVITES=1` it is the same: somebody's first ten invited accounts need no
  proof, the next ones do. An administrator's never do. Accounts from before
  that setting count as not invited.
- **One address, one account in ten minutes.** Where the server does not see the
  clients' addresses (rootless Podman, a proxy), that is one account in ten
  minutes for everybody: see [The clients'
  addresses](certificates-dns-ports.md#the-clients-addresses).
- **Conversations** cannot register openly: it has no proof of work, and says
  only "Registration failed". Send its users [an invitation](#an-invitation).
- **Gajim, Dino and Psi** show a form whose first line is a link to a web page. The
  page solves the proof of work and shows an answer; paste it into the form.
  There are 120 seconds to finish it. The page is the server's own, on port 5443,
  and works without the internet. Dino can do it on ejabberd alone: on Prosody and
  Openfire make the account for its users.
- On Prosody `prosodyctl shell invite create_reset <name>@<domain>` prints a link
  with which a person chooses a new password. It is for somebody who no longer
  has the account in the app: where it is still there, Conversations says "This
  account already exists" and does nothing.
- `prosodyctl shell user clients <name>@<domain>` lists who has access to an
  account.
- An account may have ten sessions at once on ejabberd.

### An invitation

On the host, with any of the three servers:

```sh
./invite.sh chat.example.org
```

It prints one line, a link such as
`xmpp:chat.example.org?register;preauth=...`. It makes one account. Send it as it
is, or as a QR code, by any way you trust: whoever opens it first has the
account. It is no web address, so some mail programs and messengers do not make
it a link one can press; then a QR code is easier.

The person installs Conversations, opens the link on the phone, or presses the
QR code's sign on Conversations' first screen and scans it. Conversations says
"You have been invited to chat.example.org", asks for a name, then shows a
password, which can be changed there, and is in. Dino 0.5 and Psi 2.1 do nothing
with such a link: there people register openly, or you make the account. With Dino
on Prosody or Openfire always make it: it cannot register there.

With more domains: `./invite.sh chat.example.org b.example.org`, on ejabberd.

## Logging in

another.im's apps make a long random password at registration, keep it, and
log in with a token per device. A session on a token may not change the
password, so a stolen token never takes the account. Changing the password
ends every token.

Other clients (Conversations, Dino, Gajim) log in with address and password.

- **"Could not change password" in Conversations**: from its second login on it
  too uses a token, so the server refuses the change. Best: change it in a client
  that logs in with the password (Gajim, Psi) or in another.im's app, or set it
  yourself with the command of the table above ("a new password"). A session that
  is open stays open; at the next login Conversations says "Unauthorized" beside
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

With `ROOMS=mux` ejabberd also refuses names of 16 digits or more: those are the
guests' ([guests.md](guests.md)).

## Deleted accounts

The name of a deleted account is never registered again. Whoever took it would
get what others still tie to it: the Telegram link, rights in rooms, places in
people's contact lists, trust in keys. The client is told "This username was
used before and cannot be registered again"; an invitation stays good for
another name. To give a name free:

| | list | free one |
|---|---|---|
| ejabberd | `ejabberdctl list_tombstones <domain>` | `ejabberdctl remove_tombstone <name> <domain>` |
| Openfire | `openfirectl tombstones` | `openfirectl free <name>` |

- On ejabberd `unregister` of a name that never existed reserves it too.
- Accounts deleted before the module ran are not protected.
- `expire` under `mod_tombstones` in `ejabberd.yml` (such as `365days`) lets
  names come back after that time.

## The quotas

An account has two limits:

| | what | unless you set another | an account past it |
|---|---|---|---|
| `uploads` | the files it sent in chats | 1 GiB (`UPLOAD_QUOTA`) | keeps all its files; a new one is refused, and the client is told why |
| `messages` | the archive, offline messages, personal data (PEP, vCard, private storage) | 128 MiB (`MESSAGE_QUOTA`) | loses its oldest archived messages, once an hour; a new avatar, bookmark or the like that does not fit is refused |

An account can have limits of its own, before the server's. On the host, while
the server runs:

```sh
./quota.sh chat.example.org get ann                  # her limits, and what she uses
./quota.sh chat.example.org set ann uploads 5G       # 500M, 5G, unlimited; 0: she sends no files
./quota.sh chat.example.org set ann messages 256M    # 1M or more, unlimited
./quota.sh chat.example.org reset ann uploads        # the server's limit again
./quota.sh chat.example.org list                     # who has limits of their own; what the gateways' files take
./quota.sh chat.example.org files ann                # her files by age
./quota.sh chat.example.org files ann 365            # those older than 365 days, counted
./quota.sh chat.example.org files ann 365 --delete   # ... and deleted
```

- **Lowering `messages` deletes history for good.** When a limit is under what
  the account keeps, `set` and `reset` refuse and say so; `--yes` at the end
  does it. Lowering `uploads` deletes nothing.
- A change holds at once and survives a restart. The limits are in the
  server's database, so a backup has them and a cluster's nodes agree. They go
  with the account.
- With more domains write `ann@b.example`, and `list b.example`.

**For a program**, a billing system for instance: each command answers one line
of JSON and 0, or the reason on stderr and 1.

```json
{"account":"ann@chat.example.org","uploads":{"limit":5368709120,"own":true,"used":73400320},"messages":{"limit":134217728,"own":false,"used":1048576}}
```

Sizes are bytes, a `limit` of `null` is unlimited, `own` says whether it is the
account's own. `quota.sh` calls the server's own command, which you may call
yourself; no port is opened for it:

| ejabberd | Prosody | Openfire |
|---|---|---|
| `ejabberdctl account_quota_get ann <domain>` | `prosodyctl shell quota get ann@<domain>` | `openfirectl quota-get ann` |
| `account_quota_set ann <domain> uploads 5G no` | `quota set ann@<domain> uploads 5G` | `quota-set ann uploads 5G` |
| `account_quota_reset ann <domain> uploads no` | `quota reset ann@<domain> uploads` | `quota-reset ann uploads` |
| `account_quota_list <domain>` | `quota list <domain>` | `quota-list` |
| `account_quota_files ann <domain>`, `account_quota_files_delete ann <domain> 365 no` | `quota files ann@<domain> [365]` | `quota-files ann [365]` |

`yes` as the last word (on ejabberd in place of `no`) is quota.sh's `--yes` and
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
