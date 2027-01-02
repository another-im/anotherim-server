# Prosody

```sh
make setup SERVER=prosody DOMAIN=chat.example.org IP=203.0.113.7 ADMIN_USERNAME=ann TLS_CERTS=acme
```

What it does: [install.md](install.md#what-make-setup-does). Uploads need
your proxy, as with every server: [uploads.md](uploads.md).

It is Prosody 13.0.9's own package on Debian, unchanged, with modules added,
and eturnal beside it for calls. Registration is by invitation unless you choose
otherwise (below). What differs
from ejabberd is in [servers.md](servers.md).

## People and invitations

In the container (`docker compose --env-file state/<domain>/compose.env exec
prosody prosodyctl shell ...`):

```sh
invite create_account <domain>               # a link for one new account, any name, a week; scripts/invite.sh does it
invite create_account --admin ann@<domain>   # an administrator's; not a reserved name such as admin
invite create_reset ann@<domain>             # a new password by link, for who lost the account in the app; else prosodyctl passwd
user list <domain>
user delete ann@<domain>                     # her name is not registered again
user clients ann@<domain>                    # who has access to the account
quota usage ann@<domain>
quota trim <domain>
```

`prosodyctl` with options before the command (`--config ... register`) makes and deletes accounts past
the running server, and past the names kept of deleted ones: leave them out.

An administrator can make the first two in a client too. Everybody else invites
new people in the app, ten each, unless `ENABLE_INVITES=no`. A deployment from
202612.2 keeps what it had: administrators alone, unless `USER_INVITES=1` was given.

## Who may register

By invitation, unless you choose otherwise: `REGISTRATION` and
`REGISTRATION_VIA`, the same as on the other servers
([accounts.md](accounts.md#who-may-register)). Port 5443 must be open for the web
page of the CAPTCHA.

A room's owner can ask for a CAPTCHA before somebody joins:
[rooms.md](rooms.md#a-room-behind-a-captcha). That needs no setting.

## The modules

- From Prosody's community, at fixed versions: `mod_sasl2` with `_bind2`, `_sm`
  and `_fast` (with a fix of ours: a disabled account's login tokens end with it);
  `mod_client_management` (with a fix of ours);
  `mod_muc_moderation`; `mod_block_registrations`; with a gateway
  `mod_privilege`, with a patch of ours: it names the personal data a gateway
  may use, the bookmarks and for Delta Chat the OpenPGP public keys, and OMEMO
  device lists are not among it. The Telegram gateway may also make a user's
  bookmarks node keep more items (pubsub#owner, by node). On a Prosody of your own the community's module
  has no such choice; there, after any change of a gateway's rights, restart
  Prosody: after a reload the old ones can stay in force.
- Ours: `mod_apush`, `mod_account_quota` for messages, `mod_upload_quota` for files,
  `mod_upload_delete`, by which people delete files they sent, `mod_upload_content`; `mod_token_session`, `mod_password_fence`,
  `mod_sql_away`, by which PostgreSQL may be restarted under a running Prosody;
  `mod_tombstones_stored`, `mod_proxy65_flush`, `mod_offline_archived`,
  `mod_message_bounds`; the CAPTCHA and its page `mod_captcha_pow`,
  `mod_muc_captcha` for rooms; `mod_registration`, who may register;
  `mod_muc_sub`, by which a room rings a closed app; `mod_muc_account_gone`, by which
  a deleted account's rights in rooms go with it; `mod_push_fence`, which closes
  `push.<domain>` to other servers; with `ENABLE_GUESTS=yes` `mod_guests`.

## While PostgreSQL is away

You may restart it under a running Prosody. Until it is back, and up to a few seconds longer, whoever signs in is told to
come later, and a message is refused and its sender told; whoever is signed in stays so.

When its host is gone without a word (a dead machine, a cut line), Prosody stands still for some 20 seconds, everybody
with it, because its one process waits for each query. Whoever signs in or writes is told to come later then. After that
it tries again, 5 seconds at most and with a pause as long, and goes on by itself when the host is back.

A PostgreSQL whose host is there and which does not answer (frozen) holds up the whole of Prosody until it does. If that
happens, restart PostgreSQL.

## Our modules on a Prosody of your own

`make modules SERVER=prosody OUT=<folder>` lays them out, with a README: which
Prosody they are made for and where they go. No patch is needed: each is tested by
itself on Prosody 13.0 as prosody.im releases it, on files, SQLite and PostgreSQL
(`make test-prosody-alone`), and has a README with its options and what it needs.
We run them in our image alone, and give no support elsewhere.

## A stock Prosody without them

Nobody has to install anything of ours. another.im's app then has everything
but these extras:

- A notice says "New message", not from whom. A call comes as such a notice,
  twice, and does not ring. Muted chats and rooms on "mentions only" still wake
  the phone, and receipts and typing do too.
- A phone that has frozen the app gets the first message after about 30
  seconds, and later ones only when the connection is given up, minutes after.
- A sleeping phone is rung for rooms only until its session ends (Prosody's
  default 10 minutes after its first notice), and not after a restart of the
  server. MUX's rooms ring. Our `mod_muc_sub` on the rooms' component changes this.
- MUX and tackygram run beside it as components. Guests need our `mod_guests`.
  What Telegram lacks without `mod_privilege`: [telegram.md](telegram.md).
