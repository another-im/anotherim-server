# Prosody

```sh
make env   SERVER=prosody DOMAIN=chat.example.org IP=203.0.113.7 CERTS=acme
make dns   DOMAIN=chat.example.org IP=203.0.113.7       # enter the records
make up    DOMAIN=chat.example.org
docker compose --env-file state/chat.example.org/compose.env exec prosody \
    prosodyctl shell invite create_account --admin ann@chat.example.org
make check DOMAIN=chat.example.org
```

The last but one prints the link the administrator registers with. Uploads need
your proxy, as with every server: [uploads.md](uploads.md).

It is Prosody 13.0.9's own package on Debian, unchanged, with modules added,
and eturnal beside it for calls. Registration is by invitation unless you open
it (below). What differs
from ejabberd is in [servers.md](servers.md).

## People and invitations

In the container (`docker compose --env-file state/<domain>/compose.env exec
prosody prosodyctl shell ...`):

```sh
invite create_account <domain>               # a link for one new account, any name, a week; ./invite.sh does it
invite create_account --admin ann@<domain>   # an administrator's; not a reserved name such as admin
invite create_reset ann@<domain>             # a new password by link, for who lost the account in the app; else prosodyctl passwd
user list <domain>
user delete ann@<domain>                     # her name is not registered again
user clients ann@<domain>                    # who has access to the account
quota usage ann@<domain>
quota trim <domain>
```

An administrator can make the first two in a client too. `USER_INVITES=1` at
`make env` lets every account invite new ones. There is no limit on them.

## Registration open to everybody

```sh
make env DOMAIN=<domain> IP=<address> OPEN_REGISTRATION=1
make up  DOMAIN=<domain>
```

Anybody then registers in an app, after a proof of work, as on ejabberd: one
account an address in ten minutes (`REGISTRATION_TIMEOUT`), the difficulty is
`POW_DIFFICULTY`. Our apps solve it by themselves. Gajim shows a link to
`https://<domain>:5443/captcha/...`, whose page solves it; port 5443 must be
open. Conversations needs an invitation. `OPEN_REGISTRATION=0` closes it again.
Tried with libtacky, which our apps are built on, with test clients and in
Chromium. **Dino fails**: it answers on a new connection, and this release takes the
answer only on the one that asked. Make the account for its users. Gajim: not tried.

A room's owner can ask for the same proof before somebody joins:
[rooms.md](rooms.md#a-room-behind-a-proof-of-work). That needs no setting.

## The modules

- From Prosody's community, at fixed versions: `mod_sasl2` with `_bind2`, `_sm`
  and `_fast` (with a fix of ours: a disabled account's login tokens end with it);
  `mod_client_management` (with a fix of ours);
  `mod_muc_moderation`; `mod_block_registrations`; with a gateway
  `mod_privilege`, with a patch of ours: it names the personal data a gateway
  may use, the bookmarks and for Delta Chat the OpenPGP public keys, and OMEMO
  device lists are not among it. On a Prosody of your own the community's module
  has no such choice; there, after any change of a gateway's rights, restart
  Prosody: after a reload the old ones can stay in force.
- Ours: `mod_apush`, `mod_account_quota`, `mod_token_session`,
  `mod_tombstones_stored`, `mod_proxy65_flush`,
  `mod_message_bounds`; the proof of work's page `mod_captcha_pow`,
  `mod_muc_captcha` for rooms and, with `OPEN_REGISTRATION=1`,
  `mod_register_pow`; `mod_push_fence`, which closes
  `push.<domain>` to other servers; with MUX `mod_guests`.

## Our modules on a Prosody of your own

`make modules SERVER=prosody OUT=<folder>` lays them out, with a README: which
Prosody they are made for and where they go. You are on your own there: we run
them in our image alone.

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
  server. MUX's rooms ring. Our module does not change this.
- MUX and tackygram run beside it as components. Guests need our `mod_guests`.
  What Telegram lacks without `mod_privilege`: [telegram.md](telegram.md).
