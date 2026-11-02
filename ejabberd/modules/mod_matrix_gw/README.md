# mod_matrix_gw (the fork)

Matrix federation for ejabberd: ProcessOne's Matrix gateway as ejabberd
26.09.1 ships it (`src/mod_matrix_gw*.erl`, `include/mod_matrix_gw.hrl`,
committed unchanged first), made to federate with today's homeservers. The
module names are upstream's, so in this repository's image the fork's beams
replace the release's own, and every change reads as a diff against
26.09.1 that can be offered back to ProcessOne.

A user of the server is `@user:<domain>` to the federation (`matrix_domain`
is the XMPP domain). A Matrix user `@bob:example.org` is the JID
`bob%example.org@matrix.<domain>` to the clients here, and a direct chat
with that JID is a Matrix direct room; a Matrix room `#room:example.org`
(or `!id:example.org`) is the MUC room `#room%example.org@matrix.<domain>`,
joined and left by presence.

## Files

| file | |
|---|---|
| `src/mod_matrix_gw.erl` | upstream's: the HTTP handler (`/_matrix`), signing, canonical JSON, options |
| `src/mod_matrix_gw_room.erl` | upstream's: a process per room, auth rules, state resolution, the XMPP mapping |
| `src/mod_matrix_gw_s2s.erl` | upstream's: a process per remote server, its keys, X-Matrix auth, the EDU queue |
| `src/mod_matrix_gw_opt.erl`, `src/mod_matrix_gw_sup.erl`, `include/mod_matrix_gw.hrl` | upstream's |
| `src/mod_matrix_gw_http.erl` | the fork's: server discovery, verified TLS, the API's JSON answers |
| `src/mod_matrix_gw_xmpp.erl` | the fork's: XMPP stanzas to Matrix events and EDUs and back, as functions of their input |
| `src/mod_matrix_gw_store.erl` | the fork's: what a room keeps across a restart (mnesia) |
| `src/mod_matrix_gw_muc.erl` | the fork's: a Matrix room as a complete MUC room (below, "Rooms"), and the aliases of the rooms made here |
| `test/mod_matrix_gw_tests.erl` | eunit, run by the image's build stage (`make test`) |
| `upstream/*.patch` | the fork as a patch series for ProcessOne's ejabberd (below) |

The rig that tests federation itself is `tests/matrix.sh` (`make
test-matrix`, below).

## Configuration

In this repository's image (`ejabberd/ejabberd.yml`):

```yaml
listen:
  -
    port: 8448
    ip: "::"
    module: ejabberd_http
    tls: true                  # the domain's certificate; the other side verifies it
    request_handlers:
      /_matrix: mod_matrix_gw
modules:
  mod_matrix_gw:
    key_name: "anotherim"
    key: MATRIX_KEY            # a base64 ed25519 seed; make env makes it once (secrets.env)
    matrix_id_as_jid: false
```

| option | default | |
|---|---|---|
| `matrix_domain` | `@HOST@` | the Matrix server name; the fork accepts the XMPP domain written out too (upstream's `econf:host()` refused any vhost of the server: `route_conflict`) |
| `host` | `matrix.@HOST@` | the gateway's XMPP service: Matrix users and rooms are JIDs there |
| `key_name`, `key` | | the federation signing key; never change it once other servers have seen it |
| `matrix_id_as_jid` | `false` | upstream's: `true` rewrites s2s bounces to the gateway |
| `notary_servers` | `[]` | upstream's |
| `leave_timeout` | `0` | seconds between the last resource leaving a room and the Matrix leave |
| `tls_cacertfile` | (the system's store) | the fork's: a PEM file of the CAs other servers' certificates are verified against (a test CA) |

The server name is the domain and federation listens on `<domain>:8448`,
so no delegation is needed. A deployment whose apex cannot listen on 8448
serves `/.well-known/matrix/server` from the apex over HTTPS, `{"m.server":
"matrix.<domain>:8448"}`, and keeps `matrix_domain` at the domain (prod
does this today). Changing the server name later makes every Matrix user
of the server a different user to the federation.

## The Debian package (ProcessOne's ejabberd 26.09-1 .deb)

`make module-deb` writes `dist/ejabberd-mod-matrix-gw_<version>_amd64.deb`
beside the other modules' packages: the image's own beams (compiled with
the release's erl, eunit passed), installed into
`/opt/ejabberd-26.09/lib/anotherim-mod_matrix_gw/ebin`, a directory of its
own, so no file of ProcessOne's package is replaced. The release's own
`mod_matrix_gw` beams stay where they are; the fork's shadow them because
that directory comes first on the code path. In `/opt/ejabberd/conf/ejabberdctl.cfg`:

```sh
ERL_OPTIONS="-pa /opt/ejabberd-26.09/lib/anotherim-mod_matrix_gw/ebin"
```

then restart ejabberd (a reload does not change the code path), and
configure the module and the 8448 listener as above. Check:

```sh
curl -s https://<domain>:8448/_matrix/federation/v1/version
# {"server":{"name":"ejabberd/mod_matrix_gw-tacky","version":"0.1+<commit>"}}
```

The release's own module answers `ejabberd/mod_matrix_gw`, version `0.1`:
without the `-pa` line, that is what runs. `make test-matrix-deb` installs
the package on the release as ProcessOne ships it (the Dockerfile's base
stage) and checks both answers. The package depends on exactly ejabberd
26.09-1: rebuild it for any other release.

## What crosses

| XMPP | Matrix | |
|---|---|---|
| `<message type='chat'>` with a body to `u%srv@matrix.<domain>` | `m.room.message` `m.text` in the direct room (made with the first message, `is_direct` invite) | both ways; the XMPP id of a message from Matrix is its event id, the event of a message from XMPP carries its XMPP id (`net.process-one.xmpp-id`, upstream's key) |
| XEP-0308 `<replace id/>` | `m.replace` relation | both ways, in rooms too |
| XEP-0444 `<reactions id/>` | `m.reaction` annotations, one per key; a key taken back is a redaction of its `m.reaction` | both ways; in a room a reaction names the stanza-id, which is the event id |
| XEP-0085 `<composing/>` / another state | `m.typing` EDU, typing true / false | both ways, rooms too |
| XEP-0333 `<displayed id/>` | `m.receipt` `m.read` | both ways in direct chats; in rooms XMPP to Matrix only (MUC has no read markers of others); a message from Matrix is `<markable/>` |
| MUC join (presence), `<history maxstanzas/ since/ seconds/>` | `make_join` / `send_join` | occupants, own presence (110), up to 100 last messages (from `/backfill` pages on the first join), the subject (`m.room.topic`) |
| MUC leave (unavailable) | `m.room.member` leave after `leave_timeout` | the occupant gets its own unavailable presence |
| mediated MUC invite, XEP-0249 invite | an invite to a room | both ways (below, "Rooms") |
| the rest of a room | members, power levels, name, topic, avatar, redactions, aliases | below, "Rooms" |
| | `m.notice`, `m.emote` (`/me ...`), media (its name and `mxc://`) | Matrix to XMPP |
| | `m.room.redaction` of a message in a direct chat, `m.room.encrypted`, `m.presence` | not carried (end-to-end encryption and a direct chat's retractions are the next package's; presence is not mapped, by decision) |

## Kept across a restart

Upstream kept everything in its room processes and in `ram_copies`
tables. `mod_matrix_gw_store` keeps each room's version, its kind (a
direct room with its two users, or a multi-user room), every state event
with its state map and the forward extremities, in mnesia
(`matrix_room_meta` disc_copies, `matrix_room_event` disc_only_copies); a
message event is dropped once it stops being an extremity. At start every
kept room's process comes back: a direct chat continues in its room (the
direct lookup is rebuilt), a room takes its next event; a local member of a
room gets ten minutes (or `leave_timeout`, if longer) to join again by
presence before the gateway leaves the room for her. History after a
restart is the XMPP archive's (direct chats) or a new backfill (rooms).

A shutdown is no leave: the sessions ejabberd closes when it stops (with
the `system-shutdown` stream error, which `ejabberdctl stop` sends a second
before the `ejabberd_stopping` hook runs) make nobody leave a Matrix room,
and the members have the grace above to come back. A room's version and
kind and every state event (a join, a leave) are synced to disk as they are
saved, so a crash (the VM killed) loses at most the last messages, which
only makes the next event's `prev_events` older. The image's entry point
(`ejabberd/entrypoint.sh`) turns a container stop into `ejabberdctl stop`.

## Diagnosis (2026-10-25)

What fails with the module as ejabberd 26.09.1 ships it, measured on the
rig (`make test-matrix`) against Synapse with upstream's sources built into
the same image in place of the fork's (the commit that imported them,
`git show <first fork commit>:ejabberd/modules/mod_matrix_gw`, eunit off),
and against prod from outside. Each item below is a group of rig checks
that fail upstream and pass with the fork.

Prod (another.im, from outside): `/.well-known/matrix/server` on the apex
delegates to `matrix.another.im:8448`, which answers over a valid
certificate (`*.another.im`) on IPv4 and IPv6; `key/v2/server` is signed
for `another.im` (`ed25519:key1`) and `federation/v1/version` is the
release's own (`ejabberd/mod_matrix_gw` 0.1). So other servers reach the
gateway; what fails is what it does with them, below.

The rig (Synapse pinned by digest, its rooms of version 12 by default;
ejabberd's OTP 28):

Upstream passes 23 of the rig's 56 checks and the fork all 56 (`make
test-matrix`, 2026-10-26). What fails upstream, by the rig's block:

1. **Profiles.** `query/profile` answers `{}` for every user, known or not
   (no `displayname`, no `M_NOT_FOUND`), so Element shows a local user as her
   bare Matrix id; `federation/v1/version` cannot tell the fork from the
   release.
2. **Corrections and reactions.** An XEP-0308 correction becomes a new
   message on the Matrix side and an `m.replace` a new message on the XMPP
   side; reactions (XEP-0444, `m.reaction`) are dropped both ways. Text
   itself crosses both ways in direct chats.
3. **Room history.** A MUC join gets the members, its own presence and the
   subject, but none of the room's last messages.
4. **Restarts (the likeliest reason prod "just does not work").** Every
   room lives only in its process and in `ram_copies` tables: after a
   restart of ejabberd (an upgrade, a crash, a host reboot) bob's next
   message in his direct chat with ann is refused (the room is unknown,
   the PDU dropped), ann's answer makes a new direct room (a new invite
   on bob's side, the conversation split), and a room ann was in takes no
   further event until she joins it again from scratch. A container
   stop also killed ejabberd outright (`ejabberdctl foreground` under
   tini: the shell dies of the SIGTERM, the VM with the container), so
   nothing was ever shut down cleanly (`entrypoint.sh` fixes that for the
   image). Two block-4 checks pass upstream only because the room is
   gone: there is nobody left to leave.
5. **Typing and receipts.** `/send`'s `edus` are never read and no EDU is
   ever sent: no `m.typing`, no `m.receipt` either way (the block's
   direct-chat messages are also lost to block 4's restart upstream).
6. **Conformance.** `/send` answers `{}` or `{"$id": {}}` instead of
   `{"pdus": {...}}`; a request signed for another destination is served;
   `/state`, `/state_ids`, `/query/directory` and every endpoint not served
   answer 404 with an HTML page, or 400 with a text body, never the spec's
   JSON with an `errcode`; there is no `make_leave`/`send_leave`, so a
   remote user declining an invite of ours is a leave on her server only and
   stays invited here; `/user/devices` lists a made-up device
   (`ejabberd/mod_matrix_gw`, no keys) that other servers' clients take for
   one of the user's devices.
7. **Robustness.** One PDU the module cannot read (here a message event
   with no sender) crashes the HTTP handler (`no function clause matching
   mod_matrix_gw:prune_event/2`): the whole transaction answers 500, the
   other server retries the same transaction and backs off from this
   server altogether, so nothing else it sends arrives meanwhile; an
   unknown room version is `400 Bad Request` text instead of
   `M_INCOMPATIBLE_ROOM_VERSION`, a body over the limit `400` instead of
   `413 M_TOO_LARGE`. The block's two direct-chat checks fail upstream
   because of block 4's restart, not of what this block sends.

Not measured on the rig, from reading: Element creates direct chats
encrypted by default, and with no device keys served (`/user/devices`,
`/user/keys/query`, `/user/keys/claim`) its messages to a local user are
`m.room.encrypted` the gateway shows as nothing; end-to-end encryption is
the next package's (`mod_matrix_gw_e2e`).

What upstream does right on the rig, contrary to a first reading: a
direct chat's text both ways (bob's `is_direct` invite joined, ten
messages each way, ann writing first to a new user), a room's join with its
members and ann's own presence, a mediated invite joined, and federation
TLS: OTP 28's `httpc` verifies the peer against the system's CA store by
default, so a certificate for another name is refused (the fork makes it
explicit, adds `tls_cacertfile`, SNI and the Host header for SRV and
delegated names, and the spec's discovery order).

## The rig

`make test-matrix` (`tests/matrix.sh`, `tests/compose.matrix.yaml`,
`tests/matrix/`): the image as `another.test`, a Synapse as `synapse.test`
and a client container, on one network, both servers on 8448 under a CA
the script makes (ejabberd trusts it as its system store, Synapse through
`federation_custom_ca_list`). `mx.py` drives Synapse users through
matrix-nio, `xmpp.py` an XMPP session, `fed.py` signs requests (or events)
as `synapse.test` from Synapse's container. `scenarios.sh` has a line per
check, numbered by the WP1 list of `matrix-e2ee-design.md` §4.2.
Block 4 restarts ejabberd (`compose restart -t 30`: without `-t`, compose
on podman kills the container at once) and then kills it outright, a
crash, each with a direct chat and a room in use.
`MATRIX_ONLY="2 5"` runs those blocks, `KEEP=1` leaves the rig up,
`VERBOSE=1` shows every driver's output; podman needs its service
(`podman system service --time=0`) for compose.

## The patch series for ProcessOne

`upstream/` has the fork's changes as four patches for ProcessOne's
ejabberd (`git am upstream/*.patch` on master, beaaed620 of 2026-10-22, or
on the 26.09.1 tag, whose `mod_matrix_gw*` files are the same), each one
compiling on its own against 26.09-1:

1. `matrix_domain` validated with `econf:domain()`;
2. server discovery and verified TLS (`mod_matrix_gw_http`,
   `tls_cacertfile`), the destination check, `valid_until_ts`, the EDU
   queue, an unreachable server failing the transaction;
3. the federation API (the `/send` answer and EDUs, JSON errors, profile,
   devices, `/state`, `/query/directory`, `make_leave`/`send_leave`, soft
   failure) and the XMPP side (`mod_matrix_gw_xmpp`: ids, corrections,
   reactions, typing, receipts, the MUC join with history and subject);
4. rooms kept across a restart (`mod_matrix_gw_store`) and a shutdown that
   is no leave.

The series is the fork's code as of its making, with the fork's version
name (`-tacky`, the build stamp) and its "the fork:" comments taken out
and ejabberd's licence header on the new files; the eunit suite and the
rig are this repository's and not part of it. The user offers it upstream;
nothing here submits it. A later change to the fork is not in the series
until it is made again.

## Not done here

- End-to-end encryption (device keys, to-device, `m.room.encrypted`) and
  redactions as retractions: the next package (`mod_matrix_gw_e2e.erl`).
- `m.presence` is ignored both ways; a read receipt in a room is not
  shown on XMPP (MUC has no read markers of others).
- The gateway publishes the aliases of the rooms made here only, serves
  no `/publicRooms`, `/hierarchy`, `/event_auth`, `/timestamp_to_event`,
  `/openid`, `/v1/send_join`, `/v1/invite`, knocks.
- Upstream's remaining TODOs: `send_join` answers of a multi-user room are
  not signature-checked, `join_authorised_via_users_server` is not
  verified, `/event` scans every room, `get_missing_events` stops at 20.
- The rig has no second homeserver (continuwuity) and no libtacky driver
  yet (the end-to-end package brings it).

## Matrix calls

1:1 calls between a Matrix user and a user here use the Matrix VoIP
module's room events (`m.call.invite`, `m.call.answer`, `m.call.candidates`,
`m.call.select_answer`, `m.call.negotiate`, `m.call.reject`, `m.call.hangup`,
`m.call.sdp_stream_metadata_changed`), carried unchanged in a direct chat
(`src/mod_matrix_gw_call.erl`). The gateway reads none of their JSON: the
device's call driver does.

- **Matrix to XMPP**: every `m.call.*` event of a direct room reaches the
  local user as
  `<message type='chat' from='bob%example.org@matrix.example.com' to='ann@example.com'>`
  with `<event xmlns='urn:tacky:matrix-e2e:0' type='m.call.invite' id='$event'
  room='!room:example.org' sender='@bob:example.org' ts='…'>` holding the
  event's content as JSON, and upstream's `<x xmlns='p1:matrix' room_id='…'/>`.
  Her own events are not echoed back; events in multi-user rooms are not
  forwarded (1:1 calls only).
- **XMPP to Matrix**: a `<message>` from a local user to `u%srv@<gateway>`
  carrying such an `<event/>` adds the event `{type, content, sender}` to
  the direct room with that user, creating the room first exactly as a
  first text message does. Another `<event/>` type is refused with
  `not-acceptable`, content that is not a JSON object with `bad-request`;
  a sender of another server is ignored.
- **Discovery**: the gateway's disco#info and that of each Matrix user's
  JID carry `urn:tacky:matrix-e2e:0#calls`; a client offers calls in a
  Matrix chat only then.
- **Push**: mod_apush treats a forwarded `m.call.invite` as a XEP-0353
  `<propose/>`: an apush registration that takes calls gets an `apushKind
  voip` push whose `media` comes from the offer SDP's `m=` lines and whose
  `id` is the `call_id`. Other clients' registrations get whatever stock
  mod_push sends for the message. In an encrypted direct chat the invite
  is inside `m.room.encrypted` and is pushed as a message.
- **The rig**: `tests/matrix/calls.sh` (sourced by `tests/matrix.sh` after
  `scenarios.sh`; `MATRIX_ONLY=calls` alone) runs a call each way against
  the rig's Synapse in an unencrypted direct chat: erin's invite, select_answer
  and hangup reach ann as the `<event/>`, ann's answer and candidates reach
  erin's room as hers, ann's invite to frank makes the direct room and his
  reject comes back, and the two refusals. `mxcall.py` and `xmppcall.py`
  are `mx.py` and `xmpp.py` with an `event` step and the call's id in
  their lines. The events carry a call's fields, no media: the clients'
  media (Element, the app) is not part of the rig.

## Rooms

A Matrix room is a MUC room at `!<hex>%<server>@matrix.<domain>` or
`#<alias>%<server>@matrix.<domain>` (`src/mod_matrix_gw_muc.erl` maps,
`src/mod_matrix_gw_room.erl` holds the room's state), XEP-0045 both ways,
no MIX, no MUC-Sub:

- **Occupants.** Every `m.room.member` change is the occupants' presence:
  a join, a leave, a kick (unavailable, status 307, the actor and the
  reason), a ban (301, affiliation outcast), a display name change (the
  presence again with XEP-0172 `<nick/>`). The nick stays `user:server`
  (upstream's, stable); every presence and groupchat message carries the
  real JID in its item (the room is not anonymous) and a XEP-0421
  `<occupant-id/>`, a hash of the room and the user id. A member's
  `avatar_url` is not carried (no hash without fetching every member's
  picture).
- **Affiliations and roles** come from the power levels: owner from 100 (a
  room creator of version 12 is above), admin from the state default,
  member for the rest of the members (an invited user too), outcast for a
  ban; moderator from the kick level, visitor below the level to send a
  message, participant otherwise. A power levels change sends the presence
  of every member whose affiliation or role it changes.
- **Admin requests** (XEP-0045 §8-§10) of a local member are her Matrix
  events: role none = kick, affiliation outcast = ban, affiliation none of
  an outcast = unban (of an invitee: the invite withdrawn), affiliation
  member of a non-member = invite, role moderator / affiliation admin /
  owner = her power level raised to the kick level / the state default /
  100, role participant or affiliation member/none of a raised user = back
  to the room's default. Affiliation and role lists are read from the
  state. Every such event goes through the room's auth rules before it is
  signed (`add_event/2`): what the rules refuse is the iq's `forbidden` and
  never reaches the federation.
- **Identity.** `m.room.name` is disco#info's identity name and
  `muc#roomconfig_roomname`, `m.room.topic` the subject and
  `muc#roominfo_description`; their changes are a subject message and
  status 104. `m.room.join_rules` public is `muc_open`, anything else
  `muc_membersonly`. `m.room.avatar` is the room's vCard (XEP-0054 on the
  room JID; the picture fetched through the media module into the store and
  read from there) and the XEP-0153 hash on the room's own presence
  (XEP-0486), and `muc#roominfo_avatarhash`. From XMPP: a subject from an
  occupant is `m.room.topic`, the configuration form (`muc#owner`) sets
  `m.room.name` and the topic.
- **Invites.** A mediated invite (XEP-0045 §7.8.2) to the room, or a direct
  invite (XEP-0249) sent to a Matrix user's JID, is an `m.room.member`
  invite; a remote invitee's server gets `/v2/invite` with the room's
  stripped state. A local user invited by a local user gets a mediated
  invite from the room; one invited from Matrix gets upstream's.
- **Moderation.** XEP-0425 (`<moderate id/>` 1.0, and 0.2's `<apply-to/>`)
  of a message by its stanza-id (the event id) is an `m.room.redaction`,
  allowed for the message's sender or from the redact level. A redaction
  from Matrix is a retraction message of its own, never a deletion:
  XEP-0424 `<retract/>` from the sender for her own message, XEP-0425
  `<retract><moderated by/></retract>` from the room for a moderator's,
  both with a fallback body (`mod_matrix_gw_muc:retraction/4`).
- **A room made from XMPP.** A local user's join of `#name%<our domain>@matrix.<domain>`
  that does not exist makes a Matrix room of version 10, invite only,
  history shared with members, with her as its owner (status 201 on her
  presence) and `#name:<domain>` as its canonical alias, which
  `/query/directory` answers while the gateway is in the room (a Matrix
  user invited joins it by the alias). The alias goes with the room when
  the last local member leaves it.
- **Typing and receipts.** XEP-0085 chat states in the room are `m.typing`
  both ways; a XEP-0333 `<displayed/>` of a stanza-id is the user's
  `m.receipt` (so Matrix clients show where she read).
- **History.** `<history/>` asks up to 100 messages (`maxstanzas`, `since`,
  `seconds`); the first join of a room backfills up to 100 messages in
  `/backfill` pages, each with its event id as stanza-id.

The rig's block `rooms` (`tests/matrix/rooms.sh`, `MATRIX_ONLY=rooms`) runs
each of these against Synapse; `test/mod_matrix_gw_muc_tests.erl` the
mapping and a whole room made from XMPP on a running gateway.
