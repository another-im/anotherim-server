# The UnifiedPush gateway (UP_GATEWAY=1)

A UnifiedPush gateway over XMPP, as Conversations' `up.conversations.im`
is one. Off by default; `make env ... UP_GATEWAY=1` turns it on. The
README's "UnifiedPush gateway" says how to run it; this file says what it
is and does.

## What it is for

On an Android phone without Google's push, UnifiedPush lets an app (a
Matrix client, a Mastodon client, ...) be woken through a *distributor*
the user already runs. Conversations, Monocles and Cheogram can be that
distributor: their XMPP connection is open anyway, so a push to the app
can come in over it. For that they need a gateway on the internet that
gives each app an https endpoint and turns what is POSTed there into an
XMPP stanza to the account. That is this gateway: `up.<domain>`.

```
app's server --POST--> https://up.<domain>/push/<token>   (the TLS proxy, then apushd's endpoint)
                        apushd as up.<domain> --iq--> ejabberd --> ann@<domain>/Conversations.xyz
                                                                   (or over federation to another server)
Conversations --> the app on the phone
```

## The protocol

Daniel Gultsch's "UnifiedPush over XMPP",
`http://gultsch.de/xmpp/drafts/unified-push`, as Conversations speaks it
(its `UnifiedPushBroker` and `UnifiedPushManager`).

Register, from the account's full JID, per app instance (Conversations
sends salted base64 SHA-256 hashes of the application and the instance):

```xml
<iq type='set' to='up.example.org' id='r1' from='ann@example.org/Conversations.r4nD'>
  <register xmlns='http://gultsch.de/xmpp/drafts/unified-push'
            application='Kxd...=' instance='EtD/1XPL...='/>
</iq>

<iq type='result' to='ann@example.org/Conversations.r4nD' id='r1' from='up.example.org'>
  <registered xmlns='http://gultsch.de/xmpp/drafts/unified-push'
              endpoint='https://up.example.org/push/xR4...' expiration='2026-12-13T10:00:00.000Z'/>
</iq>
```

A push: the body of the POST, base64, to the full JID that registered:

```xml
<iq type='set' id='5f0c...' from='up.example.org' to='ann@example.org/Conversations.r4nD'>
  <push xmlns='http://gultsch.de/xmpp/drafts/unified-push'
        application='Kxd...=' instance='EtD/1XPL...='>base64 of the body</push>
</iq>
```

The distributor answers a result once it has handed the push to the app,
`item-not-found` when it knows no such app any more (unregistered), which
the protocol makes the endpoint's revocation (`feature-not-implemented`
too); any other error is temporary. There is no unregister request in the
protocol: an app unregistered on the phone is revoked at its next push.
Conversations registers again before `expiration` (it checks every hour),
and the gateway's disco#info lists the namespace.

Refusals of a registration: not from a full JID `bad-request`; an account
of a server the gateway does not serve `forbidden`; an application or
instance that is empty, longer than 128 characters or with spaces or
control characters `bad-request`; past 20 at once, then one per 3 minutes
per account, `resource-constraint` (wait).

## The endpoint

`https://up.<domain>/push/<token>`, behind the operator's TLS proxy
(README), at apushd's `0.0.0.0:8091` in ejabberd's network namespace,
published to the host's `127.0.0.1:8091`.

| request | answer |
|---|---|
| `POST`, at most 4096 bytes, delivered | `201`, `TTL: 0` |
| `POST`, the account offline or no answer in 10 s | `201`, `TTL: 0` (accepted, not kept: RFC 8030's TTL 0) |
| `POST`, the distributor says the app is gone | `410`; the endpoint is revoked |
| expired, or revoked before | `410` |
| a token that is not this gateway's | `404` |
| over 4096 bytes (UnifiedPush's limit) | `413` |
| past 30 at once, then 12 a minute, per endpoint | `429`, `Retry-After` |
| apushd not connected to ejabberd | `503`, `Retry-After: 30` |
| `GET` (or `HEAD`) | `200`, `{"unifiedpush":{"version":1}}` |

## Tokens and what is kept

The token is the registration itself, sealed with AES-256-GCM under a key
derived from `state/<domain>/apushd/up.key` (made once by `make env`), the
component's name as associated data: the account's full JID, the
application, the instance, when it was issued (to the nanosecond) and when
it expires (7 days on). It is unguessable, says nothing of the account to
the app's server, and is good for that one (account, application,
instance) alone. The gateway keeps no table of registrations.

The one thing kept is the revocations: per (account, application,
instance) an HMAC under a key derived from the same `up.key` (no JID in
the clear) and the moment before which its tokens are void, in
`/var/lib/apushd/up-revoked.json` on the volume `apushd-up`, dropped once
every token it voids has expired anyway. A registration after a
revocation gets a token issued after it, which works.

Nothing of a push is stored, on disk or in memory beyond the request. The
log has an hourly `unified push` line of counts (registered, refused,
delivered, undelivered, gone, unknown endpoint, too large, limited, not
connected, revocations) and, at debug, the domain of a registration; never
an account's local part, a token or a payload. The proxy's access log
would hold the tokens: the README's nginx block turns it off for
`/push/`.

## Whose accounts

This server's by default (apushd's `localServers`: the parent domain of
`up.<domain>`). `UP_GATEWAY_OPEN=1` lets every other server's accounts
register over federation (`otherServers`), but for `UP_GATEWAY_DENY`'s
servers and their subdomains. The pushes go to other servers' accounts
over federation from `up.<domain>`, so then other servers must find and
trust that name: `make dns` lists its `_xmpp-server._tcp.up` SRV, the
certificate must name `up.<domain>` (a `*.<domain>` one does; with
`CERTS=acme` `make up` asks for it).

## Rolling it out on a server

1. An apushd image with the gateway (apushd's `feat/up-gateway`, once
   merged and released) as `APUSHD_IMAGE`.
2. `make env DOMAIN=... IP=... UP_GATEWAY=1` (and `UP_GATEWAY_OPEN=1` for
   other servers' accounts), `make dns` for `up`'s A record (and SRV),
   then `make up`.
3. The TLS proxy for `up.<domain>` to `127.0.0.1:8091` with its own
   certificate (README's nginx block; `certbot --nginx -d up.<domain>`, or
   DNS-01 when ejabberd holds port 80 with `CERTS=acme`).
4. Check: `curl https://up.<domain>/push/x` is `404`; in Conversations set
   the push server to `up.<domain>`, install an app that speaks UnifiedPush
   (ntfy's test app, a Matrix client), and its test push arrives.

A server on ProcessOne's .deb rather than this compose deployment needs
the same pieces by hand: apushd with the `unifiedPush` block in its
settings (apushd's README), `up.<domain>` allowed on its component
listener, and the proxy.

## A note for the AnotherIM clients (not done)

anotherim-js on Android could itself be a UnifiedPush distributor later,
as Conversations is: register at the account's `up.<domain>` (or any
gateway of the protocol) per app instance with hashed application and
instance names, keep (account, instance) -> app, answer each `<push/>`
by handing its bytes to the app (the UnifiedPush Android API's `MESSAGE`
broadcast) and with `item-not-found` for an app that unregistered, and
register again before `expiration`. The app's own wake-ups stay on
apushd's App Server as today. Out of scope for now.
