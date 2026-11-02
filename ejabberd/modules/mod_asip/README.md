# mod_asip

SIP-only accounts for ejabberd 26.09's own `mod_sip`, beside it the way
`mod_apush` sits beside `mod_push`. Two beams: `mod_asip` (the module) and
`ejabberd_auth_asip` (an auth backend). `mod_sip` itself is the release's,
unchanged.

What it is for: tackysip (the XMPP component that bridges calls to SIP) and
the FreeSWITCH PBX register with `mod_sip`'s registrar as two accounts of the
domain, `tackysip@<domain>` and `pbx@<domain>`, over TLS. The proxy carries
each one's requests to the other down the connection it registered over
(RFC 5626 outbound), so ejabberd never dials out.

## Why

`mod_sip` checks a SIP digest against `ejabberd_auth:get_password_s/2`,
which needs a plaintext password. This server stores passwords SCRAM'ed
(`auth_password_format: scram`), so `mod_sip` finds none and no account can
use SIP ("Unable to authenticate ... against SCRAM'ed password").

`mod_asip` lists the accounts that may use SIP, each with its SIP password
in plaintext, the way a component's secret is in `ejabberd.yml`. The backend
`asip` gives `mod_sip` those passwords. Every other account still fails
`mod_sip`'s digest, so the list is also the access control. A listed account
is for SIP only: an XMPP login of it, by any mechanism, is refused with
`not-authorized`.

```yaml
auth_method: [asip, mnesia]      # asip FIRST
auth_password_format: scram

listen:
  -
    port: 5061
    ip: "::"
    module: ejabberd_sip
    tls: true

modules:
  mod_sip:
    record_route: "sip:another.im:5061;transport=tls;lr"
    routes:
      - "sip:another.im:5061;transport=tls;lr"
    via:
      - tls://another.im:5061
  mod_asip:
    accounts:
      "tackysip@another.im": "a long random secret"
      "pbx@another.im": "another one"
```

- **asip first.** ejabberd_auth asks the backends in `auth_method`'s order
  and takes the first that knows a user. A password set for any name
  (`ejabberdctl change_password`, an account created by hand) lands in the
  first backend that accepts it, which is mnesia, never asip. With asip
  first, such a row is hidden behind the SIP account. With asip after mnesia,
  the row would hide the SIP password.
- **The listed names are not XMPP accounts.** In-band registration of a
  listed name is refused (`exists`).
- **Setup errors are logged.** `start/2` and a reload log an error when
  `mod_sip` is not configured, when there is no `ejabberd_sip` listener, when
  asip is missing from `auth_method` or is not first, and when a listed name
  is also an account of another backend.
- **No OAuth tokens.** ejabberd's OAuth password grant checks the same
  password, and 26.09 has no hook to refuse it for a JID, so keep the SIP
  accounts out of `oauth_access` (start/2 logs an error naming each listed
  account the rule allows):

  ```yaml
  acl:
    sip_accounts:
      user:
        - "tackysip@another.im"
        - "pbx@another.im"
  oauth_access:
    - deny: sip_accounts
    - allow: all
  ```
- **No HA1.** `mod_sip` needs the plaintext password, so the accounts carry
  it.
- **Reloads apply at once.** Nothing is cached, so a `reload_config` takes
  effect immediately.

## mod_sip's own limits, and upstream.patch

`upstream.patch` holds five changes to `mod_sip`, `mod_sip_opt` and
`mod_sip_proxy` against ejabberd 26.09, for pull requests to ProcessOne:
- SIP credentials and an access rule.
- Checked nonces.
- In-dialog requests on the proxy's signed Route.
- Forks past a dead branch.

None of them ship here. Until upstream takes them, three limits of the
release's `mod_sip` remain:

- **In-dialog requests are challenged.** A BYE, re-INVITE, UPDATE or INFO
  inside a dialog gets a 407, which the peers answer with their credentials.
  Only the ACK passes on the proxy's signed Route.
- **Nonces are never checked.** A captured Authorization could be replayed;
  the TLS link to the two peers is what bounds that.
- **A stale binding breaks forks.** A binding left behind when a peer
  reconnects from a new port makes a fork to that account fail until the
  binding expires. The FreeSWITCH gateway should therefore register with a
  short `expire-seconds` (e.g. 120).

## Tests

`test/mod_asip_tests.erl`, run with `mod_asip_tests.yml`. The setup:
- Passwords are stored SCRAM'ed, with `auth_method: [asip, mnesia]`, the
  release's `mod_sip` and a plain SIP and c2s listener.
- bare.example runs `mod_asip` without `mod_sip` or asip, so its setup
  errors are logged.

What it checks:
- **The backend, through ejabberd_auth:** a listed name is not registered
  again, and a password set for it changes nothing for SIP.
- **REGISTERs over the SIP listener:** both listed accounts pass, a wrong
  password does not, and a SCRAM'ed account with its right password does not.
- **An INVITE** between the two listed accounts, through the proxy.
- **XMPP logins over the c2s listener:** a listed account is refused, and
  logs in once the module is stopped, so the hook is what refuses it.
- **The option's validation and the setup errors.**

`mod_asip` and `ejabberd_auth_asip` are covered at 100 %.
