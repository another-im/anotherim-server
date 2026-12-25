# Our modules for a Prosody of your own

For a server you keep yourself, without the rest of anotherim-server: one
Debian package, `prosody-modules-anotherim`, for Prosody 13 (Debian 13's
13.0.1, or `prosody` from packages.prosody.im; Lua 5.4). Nobody needs it:
a stock Prosody serves the app. It adds what is below.

```sh
apt install ./prosody-modules-anotherim_<version>_all.deb
```

It enables nothing and restarts nothing. You name the modules you want in
the `VirtualHost`'s section, where they add to the global list:

```lua
VirtualHost "example.org"
    modules_enabled = { "apush"; "tombstones_stored" }
```

then `prosodyctl check config` and `systemctl restart prosody` (a reload
does not load a module newly named: Prosody 13.0 reads that list at its
start alone). A module
that lacks what it needs says so once in the log and does nothing. The log
is `/var/log/prosody/prosody.log`.

Changing from Debian's Prosody to packages.prosody.im's keeps the package and
its modules. Mind Prosody's own file there: if you never edited
`/etc/prosody/prosody.cfg.lua`, the new package replaces it with one that
does not read `conf.d`.

**Removing**: take the names out of the configuration, `systemctl restart
prosody`, `apt remove
prosody-modules-anotherim`. (The other way round Prosody runs too, and logs
an error for each module it no longer finds.)

| module | gives | needs beside it |
|---|---|---|
| `mod_apush` | notifications for the another.im apps that say who wrote | an App Server; Prosody's `cloud_notify`, `smacks` |
| `mod_account_quota` | storage quotas per account: for messages, and for the files sent | for messages `storage = "sql"`, PostgreSQL or SQLite; for files Prosody's `http_file_share` |
| `mod_guests` | anonymous logins for the guests of group rooms | rooms: MUX, or a MUC service |
| `mod_token_session` | no password change with a device's token alone | `mod_sasl2_fast` |
| `mod_tombstones_stored` | a deleted name refused at once | Prosody's `tombstones` (loaded with it) |
| `mod_proxy65_flush` | file transfers through `proxy65` that finish | Prosody's `proxy65` |
| `mod_message_bounds` | a limit on the size and structure of a message | nothing |
| `mod_register_pow` | registration open to everybody, behind a proof of work | Prosody's `register_ibr`, `invites`, `invites_register`, its HTTPS port |
| `mod_muc_captcha` | rooms behind a proof of work | `mod_captcha_pow` on the domain, Prosody's rooms |
| `mod_captcha_pow` | the challenges of those two, and their web page | Prosody's HTTPS port |

Each works without the others, but for the last three.

## mod_apush

The phone's notification names the sender and counts the messages, sealed
so that only the phone can read it; no wake-ups for receipts and typing;
muted chats stay quiet; a chat read elsewhere takes its notice back.
Details and options: `mod_apush.md` beside this file.

It needs an **App Server**, which talks to Google and Apple. The app picks
it:

- by default the public one, `push.another.im`. Nothing to set up;
  federation must be on (`s2s`).
- or your own [apushd](https://dev.another.im/another-im/apushd), as a
  component named `push.<domain>`: the app finds it in the domain's
  services. A closed iPhone rings for calls only with one of your own,
  which takes your own app keys.

```lua
modules_enabled = { "smacks"; "cloud_notify"; "apush" }     -- the first two are on by default

-- your own App Server alone:
Component "push.example.org"
    component_secret = "<the one in apushd's settings>"
```

See that it works: the log says `apush: ready` at start, `apush
registration at push...` when the app connects, `apush: message push to
push...` when somebody writes to a closed app.

## mod_account_quota

128 MiB an account for PEP (avatars, bookmarks, keys), private storage,
offline messages and the message archive. Hourly an
account past it loses its oldest archived messages; a PEP publish that
cannot fit is refused.

```lua
storage = "sql"                          -- global; PostgreSQL or SQLite (3.43 on)
modules_enabled = { "account_quota" }
account_quota = 134217728                -- bytes, the default
```

Moving a server from the internal storage to SQL is Prosody's own matter
(`prosodyctl migrator`), and Prosody's archive must be kept for longer than
its default week (`archive_expires_after`) for a quota to matter.

**The files.** Named on the upload service too, it bounds what an account
stores there: a file past the limit is refused, saying so, and none is
deleted. Without `upload_quota` there is no limit. Prosody's own quota of a
day is 100 MB unless you set it:

```lua
upload_quota = 1073741824                -- bytes, or "unlimited", the default; beside account_quota
Component "upload.example.org" "http_file_share"
    modules_enabled = { "account_quota" }
    http_file_share_daily_quota = 1073741824
    http_file_share_expires_after = "never"      -- its default is a week
```

Prosody keeps an upload under 10 MiB in memory and refuses it at its end if it
took more than ten minutes. `http_max_content_size = 16384`, global, mends that.
**Not with `mod_bosh`** or another module that takes HTTP requests with a body:
it is their limit too, and larger ones would be cut off.

With `upload_delete = true` beside it (off unless set) people may delete files
they uploaded, with a client that can: as proposed for XEP-0363 (xsf/xeps 1584,
not adopted yet). With `http_file_share_global_quota` a deleted file counts there
until Prosody's weekly count.

An account's own limits, while Prosody runs:

```sh
prosodyctl shell quota get ann@example.org
prosodyctl shell quota set ann@example.org uploads 5G        # a size, unlimited, or 0: none
prosodyctl shell quota set ann@example.org messages 256M     # `yes` after it when that deletes messages
prosodyctl shell quota reset ann@example.org uploads
prosodyctl shell quota list example.org
prosodyctl shell quota files ann@example.org 365 yes         # deletes files older than a year; without yes counts them
```

See that it works: `account_quota: ready: 134217728 bytes an account`, and
`prosodyctl shell quota usage ann@example.org`; `quota trim example.org`
does the hourly work now.

## mod_guests

Whoever opens a room's link without an account joins it: an anonymous login
on your domain for one session, under a random name of digits. It costs a
proof of work of a few seconds, is limited to 20 an address a minute and
1000 at once, writes to the rooms alone (no users, no other servers, no
uploads), and leaves nothing behind.

```lua
modules_enabled = { "guests" }
guests_services = { "mux.example.org"; "conference.example.org" }   -- where guests may go
guests_pow = 6                           -- hex digits; 0 none
```

It is for [MUX](https://dev.another.im/another-im/mux) with its web app; a
MUC service of Prosody's own works too. An account whose name is 16 digits
or more would be taken for a guest by MUX: such names can no longer be
registered in band.

See that it works: `guests: welcome in ...` in the log, and `ANONYMOUS`
among the mechanisms of a stream over TLS.

## mod_token_session

With `mod_sasl2_fast` a device signs in with a token instead of the
password. Whoever steals the token could change the password and take the
account; this refuses it (`not-allowed`). A session that gave the password
may change it.

```lua
modules_enabled = { "sasl2"; "sasl2_bind2"; "sasl2_sm"; "sasl2_fast"; "token_session" }
```

See that it works: `token_session: ready`.

## mod_tombstones_stored

Prosody's `tombstones` keeps the names of deleted accounts from being
registered again. In 13.0 a name deleted since the last start can be; this
closes that. Prosody's next line has the fix, and then this can go.

```lua
modules_enabled = { "tombstones"; "tombstones_stored" }
```

See that it works: `tombstones_stored: ready`; delete a trial account and
register its name again: refused.

## mod_proxy65_flush

In 13.0 a file sent through `proxy65` can stop at its last block until the
sender hangs up, and the transfer fails. This sends it on at once.

```lua
modules_enabled = { "proxy65_flush" }    -- with Component "proxy.example.org" "proxy65"
```

See that it works: `proxy65_flush: ready`.

## mod_message_bounds

A message from a client, another server or a component that is larger than
256 KiB, has more than 4096 elements (or as many attributes) or is nested
deeper than 64 levels is refused: its sender gets `policy-violation`, nobody
else gets it, and it is not archived. Another server and a component may send a
little more (4096 bytes, 64 elements, 8 levels). A presence is held to the same
and dropped; what is published to a node, and the event it becomes, is held to
the levels and to twice the elements. A vCard counts as
published. Any other iq,
and what another server's archive sends to who asked it, is held to the levels
alone.

The connection stays, unless Prosody's own `c2s_stanza_size_limit` is reached
first, which is for every stanza and the same 256 KiB by default.

```lua
modules_enabled = { "message_bounds" }
message_max_size = 262144                -- global; these are the defaults, 0 is no limit
message_max_elements = 4096
message_max_depth = 64
```

Named for one host it works on all of them. See that it works:
`message_bounds: ready` in the log.

## mod_register_pow, mod_muc_captcha, mod_captcha_pow

Anybody registers in an app after their device has computed for some seconds
(XEP-0158's field `SHA-256`, the form ejabberd has with `captcha_pow`), one
account an address in ten minutes. An invitation stands for the proof. A client
that cannot compute it shows a link, `https://<host>:<port>/captcha/...`, whose
page does it in the browser.

```lua
http_external_url = "https://example.org:5281/"   -- how a browser reaches Prosody's HTTPS port
captcha_pow = 6                          -- hex digits

VirtualHost "example.org"
    modules_enabled = { "register_ibr"; "invites_register"; "register_pow" }
    allow_registration = true
    registration_invite_only = true      -- keep it: the proof stands for the invitation
    register_pow_period = 600            -- seconds between two accounts of one address

Component "conference.example.org" "muc"
    modules_enabled = { "muc_captcha" }  -- a room's owner turns it on for the room
```

`mod_captcha_pow` comes by itself with `register_pow`; for rooms alone name it on
the domain. Leave `min_seconds_between_registrations` unset beside
`register_pow`: it counts every try. `muc_captcha_host` names the domain when it is not the component's
name without its first part.

See that it works: `register_pow: ready`, `captcha_pow: ready ... its page at`
and `muc_captcha: ready` in the log.

## The community modules beside them

Not in the package. Debian's `prosody-modules` (recommended by ours) has
`mod_sasl2`, `mod_sasl2_bind2`, `mod_sasl2_sm`, `mod_sasl2_fast` (sign-in
in one step, tokens), `mod_muc_moderation` and `mod_privilege` (for the
Telegram gateway). `mod_client_management` (the list of an account's
clients) is not in it: take it from https://modules.prosody.im.
