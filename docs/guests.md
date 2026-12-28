# Guests

A guest is a person without an account who opens a room's link in the web app and
is in. A new deployment takes none. To let them in:

```sh
make env DOMAIN=<domain> IP=<address> ENABLE_GUESTS=yes
make up  DOMAIN=<domain>
```

It needs `WITH_MUX=yes` ([rooms.md](rooms.md)): the server's own rooms take no guests.
You can change it at any time. `make up` restarts the server, and with
`ENABLE_GUESTS=no` whoever is in a room as a guest is out then.

With `ENABLE_GUESTS=no` the server takes no login without an account. A room still
has links, for people with an account; whoever has none must get one first. MUX
offers our apps no guests' link then. A guests' link given out earlier opens the
web app's page, and the login there fails.

Guests log in anonymously (SASL ANONYMOUS) on the domain
itself and are gone when they leave. No DNS record is needed.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| by | `mod_guests`, ours | `mod_guests`, ours | our plugin |
| a guest's name | 16 digits or more | 16 digits or more | a random UUID |
| proof of work first | as for registration (6 digits) | as for registration (6 digits) | as for registration |
| logins from one address (IPv6: its /64) | 20 a minute | 20 a minute | 20 a minute |
| guests at once | 1000 | 1000 | 1000 |
| bytes a second | 1000 | 3000 | no limit of its own |

`GUESTS_DIFFICULTY` at `make env` sets the proof of work: `auto` (as `CAPTCHA_DIFFICULTY`, also with
`ENABLE_CAPTCHA=no`), a number of hex digits, or 0 for none. **On Openfire leave it on**: without it guests of apps on
libtacky 1.5.0-rc1 or older cannot log in. The other numbers are under
`mod_guests` in `ejabberd/ejabberd.yml`; 0 there is no limit. In a cluster each
node counts by itself.

## What a guest may do

- Write to the rooms at `conference.<domain>`, where they carry the role `guest`.
  A room takes guests when its owner allows it in our apps; one made by joining,
  from Conversations or Gajim, is closed to them until then. No polls there, unless
  an owner allows it (from MUX 0.4-rc5 on).
- Ask the server the plain questions every client asks.

Everything else is refused: writing to a person here or elsewhere, contacts,
uploads, push, calls' TURN, the gateways, making rooms or accounts, inviting.
A guest has one session, and it lasts five minutes when the connection drops.

What the server kept for a guest goes when they leave, or at the next start
after a crash (`sweep: false` under `mod_guests` turns that off; in a cluster
only a node that starts alone cleans up). With `ENABLE_GUESTS=no` nothing cleans up
after a crash: what is left waits until guests are on again. **Their
messages stay in the rooms' history.**

While guests are on, nobody can register a name of 16 digits or more, not even
the administrator.
