# Guests

With `MUX=1` or `ROOMS=mux` a person without an account opens a room's link in
the web app and is in. They log in anonymously (SASL ANONYMOUS) on the domain
itself and are gone when they leave. No DNS record is needed. Without MUX the
server takes no anonymous logins.

| | ejabberd | Prosody | Openfire |
|---|---|---|---|
| by | `mod_guests`, ours | `mod_guests`, ours | our plugin |
| a guest's name | 16 digits or more | 16 digits or more | a random UUID |
| proof of work first | as for registration (6 digits) | as for registration (6 digits) | as for registration |
| logins from one address (IPv6: its /64) | 20 a minute | 20 a minute | 20 a minute |
| guests at once | 1000 | 1000 | 1000 |
| bytes a second | 1000 | 3000 | no limit of its own |

`ANONYMOUS_POW` at `make env` sets the proof of work: `auto`, a number of hex
digits, or 0 for none. **On Openfire leave it on**: without it guests of apps on
libtacky 1.5.0-rc1 or older cannot log in. The other numbers are under
`mod_guests` in `ejabberd/ejabberd.yml`; 0 there is no limit. In a cluster each
node counts by itself.

## What a guest may do

- Write to the rooms: `conference.<domain>` and `mux.<domain>`. In MUX's rooms
  they carry the role `guest`.
- Ask the server the plain questions every client asks.

Everything else is refused: writing to a person here or elsewhere, contacts,
uploads, push, calls' TURN, the gateways, making rooms or accounts, inviting.
A guest has one session, and it lasts five minutes when the connection drops.

What the server kept for a guest goes when they leave, or at the next start
after a crash (`sweep: false` under `mod_guests` turns that off; in a cluster
only a node that starts alone cleans up). **Their
messages stay in the rooms' history.**

While guests are on, nobody can register a name of 16 digits or more, not even
the administrator.

## On an ejabberd package of your own

Checked with ProcessOne's 26.12-1.

1. Make sure no account looks like a guest. This must print nothing:

   ```sh
   ejabberdctl registered_users <domain> | grep -E '^[0-9]{16,}$'
   ```

2. Install `ejabberd-mod-guests` and `ejabberd-patch-captcha-pow`
   ([ejabberd.md](ejabberd.md)). Without `mod_guests` a guest reaches anyone.
3. Add to `ejabberd.yml`, for the one domain, and keep what is there:

   ```yaml
   host_config:
     chat.example.org:
       auth_method: [sql, anonymous]  # the method the host has, then anonymous
       anonymous_protocol: sasl_anon
   append_host_config:
     chat.example.org:
       modules:
         mod_guests:
           services: [conference.chat.example.org, mux.chat.example.org]
           anonymous_pow: auto        # captcha_pow's
           max_logins_per_ip: 20
           login_window: 60
           max_sessions: 1000
   acl:
     anonymous:
       anonymous_user: true          # by how a session logged in
       user_regexp: "^[0-9]{16,}$"   # and by name, for one that has left
     guest_names:                    # what no account may be named
       user_regexp: "^[0-9]{16,}$"
   access_rules:
     register:
       - deny: guest_names
       # - deny: role_names    # with the ACL of the reserved names
       - allow: all            # or whatever the rule allowed before
     muc_create:
       - deny: anonymous
       - allow: local
     # ... the same deny first in the rules for pubsub nodes, uploads,
     # mod_invites' access_create_account, mod_proxy65 and mod_stun_disco
   shaper:
     guest:
       rate: 1000
       burst_size: 10000
   shaper_rules:
     max_user_sessions:
       1: anonymous
       10: all
     c2s_shaper:
       none: admin
       guest: anonymous
       normal: all
   modules:
     mod_register:
       access: register        # without this line the rule above does nothing
       # ... the options it has (captcha_protected, ip_access, ...) kept
   ```

   This repository's `ejabberd/ejabberd.yml` has every rule in full; search it
   for `anonymous`.
4. Restart ejabberd. A reload does not load a module that is new.

After a crash the log says "Removed N guests of <domain> that a stop or crash
left behind".
