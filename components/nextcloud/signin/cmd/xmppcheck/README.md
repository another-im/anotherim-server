# xmppcheck

The password of a mailbox is the XMPP password. `xmppcheck` is the small program between Dovecot and the XMPP
server: Dovecot asks it, it asks the XMPP server. It opens a TLS stream to the server's client port, signs in
with SCRAM-SHA-256, else SCRAM-SHA-1, else PLAIN, and closes the stream at the answer.

**State: its own tests pass, and the mail lane ran it with Dovecot 2.4.1 and ejabberd.** The rest about Postfix,
Roundcube and the three XMPP servers below is from memory unless it says "read", and has to be checked.

## Settings

| option | default | |
|---|---|---|
| `-domain` | needed | the mail domain, which is the XMPP domain; ASCII (`xn--` for others) |
| `-server` | needed | `host:port` of the XMPP server's client port |
| `-tls` | `starttls` | or `direct`, for a port with TLS from the first byte |
| `-tls-name` | the domain | the name the server's certificate must carry |
| `-ca` | the system's | a PEM file with the CA to trust. There is no way to skip the check |
| `-listen` | `127.0.0.1:8826` | a loopback address only |
| `-token-file` | needed | one word of 16 characters or more; not readable by every user |
| `-per-address` | 10 | wrong tries of one client address in an hour |
| `-per-account` | 20 | wrong tries at one account in an hour |
| `-cache` | `5m` | how long a good answer is kept in memory; `0` for not at all |
| `-timeout` | `8s` | the longest check at the XMPP server |

The token: `openssl rand -hex 32 > xmppcheck.token`, readable by `xmppcheck` and by Dovecot's auth worker.

## What it never does

- It never binds a resource: no session, no presence, no message fetched, no phone woken.
- It never writes to disk, and never logs a password or a hash of one. Core dumps are off.
- It never says yes unless the XMPP server did; with SCRAM the server must also prove that it knows the password.
- It never says "no" because the XMPP server was silent or gone: the mail program is told of a temporary failure.

## The bounds on guessing

In memory, and gone with a restart. The whole rule stands at `Guard` in `internal/xmppauth/guard.go`; in short:

- over 10 wrong tries an hour an address, over 20 an account, is refused without asking;
- the account's bound never holds an address (IPv6: a /64) the account signed in from in the last 30 days;
- where the account's bound is full, a network (/24, /48) without a wrong try there still gets one, up to 100 in
  all; so a person in a new place gets in while somebody guesses from a few networks;
- the same wrong password again is not a new try; a right sign-in does not clear the address's count.

**The client's address must be the real one.** Behind web mail everybody comes from one address: ten wrong tries
of anybody then hold out everybody who has not signed in there lately. So Roundcube has to pass its visitor's
address on, to Dovecot (the IMAP ID command, with Roundcube's address in Dovecot's `login_trusted_networks`) and
to Postfix (XCLIENT, with `smtpd_authorized_xclient_hosts`). Without any address the answer is a temporary failure.

## Passwords and names it does not take

A password whose form two servers may read differently is refused, not guessed at: control characters, characters
with a compatibility form (ligatures, full-width letters, the no-break space), invisible ones, emoji with a
variation selector, right-to-left text mixed with left-to-right letters or a digit at its end, more than 1024
bytes.

The rule for account names, one for this helper, the engine's milter and Dovecot: an account's name is 1 to 64
characters out of `a-z`, `0-9` and ``! # $ % + - . = ^ _ ` { | } ~`` (`A-Z` is read as `a-z`), with no dot at the
start or the end and no two dots in a row.

## Dovecot 2.4

Dovecot asks through a Lua passdb. The script is `mailhost/dovecot/xmppcheck.lua` in this repository, the only
copy; the settings that go with it are in `mailhost/dovecot/dovecot.conf`. It is for Dovecot 2.4 (Debian:
`dovecot-auth-lua`), not 2.3, whose HTTP client has other option names. Run by the mail lane with Dovecot 2.4.1 and
ejabberd: the right password passes and a wrong one is refused.

Whoever writes the settings themselves has to keep in mind:

- `auth_cache_size = 0`, so that there is no second memory of passwords; never `auth_debug_passwords`.
- The auth worker must be able to read the token file.
- `req.remote_ip` must be the visitor's address, also behind web mail (see above).
- A user lookup without a password (LMTP delivery) must not need this passdb: `allow_all_users` in `userdb static`.
- An IMAP session that is open stays open after the password was changed; only the next sign-in asks again.

## The XMPP server's own lock-out

The XMPP server sees every try come from the mail host. If it shuts out that address, nobody can sign in to mail,
and the log here says `cannot tell`. The bounds above stand in its place, so exempt the mail host's address, and
no wider network:

- **ejabberd**, `mod_fail2ban` (read in its source: 20 failures shut an address out for an hour, any success
  clears them, `access` names the rule that exempts; an exempted address is never counted):
  ```
  acl:
    mailhost:
      ip: 192.0.2.10/32
  access_rules:
    mailhost:
      allow: mailhost
  modules:
    mod_fail2ban:
      access: mailhost
  ```
  The YAML is not tried. The server's log line with the address, or a `fail2ban` program reading it, is a
  second lock-out to look at. So are the limits on connections (`shaper`).
- **Prosody**: nothing in the core that I know of. Look for the community modules `mod_limit_auth` (slows an
  address after failures) and `mod_log_auth` with a `fail2ban` program. `mod_limits` bounds the bytes of a
  connection and does no harm here. Not checked.
- **Openfire**: the lock-out is per ACCOUNT as far as I know (`LockOutManager`; admin console, "Security Audit"
  and user pages), and there may be a plugin that shuts out addresses. A lock-out per account cannot be
  exempted by address. Not checked.
