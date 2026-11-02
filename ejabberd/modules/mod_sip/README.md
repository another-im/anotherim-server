# mod_sip

ejabberd 26.09's SIP registrar and proxy (`src/mod_sip.erl`,
`src/mod_sip_opt.erl`, `src/mod_sip_proxy.erl`, each the release's file
with the changes below), built to replace the release's own beams: the image
copies them over the release's ebin, and `ejabberd-mod-sip` (make
module-deb) diverts the release's files with dpkg-divert. They must be
rebuilt from the sources of any other ejabberd release. `upstream.patch` is
the same changes against ejabberd 26.09, to offer to ProcessOne.

What it is for: tackysip (the XMPP component that bridges calls to SIP) and
the FreeSWITCH PBX register with this registrar as two accounts of the
domain, `tackysip@<domain>` and `pbx@<domain>`, over TLS, and the proxy
carries each one's requests to the other down the connection it registered
over (RFC 5626 outbound). ejabberd never dials out.

```yaml
listen:
  -
    port: 5061
    ip: "::"
    module: ejabberd_sip
    tls: true

acl:
  sip_users:
    user:
      - tackysip
      - pbx
access_rules:
  sip_users:
    allow: sip_users

modules:
  mod_sip:
    access: sip_users
    sip_credentials:
      "tackysip@another.im": "HA1:..."   # printf %s 'tackysip:another.im:PASSWORD' | md5sum
      "pbx@another.im": "HA1:..."
```

## The changes

- **`sip_credentials`** (option). An account's SIP digest credential,
  independent of its XMPP password: `"user@host"` mapped to the SIP password
  in plaintext or `"HA1:"` and the 32 hex digits of
  MD5(`user:realm:password`). The realm is the host (the challenge names
  it). An account listed is checked against this only; an account not
  listed against its XMPP password as before, which needs that password
  stored in plaintext, so under `auth_password_format: scram` (as here) it
  cannot use SIP at all. Only the entries of the host the module runs on are
  consulted. A malformed `HA1:` value is a configuration error, never taken
  for a password.
- **`access`** (option, default `all`). The access rule an account must
  match to REGISTER or to send an authenticated request as a local sender;
  a refused account is answered 403 once its credential is right (a wrong
  one is still 401/407).
- **Nonces.** The release minted a random nonce and kept nothing, so a
  captured Authorization worked for ever. A nonce is now
  `<unix time>.<HMAC-SHA256 of "mod_sip nonce:", the realm and the time
  under the cluster's shared key>`: one this server did not mint for that
  realm (or from the future) is refused, one older than five minutes is
  challenged again with `stale=true` when the digest itself was right. A
  nonce can still be replayed within its five minutes (nothing counts `nc`).
- **In-dialog requests.** A local sender's request within a dialog (a To
  tag) whose top Route is the Record-Route the proxy signed when the dialog
  was set up (BYE, re-INVITE, UPDATE, INFO, ACK) needs no
  Proxy-Authorization: the signature is checked for either party (the
  callee's requests have From and To the other way round) and holds for 24
  hours; the access rule still applies. Such a request is relayed by the
  stateful proxy, as an authenticated one is, so its responses come back
  (the release's stateless path, which its ACKs took, forwards no
  responses). An ACK outside a dialog keeps the release's own check (five
  minutes).
- **Forks.** A branch whose connection is gone (a binding left by a
  re-REGISTER from a new port: its connection's process is dead) or that
  esip refuses is logged and skipped; the request fails only when no branch
  could be sent. The registrar has no call to drop one binding, so the stale
  binding stays until it expires or its flow times out.

## Tests

`test/mod_sip_tests.erl` (`mod_sip_tests.yml`: example.com SCRAM'ed with
access and credentials, plain.example plaintext with the defaults,
nosip.example without mod_sip, and a TCP and a UDP listener on 15060). The
digests are computed in the suite, not by esip. mod_sip and mod_sip_opt are
covered whole; mod_sip_proxy at 84 % (`build-modules.sh`): its changes
whole, the rest of the release's file (transaction timeouts, a caller's
CANCEL, a transport error after a branch was sent) only as far as the
dialog, the fork and the refused relay take it.
