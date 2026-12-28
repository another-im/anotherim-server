# Delta Chat and mail

[deltagram](https://dev.another.im/another-im/deltagram) makes every account of
your domain a mail address, `name@<domain>`, with a mailbox. People chat with
[Delta Chat](https://delta.chat) users from their XMPP app, and read and write
ordinary mail in a mail program or in the app. The version is 0.1-rc5,
a pre-release.

**Turned on, this host is the mail server of your domain.** All mail for
`<domain>` comes here and no longer to where it goes now.

**Whoever has an account can send mail to the whole world as `name@<domain>`,
signed by you.** Where strangers may make an account, a few of them can bring
your address and your domain on block lists, and then nobody's mail or Delta Chat
message arrives. So with `REGISTRATION=open`, or `captcha` among the ways of
`REGISTRATION_VIA`, `make env` wants `ENABLE_MAIL_FOR_STRANGERS=yes`. By invitation, the
default, it asks nothing. An
account's mail may go to 100 recipients elsewhere in an hour and 500 in a
day, sealed Delta Chat mail to 5000 and 20000. That slows an abuser and does not
stop many accounts.

## Before you turn it on

- **Port 25 must be open to the world, in and out.** Many hosting providers
  block it. Ask yours first: without port 25 inwards no Delta Chat user reaches
  you, and there is no way around that. Outwards there is one:
  [through another server](#through-another-server).
- **Make the accounts of your present mail addresses first.** Whoever registers
  `ann` gets the mail for `ann@<domain>` once the MX record points here.
- **`admin`, `administrator`, `webmaster`, `hostmaster`, `postmaster` and `abuse`
  must be yours or nobody's.** Whoever reads their mail can get a certificate for
  your domain. Nobody can register these names; `make check` names those that
  exist from before.
- **Nothing else may use ports 25, 465, 993 and 995.** Many systems run a small
  mail server of their own (`ss -ltn` shows it): remove it.
- **A certificate from a public CA** for `<domain>`. Delta Chat's
  servers deliver to no other.
- **DNS records and the reverse name (PTR)** of your address, which your hosting
  provider sets.
- **Docker, or Podman 4.6 or later as root.** Debian 12 has an older one. Rootless Podman hides the clients' addresses:
  one stranger who guesses passwords could then keep new mail programs out for
  everybody, and neither SPF nor the block lists can judge a sender.
- The mail ports are open on IPv4 alone: over IPv6 the engine would show all
  clients as one address. Mail servers and programs then take IPv4.
- Disk: up to 1 GiB a mailbox, unless you set `QUOTA_MESSAGES`, and some memory: about 100 MB at rest.

## Turning it on

```sh
make env DOMAIN=<domain> IP=<address> WITH_MAIL=yes MAIL_ADMIN=<account>
make dns DOMAIN=<domain> IP=<address> WITH_MAIL=yes       # MX, SPF, DKIM, DMARC and the rest: enter them
make up  DOMAIN=<domain>                                # everybody is disconnected for half a minute
make check DOMAIN=<domain>
```

`MAIL_ADMIN` is the account that gets the mail for `postmaster@` and `abuse@`; it
has to be there. The mail server goes by the name `<domain>`, with the chat
server's certificate.
Open TCP 25, 465, 993 and 995. If the domain has an SPF record already, add `mx`
to it: a name has one only.

**Back up `state/<domain>/deltagram/`**, apart from the volumes: the master key
and the DKIM key ([update-backup.md](update-backup.md)).

**Then write `invite` to `delta.<domain>` from your own account.** The gateway learns
how to ask the server who has an account once somebody has written to it, and again
after each of its restarts. Before that, mail for an account it does not know yet is
put off: another server sends it again by itself, a mail program shows an error.

`make env ... WITH_MAIL=no` and `make up` turn it off. The mailboxes, the keys and
the Delta Chat contacts stay, and a backup still takes them. Wait until nothing is
on its way (`docker compose --env-file state/<domain>/compose.env exec mailhost
postqueue -p`): after two days without the mail server it goes back as a failure.
Change the MX record too, or mail for your domain finds nobody. Turned on again,
web mail has to be named again (`WITH_WEBMAIL=yes`).

## For your users

- **Mail program**: the user name is the whole address, the password the XMPP
  password. IMAP on 993, POP3 on 995, sending on 465, all with TLS. The Delta Chat
  app signs in the same way.
- **Delta Chat**: write `invite` to `delta.<domain>` and pass on the link it
  answers with, or send it the link somebody gave you. After that the two chat.
  Nobody can be reached by the bare address before.
- **Ordinary mail** comes as messages from `email.<domain>`, and is in the
  mailbox.
- `mailbox` written to `delta.<domain>` says how full the mailbox is, `status`
  the rest.

The new password holds for mail at once. **A mail program that is signed in is put out within a
minute** when the account has a new password or is shut or deleted; with more than 200 accounts that
have one open it can take up to three minutes. For five minutes the old password can still sign in, and is put out
the same way. At once, in the directory of the deployment:

```sh
docker compose --env-file state/<domain>/compose.env exec mailhost adapter kick ann@<domain>
```

## Settings

| setting of `make env` | what it does | default |
|---|---|---|
| `MAIL_ADMIN` | the account for `postmaster@` and `abuse@` | needed |
| `ENABLE_MAIL_FOR_STRANGERS` | `yes`: strangers who make an account may send mail | needed where they can |
| `QUOTA_MESSAGES` | the size of a mailbox, [below](#how-full-a-mailbox-may-be) | 1 GiB for a mailbox alone |
| `MAIL_SIZE` | the largest mail, at most `128M`. A file grows by a third in it | 100 MiB |
| `MAIL_OUT_TLS` | `may`: do not look at DANE when sending | `dane` |
| `MAIL_SMARTHOST`, `MAIL_SMARTHOST_USER` | the server every mail leaves by, `NAME:PORT`, and who we are there: see below | none |
| `MAIL_SMARTHOST_SECRET_FILE` | a file with the password there and nothing else, copied once; or `MAIL_SMARTHOST_PASSWORD` in the environment | none |
| `MAIL_BLOCKLISTS` | the DNS block lists a sending server is looked up in, [below](#block-lists); `none` turns them off again | none |
| `MAIL_OUT_OPEN` | how many recipients elsewhere an account's mail may have in an hour and in a day, `HOUR/DAY`; a 0 in place of a number is no bound for it, `0/0` none at all | `100/500` |
| `MAIL_OUT_SEALED` | the same for sealed Delta Chat mail; each line in a group counts every member | `5000/20000` |
| `WITH_WEBMAIL` | `yes`: web mail | `no` |
| `WEBMAIL_PORT`, `WEBMAIL_NET` | its port on this host's loopback; the first three numbers of its own small networks | 5450, `10.254.25` |

A renewed certificate reaches the mail server within two hours by itself.

Any other setting goes as a `KEY=value` line into
`state/<domain>/deltagram/env` (the gateway) or `state/<domain>/mailhost/env`
(the mail server); `make env` keeps it.
`DELTAGRAM_IN_STRANGERS` in the first is how much mail strangers together may send
to one account in a day, `500/500MiB` (mails/size) by default.

## How full a mailbox may be

Strangers fill a mailbox, not only its owner. So **it holds 1 GiB where nobody
named a size**, though chats have no limit then. `QUOTA_MESSAGES` names one, also
`unlimited`, for both: a person's chat messages on the XMPP server and their mail,
each up to that size. They are not added up.

- **Mail is never deleted.** A mailbox that is full refuses new mail: the
  sender's server tries again for some days, then the sender gets it back.
- The person is told in the chat at 80 and at 95 per cent, and can delete old
  mail by the command Mailbox at `delta.<domain>` or in a mail program.
- One person: `scripts/quota.sh <domain> set ann messages 5G`, for the chats and the
  mailbox. (Set by the server's own command, the mailbox learns it at the next
  `make env`.)
- For the chat messages **a lower number deletes the oldest ones**.

## In a cluster

With `ENABLE_CLUSTER=yes` mail runs on the one host with `ENABLE_CLUSTER_PARTS=yes`, and goes
on when the ejabberd of that host stops. Since `<domain>` is the address of every
node there, the mail server has a name of its own, **`mail.<domain>`**: `make dns`
prints its records, and the certificate must name it. Addresses stay
`name@<domain>`. Mail programs take `mail.<domain>` as the server.

Port 5222 of every node must be reachable from that host by the private
addresses: the mail server asks there about passwords.

While that host is away there is no mail; other servers try again for some days.
To move it: `make env ... ENABLE_CLUSTER_PARTS=no` and `make up` there, copy the volumes
`mailboxes`, `mailqueue` and `deltagram` and the directories `deltagram/` and
`mailhost/` of `state/<domain>/`, `ENABLE_CLUSTER_PARTS=yes` on the new host, then the A
record of `mail.<domain>` and the reverse name. **Never on two hosts at once.**
This was not run on separate machines.

## Through another server

When your hosting provider blocks port 25 outwards, give the
account you have at a mail provider:

```sh
make env DOMAIN=<domain> IP=<address> MAIL_SMARTHOST=smtp.example.net:587 \
    MAIL_SMARTHOST_USER=me@example.net MAIL_SMARTHOST_SECRET_FILE=/root/smtp-password
```

- Port 587 with STARTTLS, or 465 with TLS. The certificate must be good for the name
  you give; else nothing is sent, and the mails wait.
- **SPF**: the domain's record must also allow that server. Its provider says what to
  add before `-all`, mostly `include:<a name>`. We sign with DKIM as before.
- It must let your whole domain send, not one address alone, and may count and limit
  your mails. It can read every mail that is not encrypted.
- What it refuses goes back to the writer. When it refuses our password the mails
  wait, two days at most; `make check` says so, and how many wait.
- The password is in `state/<domain>/mailhost/secret/` alone. `make show` and the logs
  do not have it.
- `MAIL_SMARTHOST=` (empty) ends it.

Whether port 25 is open outwards cannot be seen from here, and nobody is asked
unasked. `make check DOMAIN=<domain> MAIL_CHECK_TO=<a mail server you may ask>` tries
that one. Else the first mail that finds no way out says it, in the mail server's log
and at `make check`, and names this setting.

## Block lists

Off, unless you name one. A block list keeps much spam out: mail from an address on it
is refused at the door. For that the list is asked about every server that brings you
mail, so **its operator sees the address of each of them**, not the mail or whom it is
for. To turn one on:

    make env ... MAIL_BLOCKLISTS=zen.spamhaus.org

That is Spamhaus's, free for small, non-commercial use through a name server of your
own. Several names are separated by commas; the setting is kept, and `none` turns it off.

It works only where the mail server sees the real address of the sender, so not
behind a proxy that hides it, nor with rootless Podman.

## Web mail

`WITH_WEBMAIL=yes` adds Roundcube on `127.0.0.1:5450`. Your TLS proxy makes it
`https://webmail.<domain>/`:

```nginx
location / {
    proxy_pass http://127.0.0.1:5450;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto https;
    client_max_body_size 101m;
}
```

Without `X-Forwarded-For` all visitors share one limit on wrong passwords.

## Wrong passwords

The mail server asks the XMPP server about every password, and counts wrong ones
itself: ten an hour from one address, twenty an hour at one account. Then it
refuses without asking. Places where somebody signed in before are not held off
by a stranger's guesses, and chat is not touched.
The mail server forgets those places when it starts again. While somebody is
guessing at an account just then, its owner gets in from a network the guesses do
not come from.

## What the gateway may do

`delta.<domain>` puts Delta Chat contacts into your users' contact lists, keeps
their groups as bookmarks and publishes the OpenPGP key it holds for them. It can
send nothing as them, and is not told who is online. `email.<domain>` may do nothing of
it. Of a user's other personal data on the server, the OMEMO device list for one,
the gateway can change nothing.

For somebody whose app has no OpenPGP key the gateway makes one and holds it, so
**your server can read those chats**. `keys off` written to `delta.<domain>` ends
it.

## Limits

- One domain: the first.
- Files that come in by mail or from Delta Chat count for nobody's `QUOTA_FILES`:
  they are the gateway's. `scripts/quota.sh <domain> list` says what they take on the disk.
- What is said in a Delta Chat group comes into the chat with whoever said it; an
  answer goes to that person alone. This is so for clients without a key of
  their own.
- Everybody becomes a new person to their Delta Chat contacts when their key
  changes.
- No filter against spam but a block list, if you name one. Ordinary mail shows in XMPP only when it passed SPF or
  DKIM.
- Names with other letters than ASCII have no mail.
- Calls between the two: ringing was tried, sound was not.
- It was never run on a real domain on the internet yet. The rest is in
  deltagram's [Known limits](https://dev.another.im/another-im/deltagram/src/branch/main/docs/features.md#known-limits).

## What the logs hold

The mail server writes a line for each mail and each sign-in: the senders' and
recipients' addresses, the clients' IP addresses, sizes and times. No password and no
text. They are the container's log (`make logs`), kept as long as your engine keeps
logs. Say so in your privacy notice.

## Mailboxes of deleted accounts

After an account was gone for three days its mailbox is moved aside, never
deleted, and with it what the gateway keeps: the key, contacts and files. (With
`SERVER=prosody` only by hand, as below: that server does not say for sure who is gone.) The
name stays closed meanwhile ([accounts.md](accounts.md#deleted-accounts)). `scripts/free-name.sh`
does it before it frees a name, and waits up to a minute until the gateway has followed: the new
person then begins empty, and gets nothing of the old one's. By hand, in the directory of the deployment:

```sh
dc() { docker compose --env-file state/<domain>/compose.env "$@"; }
dc exec mailhost adapter aside ann@<domain>         # by hand, before the name is free
dc exec mailhost adapter aside-list                 # those moved aside
dc exec mailhost adapter restore ann@<domain>       # put one back
dc exec mailhost adapter aside-purge 30             # delete those older than 30 days
```

## From 0.0.6

**Back up first, before `make env`** ([update-backup.md](update-backup.md)), with
the tree you run now.

That gateway was a mail server itself. `make env` with `MAIL_ADMIN=` takes its
place: the users' store, the master key and the DKIM key are kept, and the mail
server comes beside it. `LEGACY_MX` is gone: mail stays here in mailboxes. A
`SMARTHOST` is taken over as `MAIL_SMARTHOST`, when it was a name and no address:
its certificate is checked now.

0.1 cannot send what still waits in the old gateway's queue. `make env` looks
before it writes anything; the old gateway stops for some seconds. If mails wait
there it says how many, writes nothing, and the old gateway goes on sending. Then
either run it again later, or give those mails up with the same `make env ...
DROP_OLD_QUEUE=1`: they are never sent, and `make up` logs each. `make up` looks
once more.

The MX record, the certificate and the PTR stay `<domain>`'s.

There is no way back but the backup: an older gateway cannot hand out the larger
mails that came since.
