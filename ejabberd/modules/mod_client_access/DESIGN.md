# mod_client_access

XEP-0494 Client Access Management (`urn:xmpp:cam:0`, version 0.1.0 of
2024-09-17) for the user's own account: what has access to it, and ending
that access. For the another.im apps' list of signed-in devices and their "End
session" button, through libtacky's `clients list` and `clients revoke`.

```yaml
modules:
  mod_auth_fast: {}          # FAST tokens to list and revoke
  mod_push: {}               # push registrations to list and revoke
  mod_stream_mgmt: {}        # hibernated sessions
  mod_client_access:
    keep_for: 30days         # how long a client not connected is remembered; 0: not at all
    store_ip: false          # whether a remembered client keeps its last address
```

## What a client asks

Both requests are iqs to the account's bare JID (an iq with no `to`), from
the account itself; from anyone else they are refused `forbidden`. The
account's disco#info lists `urn:xmpp:cam:0` when its owner asks.

```xml
<iq type='get' id='l1'><list xmlns='urn:xmpp:cam:0'/></iq>

<iq type='result' id='l1'>
  <clients xmlns='urn:xmpp:cam:0'>
    <client connected='true' id='cP1q…' type='session'>
      <first-seen>2026-10-20T08:12:03Z</first-seen>
      <last-seen>2026-10-27T09:30:00Z</last-seen>
      <auth><fast/><password/></auth>
      <permission status='unrestricted'/>
      <user-agent><software>another.im</software><device>Pixel 8</device></user-agent>
      <session xmlns='https://ns.another.im/client-access/0' resource='another.im.Ab3dE…'
               ip='203.0.113.9' state='hibernated' since='2026-10-27T07:58:41Z' conn='c2s_tls'/>
      <push xmlns='https://ns.another.im/client-access/0' service='push.another.im'/>
    </client>
    …
  </clients>
</iq>

<iq type='set' id='r1'><revoke xmlns='urn:xmpp:cam:0' id='cP1q…'/></iq>
<iq type='result' id='r1'/>
```

A revoke of an id not listed is `item-not-found`, one without an id
`bad-request`.

## What is a client

- **A SASL2 user agent** (XEP-0388 `<user-agent id='…'/>`, one per
  installation): its sessions, its FAST tokens (XEP-0484; mod_auth_fast
  keys them by the agent id's SHA-256) and the push registrations its
  sessions made are one client, its id `c…` (a hash of the account and the
  agent id's SHA-256). `<user-agent/>` carries the software and device the
  agent named and, when it named no software, the XEP-0115 caps node of
  its first presence as `<uri/>`.
- **A session without a user agent** (legacy SASL): listed while it lives,
  its id `s…`.
- **FAST tokens of an agent never seen here** (issued before the module
  ran): a client with `<fast/>` and no user agent, under the same `c…` id
  its agent would have, read from mod_auth_fast's store (Mnesia or SQL).
- **A push registration** (XEP-0357, mod_push's, mod_apush's alike) that no
  listed client made: a client of its own, `p…`, `type='access'`,
  `<auth/>` empty, `<permission status='restricted'/>`.

`type` is `session` while the client has a session, `access` otherwise;
`connected` is true for a live session and for one waiting for XEP-0198
resumption (the XEP's "active"). `last-seen` is now for a live session,
the moment the connection was lost for a hibernated one, the session's end
otherwise. `<auth/>` lists `<fast/>` while the client holds an unexpired
token, `<password/>` when it ever signed in with the password (SCRAM,
PLAIN), `<grant/>` for an OAuth token. `<permission/>` is `unrestricted`
for a connected client, a token holder and a password client, `normal` for
a grant alone.

### https://ns.another.im/client-access/0

The XEP has no element for a session's resource and address, nor for push
registrations, which the apps need ("this device" by its bound JID; "End
session" also stopping the pushes). These children of `<client/>` carry
them, in their own namespace; a client that does not know it ignores them:

| element | attributes |
|---|---|
| `<session/>`, one per live or hibernated session | `resource`; `ip` (the address it connected from; IPv4-mapped IPv6 as IPv4); `state` `online` or `hibernated`; `since` (when the client's stream started, kept across resumption); `conn` (ejabberd's connection type: `c2s`, `c2s_tls`, `websocket`, …) when known |
| `<push/>`, one per push registration | `service`, the push service's JID (the node and the publish-options are not shown) |
| `<last-address/>`, for a client not connected, only with `store_ip: true` | `ip`, the address its last session came from |

## Revoke

Revoking a client, in this order:

1. deletes its FAST tokens (every mechanism's, current and next) from
   mod_auth_fast's store;
2. deletes its push registrations from mod_push's store;
3. forgets what is remembered of it;
4. answers the iq (before the next step, so revoking the asking session's
   own client is answered too);
5. ends its sessions: a live one gets a `<policy-violation/>` stream error
   ("Access revoked by the account's owner"), which mod_stream_mgmt never
   turns into a hibernation; a hibernated one is ended as a resumption that
   timed out, so a later `<resume/>` is answered `<failed/>`. Their unacked
   stanzas go where mod_stream_mgmt sends them (offline storage, the other
   resources).

So the client can come back only by signing in with the password again.
ejabberd's own `kick` is not used: its `sm_kick_user` hook makes
mod_auth_fast drop every token of the account.

**Deviation from the XEP.** XEP-0494 §3.2 answers the revoke of a client
that signed in with the password `service-unavailable` with
`<password-reset-required/>`, since only a password change keeps such a
client out. This module ends that client's sessions, tokens and push all
the same and answers success: that is what an "End session" button asks
for. A client that keeps the password can sign in again: a password
change is what keeps it out for good, which a client's interface should
say.

## A new password

Once a new password is stored, every other client of the account is out:
mod_auth_fast drops the tokens, and this module the push registrations and
what is remembered, and it ends the sessions as a revoke does, those waiting
for resumption too and those on other nodes of a cluster, with a `<reset/>`
stream error ("Password changed"). The session that changed it by XEP-0077
stays, with its push registration; it needs the new password at its next
login. A client that was signing in at that moment is out too: each node notes when
it heard of the change, and nothing signs in, gets a token or opens a session
there on a stream that began before. A client that had such a stream open and
gives the new password is sent away once and is in with its next one. A password set in any other way (`ejabberdctl change_password`, the
API, an administrator's ad-hoc command, an invitation that resets it) ends
all. A change that is refused or fails ends nobody; nor does the first
password of a new account, or a login that stores another hash of the
password there is.

## What is remembered

For a SASL2 user agent, by `db_type` (`default_db`'s): in SQL one row per
client (`client_access`, made at start; a Mnesia table from before is
copied in and dropped), or one Mnesia record per account (`disc_copies`,
copied to a node that joins a cluster): the software and device names, the caps node, first and
last seen, how it signed in, its push registrations, its last resource
and, only with `store_ip: true`, its last address. A client last seen more
than `keep_for` ago is no longer listed and is dropped at the account's
next change; `keep_for: 0` remembers nothing (a client is listed only
while it has a session, its tokens and registrations as strays). The
default, 30 days, is mod_auth_fast's token lifetime. A live session's
address comes from ejabberd's own session record and is always listed.
An account removed takes its record with it.

**Going back to a version that kept them in Mnesia only** (ours for
ejabberd 26.09): the copy into SQL drops the Mnesia table, so that version
starts with an empty list; no login depends on it. `db_type: mnesia`, set
before the new version's first start, keeps the list where it is; without
the line later, the clients are copied at that restart. The old version does
not know the option: take the line out before going back.

What the module tells ejabberd_sm about a session (`cam`, `cam_pending` in
its info) is visible to the admin's `user_sessions_info` too.

## Tests

`test/mod_client_access_tests.erl` (the image build, `make test`) and
`make test-client-access` (tests/client-access.sh, real clients against the
image).

## Namespaces

The namespaces of ours named here are `https://ns.another.im/...`
(libtacky 1.3 on), and only these: their first names, `urn:tacky:...`
(libtacky 1.2.x), deprecated since 2026-11-21, are no longer read,
advertised or answered in, as the repository's docs/components.md says
("Namespaces").
