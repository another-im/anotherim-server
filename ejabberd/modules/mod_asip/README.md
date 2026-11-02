# mod_asip

The XMPP-to-SIP phone gateway inside ejabberd. The users of a host call
phone numbers as `<number>@sip.<host>` from any Jingle client
(anotherim-js, Conversations, Dino, libtacky's calls module), and the PBX
calls them, every device ringing (XEP-0353). The PBX (FreeSWITCH) registers
with ejabberd as the SIP account `<peer>@<host>` over the `ejabberd_sip`
listener, gets ordinary SIP INVITEs with the device's own WebRTC description
(ICE-UDP, DTLS-SRTP, Opus) down that connection, and sends its own up it.
Media runs between the device and the PBX; ejabberd carries signalling
only. tackysip (the Tcl component, v0.2.0) is the behavioural
specification; this module replaces it, its component and its SIP stack.

One module to configure, six beams:

| beam | what |
|---|---|
| `mod_asip` | the gen_mod; the route of `sip.<host>` (disco, caps, presence, `jabber:iq:gateway`, JMI, Jingle iqs); esip's callback module |
| `mod_asip_call` | one gen_statem per call, either way: JMI and the Jingle session with the device, the SIP dialog with the PBX |
| `mod_asip_registrar` | the registrar of the PBX, forked from ejabberd 26.09's `mod_sip_registrar` |
| `mod_asip_opt` | the option accessors |
| `mod_asip_sdp`, `mod_asip_jingle` | the pure translators: tackysip's `sdp.tcl` and libtacky's `jinglesdp.tcl` |

```yaml
listen:
  -
    port: 5061
    ip: "0.0.0.0"
    module: ejabberd_sip
    tls: true

modules:
  mod_asip:
    peer: pbx                      # the PBX registers as pbx@<host>
    peer_password: "a long random secret"
    # access: local                who of the host's users may call and be called
    # allow_udp: false             requests over a UDP listener refused (403)
    # contact: "sip:chat.example:5061;transport=tls"
    #                              where the PBX sends its requests within a
    #                              call (the default: the host's name, the
    #                              port and transport it registered over)
    # host: "sip.@HOST@"           the numbers' domain
    # name: Phone                  in service discovery
    # gather_ms: 1500              a device's candidates collected this long
    # ring_timeout: 60             ringing, a device's description included (at most 120)
    # nonce_ttl: 300               a digest nonce's life
```

## Why it replaces mod_sip

esip hands every SIP message of the node to one callback module. A gateway
that is itself a SIP user agent inside ejabberd must be that module, so the
release's `mod_sip` is not loaded beside it (an error is logged at start and
reload when it is, and when there is no `ejabberd_sip` listener). The
registrar is mod_asip's own:

- only `<peer>@<host>` registers, with the digest of `peer_password`;
  ejabberd_auth is never asked, so the XMPP passwords stay SCRAM'ed and no
  XMPP account can register (403);
- nonces prove themselves: `<unix time>.<random>.<HMAC-SHA256(shared key,
  realm, time, random)>`, refused when not minted for the realm, challenged
  again with `stale=true` past `nonce_ttl`;
- a digest is taken once: the registrar remembers for `nonce_ttl` the
  highest nonce count each nonce was used with and challenges a REGISTER
  that does not exceed it (a replay, from any connection); a REGISTER whose
  CSeq is not above its Call-ID's last is 500 (RFC 3261 10.3 step 7);
- bindings, expiry, 423, RFC 5626 flows (Flow-Timer 120 s over TCP/TLS,
  29 s over UDP) and their CRLF keepalive are mod_sip_registrar's;
- everything else from a connection the PBX did not register over is 403;
  OPTIONS is 200 to anyone;
- nothing over UDP: a datagram's source address can be forged, so a
  request from an `ejabberd_sip` UDP listener is 403 unless `allow_udp:
  true` (the PBX's link is TLS; see Deployment).

`upstream.patch` beside this file is the earlier work on `mod_sip` itself
(credentials of their own, an access rule, checked nonces, in-dialog
requests on the signed Route, forks past a dead branch), offered to
ProcessOne; this module does not need it.

Who may use the gateway: the host's own users, and of them those the
`access` rule lets through. A user of another server, or of another virtual
host of this server, is refused whatever the rule says (`local`, the
default, matches the users of every virtual host). The others get nothing
but errors: their disco#info, disco#items and `jabber:iq:gateway` queries
are `service-unavailable` too (the host's own JID, which mod_caps asks
with, is answered), so a remote server learns nothing of the gateway.

## Calls

Out (a user calls a number): the device's `<propose/>` to
`<number>@sip.<host>` is answered `<ringing/>` and `<proceed/>`; its
session-initiate is converted to SDP, its candidates collected for
`gather_ms` (and up to 5 s for a first usable one), and the INVITE goes to
every live binding of the PBX (a fork), Request-URI `sip:<number>@<host>`
(`#` as `%23`), From the user's localpart, `X-XMPP-From` the bare JID. A
180/183 is a session-info `<ringing/>`, the 200 an ACK and a session-accept
with the PBX's candidates as transport-info, a failure the session-terminate
of its reason (486/600 busy, 603 decline, 408/480 timeout, 487 cancel, else
general-error with the status). Timer B: 32 s to the first provisional;
Timer C: 185 s after it, then CANCEL.

In (the PBX calls a user): an INVITE on a registered connection of the
peer, From `<peer>`, for `sip:<user>@<host>` or naming the user in
`X-XMPP-To` (an account of the host the access rule lets be called; else
404 or 403), the caller the number in P-Asserted-Identity, Remote-Party-ID
or the From, else `unknown`. Every device of the user gets `<propose/>`
from `<number>@sip.<host>/sip`, the PBX a 180; the first `<proceed/>` gets
the session-initiate (later ones `<retract/>`), its session-accept the 200
with its candidates written in, sent again until the ACK (0.5 s doubling,
31.5 s in all, then BYE). `<reject/>` is 486 (busy) or 603; CANCEL is 487.
`ring_timeout` bounds the whole wait for our final answer: nobody taking
the call in it is 480, and a device that takes it late has only what is
left of it for its description (480 then too), so the PBX's INVITE is
answered within `ring_timeout` (at most 120 s, well inside esip's 5-minute
server transaction).

Both ways: one call per user (a second is busy), audio only (video is
`unsupported-applications` or 488), the device's session-terminate is CANCEL
or BYE as reached, the PBX's BYE is session-terminate and `<finish/>`, a
re-INVITE or an UPDATE with an offer is answered with our description
(on a call out ours was the offer, `a=setup:actpass`: the answer names the
DTLS role the device took, kept, RFC 5763 5) and 488 when the offer would
change the ICE credentials, the media or that role, none of which the
device can be told; an UPDATE's offer before our answer to the PBX's INVITE
is 491 (RFC 3311 5.2); a re-INVITE without an offer gets ours. A dropped
PBX connection ends the call (connectivity-error). A device candidate at
the PBX's registered address or at the listener's own (the two ends of the
PBX's connections) is dropped like a loopback one; the operator's private
addresses are not.

Session timers (RFC 4028): the gateway never refreshes a session. Its
INVITE says nothing of timers (no `Supported: timer`), so a PBX that runs
one (FreeSWITCH's `session-timeout`) refreshes it itself (refresher=uas)
and its re-INVITE or UPDATE is answered. On the PBX's INVITE, re-INVITE or
UPDATE with `Supported: timer` and `Session-Expires`, the answer keeps the
interval with `refresher=uac` (the PBX), the PBX's own choice when it
named uac or nothing; when it asks the gateway to refresh
(`refresher=uas`), the answer carries no timer (RFC 4028 7.2: no expiry, or
the PBX refreshes on its own). Every timer is one of the call process's own
timeouts. tackysip's audits are cases of the suites: sender binding per full
JID, sid checks, size caps (32 payload types, 16 KiB, 32 candidates),
unusable candidates dropped, the setup deadline.

## Contact and Via

The gateway's Contact (on its INVITE and on its answers to the PBX's) and
its Via name the host and the port and transport of the connection the PBX
registered over, e.g. `sip:romeo@chat.example:5061;transport=tls`: what the
PBX dialled to register, never the socket's own address, which in a
container or behind NAT is one the PBX cannot reach. FreeSWITCH sends its
requests within a call (BYE, re-INVITE) to that Contact, and sofia sends
them down the connection it registered over, since that goes to the same
address and port: the SIP lane (`make test-sip`) sees every in-dialog BYE
of FreeSWITCH's arrive on the registered connection. mod_asip takes a
request within a call (BYE, re-INVITE, UPDATE, INFO, the ACK of its 2xx)
only on the call's own connection or another the PBX registered over: esip
finds a dialog by its tags and Call-ID alone, whoever sends them, so the
call checks the connection itself and answers anyone else 403 (an ACK is
ignored), the call going on. A PBX that opened a new connection for it
would have to register over that one too. A CANCEL is esip's to match, on
the INVITE's branch, which only who saw the INVITE knows.

Sofia resolves a Contact's name by DNS only, not `/etc/hosts`: the host's
name must resolve to ejabberd for the PBX (it does wherever the PBX
registered by that name). Where it does not, `contact` names the address,
or keeps the name with `maddr` as the lane does:
`contact: "sip:example.local:6261;transport=tls;maddr=127.0.0.1"`. A
FreeSWITCH whose name lookup hangs sends its BYE late or never, and the
user stays busy until the call is ended from the device.

## Deployment

ejabberd's side:

- the `ejabberd_sip` listener with `tls: true` (5061), its certificate the
  host's (`certfiles`), whose name the PBX checks. TLS only: over TCP the
  PBX's digest and every call's signalling cross the network readable (a
  REGISTER captured is replayable until its nonce expires, though the
  registrar takes each digest once), and over UDP a source address is
  forged at will (refused unless `allow_udp`); mod_asip logs a warning at
  start and reload for each `ejabberd_sip` listener that is not TLS;
- 5061 reachable by the PBX only: firewall it to the PBX's address, or
  bind the listener (`ip:`) to a private interface the PBX shares. esip
  caps neither the number of connections nor how long one may idle (each
  may buffer up to 128 KiB of a message), so an open listener is anyone's
  to fill; mod_asip warns of a listener on every address;
- the `mod_asip` block above, `peer_password` a long random secret, and no
  `mod_sip`;
- the host's name resolving to ejabberd in DNS (the PBX registers to it and
  sends its in-dialog requests to it), or `contact`;
- one node: the calls, the PBX's registrations and the numbers seen are
  the node's own tables, so run the gateway on a single ejabberd node (in
  a cluster the device's session and the call, or the PBX's binding, may be
  on different nodes, and calls fail);
- the configuration file holds `peer_password` in the clear, and a crash
  report of the module's start may print its options: keep both (and the
  logs) as private as a component's secret.

FreeSWITCH's side (the lane's `tests/sip/freeswitch.xml` is a working one):

- a sofia profile with TLS (`tls`, `tls-only`, `tls-verify-policy out` and
  the CA of ejabberd's certificate in its `tls-cert-dir`/cafile.pem), its
  `context` the dialplan of the users' calls;
- `auth-calls false` with `apply-inbound-acl` naming a list of ejabberd's
  address only: mod_asip answers no digest challenge to its INVITEs;
- a gateway: `username` the `peer` (pbx), `password` the `peer_password`,
  `realm` and `from-domain` the host, `proxy` the host and the listener's
  port, `register-transport tls`, a short `expire-seconds` (120: a binding
  outlives its connection until it expires), and `caller-id-in-from false`
  (mod_asip takes the PBX's INVITE only from its own account);
- the users' calls: `destination_number` is the dialled number (`*21#`
  arrives as `*21%23` on the wire and as `*21#` in the dialplan), the
  caller's bare JID in `${sip_h_X-XMPP-From}`; answer, bridge, `respond 486`
  and so on as for any call;
- calls to users: `bridge {sip_cid_type=pid,media_webrtc=true,
  absolute_codec_string='OPUS,PCMU,PCMA'}sofia/gateway/ejabberd/<user>`
  (or any user part with `sip_h_X-XMPP-To=<user>%40<host>`): the caller's
  number goes in P-Asserted-Identity, and the device's WebRTC description
  needs `media_webrtc`;
- a public `ext-rtp-ip` for the media.

## What it does not do

- **IPv6 SIP.** esip 1.0.61 parses no IPv6 literal in a Via or a URI: the
  PBX must reach ejabberd over IPv4. Our Contact and Via name the host.
- **Digest towards the PBX.** The PBX's profile facing ejabberd runs
  `auth-calls false` with an inbound ACL of ejabberd's address; a 401/407 to
  our INVITE ends the call (general-error).
- **Early media, trickle to the PBX, ICE restart, video, SIP INFO DTMF**:
  as tackysip (its NOTES.md).
- **Session refreshes of its own**: no UPDATE or re-INVITE is ever sent;
  the PBX refreshes (see Calls).
- **A cluster**: single node (see Deployment).
- **An inactivity guard on an established call.** A PBX connection that
  drops ends the call at once (connectivity-error); a live PBX that ends
  its leg without a BYE leaves the user busy until the device hangs up.
- **Bindings that know their connection is gone before it is**: a plain
  (non-outbound) registration outlives its connection until it expires; a
  dead connection's binding is skipped when forking, but a half-open one
  (no FIN) is forked to until Timer B, while the live binding's answer
  wins. Hence the PBX's short `expire-seconds`.
- **The numbers' presence across a restart**: the table of numbers seen
  (used only to move their presence on a `host` change) is the module
  process's; after a restart a user's numbers are announced again on its
  next probe.

## Tests

Two suites, each on an ejabberd started in the test node:

- `mod_asip_tests` (`mod_asip_tests.yml`: two hosts, TCP and UDP SIP
  listeners): options and accessors, setup errors and warnings, REGISTER
  (digest, nonces minted, foreign, stale, replayed, bindings, expiry, 423,
  CSeq order, flows over TCP and UDP and their keepalive, UDP refused
  without `allow_udp`, the registrar gone), SIP outside calls, disco and
  caps (to the allowed only), `jabber:iq:gateway`, presence of the service
  and the numbers, bounces and the access rule, the numbers following a new
  `host` (and routers racing at the table's cap), helpers.
- `mod_asip_call_tests` (`mod_asip_call_tests.yml`: TCP, TLS and IPv6 SIP
  listeners, short timers): calls both ways between devices (processes with
  ejabberd_sm sessions) and a PBX speaking SIP over the listener with
  FreeSWITCH 1.11's offer and answer (`test/fixtures/`), every outcome and
  timer above, forks, in-dialog requests (offers answered or refused,
  session timers, a stranger's on the dialog's tags, a late 2xx of a BYE),
  refusals, dropped connections, the ring budget, the module stopped under
  live calls.

- `make test-sip` (tests/sip/sip.sh): the real thing at the signalling
  level. libtacky's ejabberd 26.09 rig with this tree's beams and a TLS SIP
  listener, a real FreeSWITCH 1.11.3 registering over TLS, and scripted
  devices (libtacky's tackyd): calls out answered (the INVITE as
  FreeSWITCH reads it, byte for byte; the device's own description but for
  the candidates written in), hung up both ways, busy, a feature code
  declined, cancelled while ringing; calls in to both devices, taken by
  one, retracted on the other, answered, hung up both ways, rejected, timed
  out, cancelled, to nobody; busy both ways; presence, disco, caps,
  `jabber:iq:gateway`, bounces, a stranger's session-terminate; mod_sip not
  loaded. 66 checks.

`mod_asip`, `mod_asip_call`, `mod_asip_registrar` and `mod_asip_opt` are
covered at 100 % (build-modules.sh holds them at 99), the translators at 100.
