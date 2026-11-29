# mod_matrix_gw (the fork)

Matrix federation for ejabberd: ProcessOne's Matrix gateway as ejabberd
26.09.1 ships it (`src/mod_matrix_gw*.erl`, `include/mod_matrix_gw.hrl`,
committed unchanged first), made to federate with today's homeservers. The
module names are upstream's, so in this repository's image the fork's beams
replace the release's own, and every change reads as a diff against
26.09.1 that can be offered back to ProcessOne.

A user of the server is `@user:<domain>` to the federation (`matrix_domain`
is the XMPP domain; a local part's bytes but `a-z 0-9 . _ - / +` written
`=xx`, libtacky's megolm-0 §1.1). A Matrix user `@bob:example.org` is the JID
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
| `src/mod_matrix_gw_media.erl` | the fork's: files, images, audio and video through the server's upload store (root README, "Matrix files") |
| `src/mod_matrix_gw_call.erl` | the fork's: 1:1 calls, `m.call.*` of a direct chat to the local user (below, "Matrix calls") |
| `src/mod_matrix_gw_e2e.erl` | the fork's: the end-to-end keys translated, the devices' PEP items to the federation and Matrix users' keys to XMPP; the claim through `mod_megolm` (below) |
| `src/mod_matrix_gw_todevice.erl` | the fork's: to-device messages, `<message><to-device/></message>` to a bare JID and `m.direct_to_device`, both ways (below) |
| `src/mod_matrix_gw_event.erl` | the fork's: room events on the end-to-end wire both ways, the room iqs, `matrix_sent` (below, "End-to-end room events") |
| `src/mod_matrix_gw_muc.erl` | the fork's: a Matrix room as a complete MUC room (below, "Rooms"), and the aliases of the rooms made here |
| `src/mod_matrix_gw_content.erl` | the fork's: what a message carries besides its text (replies, mentions, places, polls, stickers, receipts), both ways, as functions of their input |
| `src/mod_matrix_gw_profile.erl` | the fork's: names and avatars, ours to the federation and Matrix users' to XMPP (vCard, XEP-0153, XEP-0172) |
| `src/mod_matrix_gw_service.erl` | the fork's: service users, an XMPP service (MUX) as one Matrix user of ours (below, "Service users and service rooms") |
| `src/mod_matrix_gw_rtc.erl` | the fork's: MatrixRTC calls (`https://ns.another.im/matrix-rtc/0`): membership state both ways, `<room-state/>`, delayed events, OpenID tokens and `/openid/userinfo` (below, "MatrixRTC calls") |
| `test/mod_matrix_gw*_tests.erl` | eunit, a suite per file of the fork's (`_tests` the base, `_call`, `_media`, `_e2e`, `_todevice`, `_event`, `_muc`, `_content`, `_profile`, `_rtc`, `_service`), run by the image's build stage (`make test`), each of the fork's own files at 90 % of its lines at least; before them xref checks that no call from one of the fork's modules to another names a function exported for the tests alone (`mod_matrix_gw_rtc:caps_features/2` was: every device's to-device courier crashed on it in the image) |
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
| `leave_timeout` | `600` | seconds a member whose last session in a room ended (her client gone, not her leave) keeps her Matrix membership before the gateway leaves for her; a leave of the room from a session that goes on is the Matrix leave at once (the fork's: upstream waited this for both, 0 by default, so every lost phone session was a leave) |
| `tls_cacertfile` | (the system's store) | the fork's: a PEM file of the CAs other servers' certificates are verified against (a test CA) |
| `todevice_max` | `10000` | accepted and ignored since megolm/0 (no queue per device any more) |
| `upload_url` | where `mod_s3_upload` says its objects are read (`download_url`, else `bucket_url`) | the fork's: the store's base URL; only a file under it crosses to Matrix, and the files fetched from Matrix are put there through XEP-0363 slots the gateway asks `upload.<domain>` for (the ACL `matrix_gateway` in the access rule `upload`) |
| `media_max_bytes` | `104857600` | the fork's: the largest file fetched from Matrix or served from the store; also how many fetches run at once (256 MiB / it, at most 4, at least 1) |
| `media_max_entries` | `100000` | the fork's: how many of the users' files have an `mxc://` id, and how many fetched remote files are remembered; past it the oldest are forgotten |
| `matrix_encrypt_dms` | `true` | the fork's: a direct chat a device's first `m.room.encrypted` `<event/>` makes is encrypted (`m.room.encryption` among its first events); one a plain message or another event makes never is, one `<encryption/>` makes always is |
| `rtc_transports` | `[]` | the fork's: the MatrixRTC foci `<transports/>` names, a list of maps: `{type: livekit, livekit_service_url: "https://…"}` (an lk-jwt-service, generation A) and `{type: m.livekit, url: "wss://…", server_name: …}` (generation B); with none, the users join calls and start none |
| `rtc_member_format` | `auto` | the fork's: the call membership the devices write, `legacy` (`org.matrix.msc3401.call.member`), `sticky` (`m.rtc.member`) or `auto` (the room's live members', legacy with none) |
| `rtc_max_delay_ms`, `rtc_max_delayed_per_user` | `86400000`, `10` | the fork's: MSC4140's bounds, the longest delay of a delayed event and how many a user may have |
| `service_users` | `[]` | the fork's: XMPP services that are each one Matrix user of ours, a list of `{host, user, name}`: every JID of `host` is `@user:<matrix_domain>`, named `name` (below, "Service users and service rooms"); the image has `{host: mux.<domain>, user: mux, name: MUX}` |

The audit's limits (rates per origin, fetch deadlines, sizes; "Against a
hostile server or user" below) are constants, not options.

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
26.09-1: rebuild it for any other release. Its version is the date of the
last commit that changed this directory, so a fix cherry-picked onto
another branch for a hotfix package (2026-11-28: the `caps_features/2`
export, 0~20261128.005633) sorts after the branch it came from until that
branch changes the directory again.

## What crosses

| XMPP | Matrix | |
|---|---|---|
| `<message type='chat'>` with a body to `u%srv@matrix.<domain>` | `m.room.message` `m.text` in the direct room (made with the first message, `is_direct` invite) | both ways; the XMPP id of a message from Matrix is its event id, the event of a message from XMPP carries its XMPP id (`net.process-one.xmpp-id`, upstream's key) |
| XEP-0308 `<replace id/>` | `m.replace` relation | both ways, in rooms too; a local user's XMPP id is found past the room's memory (a restart, its last 1,000 ids) in `matrix_sent`, hers or another local member's of the room |
| XEP-0444 `<reactions id/>` | `m.reaction` annotations, one per key; a key taken back is a redaction of its `m.reaction` | both ways; in a room a reaction names the stanza-id, which is the event id |
| XEP-0085 `<composing/>` / another state | `m.typing` EDU, typing true / false | both ways, rooms too |
| XEP-0333 `<displayed id/>` | `m.receipt` `m.read` | both ways in direct chats; in rooms XMPP to Matrix only (MUC has no read markers of others); a message from Matrix is `<markable/>` |
| MUC join (presence), `<history maxstanzas/ since/ seconds/>` | `make_join` / `send_join` | occupants, own presence (110), up to 100 last messages (from `/backfill` pages on the first join), the subject (`m.room.topic`) |
| MUC leave (unavailable) | `m.room.member` leave at once; when her session ended (no leave of hers), after `leave_timeout` (ten minutes) unless she is back | the occupant gets its own unavailable presence |
| a groupchat message the room's rules refuse | | an error stanza from the room: `not-acceptable` to one who is no occupant (kicked, never let in), `forbidden` otherwise; a private message to an occupant is `feature-not-implemented`, a reaction or marker naming nothing here `item-not-found`, an iq with no child or several `bad-request`, a MUC join of a direct chat's JID `not-acceptable` |
| mediated MUC invite, XEP-0249 invite | an invite to a room | both ways (below, "Rooms") |
| the rest of a room | members, power levels, name, topic, avatar, redactions, aliases | below, "Rooms" |
| | `m.notice`, `m.emote` (`/me ...`), `m.server_notice`, any msgtype with a body (its `body`; `formatted_body`, the HTML, is dropped) | Matrix to XMPP; XEP-0393 styling from XMPP goes as the body's text |
| XEP-0461 `<reply to id/>`, its XEP-0428 fallback | `m.relates_to` `m.in_reply_to` | both ways, chats and rooms (`mod_matrix_gw_content`); no fallback is sent to Matrix (spec v1.13) and a Matrix `> ` fallback is stripped; the XMPP side gets a `> ` quote of the message replied to (a fallback span) when the room knows it; `m.thread` is read as a reply to its parent, else its root (no thread XEP in this stack) |
| XEP-0372 `<reference type='mention' uri='xmpp:…'/>`, XEP-0513 `<mention/>` | `m.mentions` `user_ids` (and `room`) | both ways; to XMPP each reference spans the pill's text, the MXID or its local part in the body; a reply mentions the sender of what it answers |
| XEP-0080 `<geoloc/>`, a body that is a `geo:` URI alone | `m.location` (`geo_uri`, MSC3488's `location`) | both ways; to XMPP the body is the `geo:` URI with the `<geoloc/>` (description: the Matrix body); a live location (libtacky's live-location-0) is one `m.location` per message it sends with a `<geoloc/>`, its moves are not beacons (no MSC3489) |
| `urn:fluux:poll:0` `<poll/>`, a XEP-0444 reaction with a poll's emoji, `<poll-closed/>` | MSC3381 `org.matrix.msc3381.poll.start` / `.response` / `.end` (the `m.poll.*` names read too) | both ways; a poll from XMPP has its emojis as answer ids; one from Matrix gets 1️⃣ … 🔟, then 🇦 … in answer order; a vote is the voter's reaction set, a response from Matrix becomes it; an end from Matrix is a `<poll-closed/>` with the tally of the votes the room saw (a single-answer poll counts a voter's last answer in option order) |
| XEP-0449 `<sticker/>` beside a XEP-0447 share | `m.sticker` | both ways; the share's `<desc/>` is the sticker's body; to XMPP a share of the store's copy with `<sticker/>` (no pack: Matrix names none) and the XEP-0428 fallbacks |
| XEP-0184 `<request/>`, XEP-0333 `<markable/>` | the other server's `/send` answer | direct chats: once the other server takes the event (no error for it in the answer), the sender gets `<received/>` of each kind it asked, from the Matrix user; rooms reflect the message itself (XEP-0045) |
| XEP-0359 `<stanza-id by='matrix.<domain>'/>` | the event id | on every message of a direct chat from Matrix, as on a room's |
| XEP-0334 hints | | everything a user sends crosses (`<no-store/>`, `<no-copy/>` change nothing on the Matrix side) |
| vCard (`NICKNAME`, else `FN`; `PHOTO`) | `query/profile` `displayname`, `avatar_url` | ours: the photo is put into the store once per picture (XEP-0363 slot) and named by an `mxc` of ours, which the federation downloads; a direct room's join the gateway makes carries the name, and the avatar once its `mxc` was minted (a photo never put into the store yet goes with the next join; Synapse asks `query/profile` anyway) |
| vcard-temp get on `u%srv@matrix.<domain>`, XEP-0172 `<nick/>`, XEP-0153 | the Matrix user's `query/profile` (kept an hour) | the vCard has `FN`, `NICKNAME` and the avatar as `PHOTO` (fetched through the media module); a direct chat's message names its sender in `<nick/>` (her `m.room.member`, else the cache); a subscription to the JID is accepted and a probe answered with an unavailable presence carrying the photo's hash and `<nick/>`: the contact shows offline, by the ruling below |
| XEP-0447 share (XEP-0446 metadata), XEP-0066 | `m.image`, `m.video`, `m.audio`, `m.file` (an `mxc://`) | both ways through the server's upload store (root README, "Matrix files"); an EncryptedFile goes to the device as its `<event/>` |
| `<event type='m.call.*'/>` in a direct chat | the VoIP module's `m.call.*` | both ways (below, "Matrix calls"); `m.call.invite` rings a phone through mod_apush |
| `<event xmlns='https://ns.another.im/megolm/0' type/>` | any message event type, as JSON | both ways, below ("End-to-end room events"): `m.room.encrypted`, redactions (with an XEP-0424 retraction), `m.room.encryption`, membership in direct chats, verification |
| `<send xmlns='https://ns.another.im/matrix-rtc/0'/>`, `<state/>` | MatrixRTC's membership, slot, notification and decline events | both ways, chats and rooms, below ("MatrixRTC calls") |
| | `m.presence` | not carried (not mapped, by decision) |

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
presence before the gateway leaves the room for her, as she gets
`leave_timeout` (ten minutes by default) when her own session ends. History
after a restart is the XMPP archive's (direct chats) or a new backfill
(rooms: the first join of a resource after the restart fetches the room's
last messages again, from a server in the room). The XMPP ids of what local
users sent are in `matrix_sent` (disc), so a correction, a reaction, a
marker, `<redact/>` or a XEP-0425 moderation of a message from before the
restart still names its event, and a redaction from Matrix of it retracts
it under its XMPP id.

A shutdown is no leave: the sessions ejabberd closes when it stops (with
the `system-shutdown` stream error, which `ejabberdctl stop` sends a second
before the `ejabberd_stopping` hook runs) make nobody leave a Matrix room,
and the members have the grace above to come back. A room's version and
kind and every state event (a join, a leave) are synced to disk as they are
saved, so a crash (the VM killed) loses at most the last messages, which
only makes the next event's `prev_events` older. The image's entry point
(`ejabberd/entrypoint.sh`) turns a container stop into `ejabberdctl stop`.

## What the gateway keeps (back these up)

Every table is mnesia on the node (`/opt/ejabberd/database`, the image's
volume): back up the whole directory, ejabberd stopped or with `ejabberdctl
backup`. `disc_copies` unless said:

| table | module | what |
|---|---|---|
| `matrix_room_meta`, `matrix_room_event` (`disc_only_copies`) | store | each room's version, kind, state events, extremities |
| `matrix_media`, `matrix_media_remote` | media | our files' `mxc` ids; the files fetched from Matrix and their copies' URLs |
| `matrix_user_stream`, `matrix_remote_user`, `matrix_room_share` | e2e | the local users' device-list stream ids, the remote users' keys (a cache), who shares a room with whom (the devices' keys are their PEP, the server's own backup) |
| `matrix_sent`, `matrix_sent_log`, `matrix_sent_seq` | event | the event ids of what local users sent, by XMPP id (indexed by event id too) |
| `matrix_edu_retry` | s2s | the EDU transactions a server did not take in their tries, held until it does |
| `matrix_room_alias` | muc | the aliases of the rooms made here |
| `matrix_local_avatar` | profile | our users' avatars as `mxc` ids |
| `matrix_delayed`, `matrix_openid` | rtc | the users' delayed events (MSC4140) and the OpenID tokens minted for them (an hour each) |

`matrix_room`, `matrix_direct` and the s2s tables are `ram_copies`, rebuilt
at start. The federation's signing key is `MATRIX_KEY` (`secrets.env`),
never to be changed: back it up with the deployment's secrets. Losing the
e2e tables makes the other servers fetch the local users' device lists
again (the stream ids start over) and the gateway fetch the remote users'.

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
The blocks after `scenarios.sh`'s seven, each a file sourced by
`matrix.sh` and named for `MATRIX_ONLY`: `calls` (1:1 calls), `8`/`media`
(files each way through the rig's own upload store, `store.py` in the
client container as `store.test`), `e2e-keys`, `todevice`, `e2e` (the
end-to-end keys, queues and room events, with matrix-nio's encryption on
the Matrix side), `rooms` (complete MUC rooms), `9`/`content` (profiles,
replies, mentions, places, polls, stickers, receipts), `device`
(libtacky's real device against the gateway, compose profile `device`:
`tests/matrix/device.tcl` runs dora's two installations in the
libtacky-build image over a libtacky checkout, `TACKY_SRC` (default
`../libtacky`, the checkout beside this repository), with its built
`_build/ext`, `TACKY_EXT` (default `$TACKY_SRC/_build/ext`; `matrix.sh`
stops with exit 2 before the rig comes up when the tree or its built
`core`, `crypto`, `omemo` or `sqlite3` extension is missing, and again once
the rig is up when the tree does not load in the device's container); `mxdev.py` is matrix-nio with its encryption;
`matrix-e2ee-design.md` §7.3's scenarios and files, a call and a room,
16 a room of version 12 with more events before the device's join than
`get_missing_events` brings, `DEVICE_ONLY` picks scenarios) and, last, `fedauth` (a hostile server:
`fed.py` under origins with no key, invites to refuse, a PDU whose
content was changed after it was signed, `pdu-forged`, and a claim flood,
`times N`). The store answers https on 9443 under the
rig CA (the `UPLOAD_URL`, as a real client refuses an http slot), which
Synapse's own HTTP client trusts too for the gateway's `Location`.
`make test-matrix-deb IMAGE=...` also runs block 1 and the device block's
first scenario on that image with the package in place of its gateway.
`MATRIX_ONLY="2 5"` runs those blocks, `KEEP=1` leaves the rig up,
`VERBOSE=1` shows every driver's output, `COMPOSE_PROJECT_NAME` names the
compose project so rigs run side by side (nothing is published on the
host); podman needs its service (`podman system service --time=0`) for
compose. A check that reads ejabberd's log reads the log file in the
container (`logged` in `scenarios.sh`): podman's journald driver drops
lines of a busy container.

## The patch series for ProcessOne

`upstream/` has the fork's changes as fifteen patches for ProcessOne's
ejabberd (`git am upstream/*.patch` on the 26.09.1 tag; 1-4 apply on
master of 2026-10-22, beaaed620, too), each one compiling on its own
against 26.09-1:

1. `matrix_domain` validated with `econf:domain()`;
2. server discovery and verified TLS (`mod_matrix_gw_http`,
   `tls_cacertfile`), the destination check, `valid_until_ts`, the EDU
   queue, an unreachable server failing the transaction;
3. the federation API (the `/send` answer and EDUs, JSON errors, profile,
   devices, `/state`, `/query/directory`, `make_leave`/`send_leave`, soft
   failure) and the XMPP side (`mod_matrix_gw_xmpp`: ids, corrections,
   reactions, typing, receipts, the MUC join with history and subject);
4. rooms kept across a restart (`mod_matrix_gw_store`) and a shutdown that
   is no leave;
5. files both ways through the server's XEP-0363 store
   (`mod_matrix_gw_media`; `upload_url`, `media_max_bytes`,
   `media_max_entries`);
6. 1:1 calls, the VoIP module's `m.call.*` (`mod_matrix_gw_call`);
7. rooms as complete MUC rooms (`mod_matrix_gw_muc`) and what a message
   carries (`mod_matrix_gw_content`, `mod_matrix_gw_profile`);
8. end-to-end encryption through the gateway (`mod_matrix_gw_e2e`,
   `mod_matrix_gw_todevice`, `mod_matrix_gw_event`; `todevice_max`,
   `matrix_encrypt_dms`);
9. the audit's hardening against a hostile server or user (below,
   "Against a hostile server or user");
10. the second audit's: the connection gate, PDUs checked and authorised
   against the state before them, bounded answers, held to-device EDUs,
   xmpp ids on disc, every stanza answered, `<room-info/>`'s redact level
   and powers (`leave_timeout` 600, `todevice_max` 10,000);
11. MatrixRTC calls (`mod_matrix_gw_rtc`; `rtc_transports`,
   `rtc_member_format`, `rtc_max_delay_ms`, `rtc_max_delayed_per_user`):
   call membership both ways, `<room-state/>`, delayed events, OpenID
   tokens and `/openid/userinfo` (below, "MatrixRTC calls");
12. a fetched event kept with the state after it (`/state` answers the
   state before it), and room version 12's creator join by its only
   previous event; a power levels event naming a creator refused, not
   raised;
13. a remote user's copy of keys stale once a room is first shared with
   them (the devices sharing it told) and once none is shared any more;
14. service users and service rooms (`mod_matrix_gw_service`,
   `service_users`), the form's history visibility, `m.room.encrypted`
   in the MUC history, XEP-0410 self-ping (below, "Service users and
   service rooms"), made by hand on 1-13 (the fork's later namespace
   change is not in the series);
15. a new room's first room key, in the `/send` with the room's first
   events, delivered: a received `/invite` shares the room between the
   invitee and the inviter, and the to-device rows a `/send` refused for
   sharing no room are tried again after its PDUs.

The end-to-end part of the series (6, 8, 9, 10, 14, 15) is matrix-e2e/0's, the
gateway as a key store and a queue per device; the translator of
megolm-0 (`mod_matrix_gw_e2e`, `mod_matrix_gw_todevice` since, with
`mod_megolm`) is not in it yet.

The series is the fork's code as of its making, with the fork's version
name (`-tacky`, the build stamp) and its "the fork:" comments taken out
and ejabberd's licence header on the new files; the eunit suites and the
rig are this repository's and not part of it. 6, 8, 9, 10 and 14 speak
`https://ns.another.im/megolm/0`, the another.im client's wire (libtacky's
`docs/protocol/matrix-e2e-0.md`), and 11 `https://ns.another.im/matrix-rtc/0`
(`docs/protocol/matrix-rtc-0.md`), which ProcessOne may not want; 1-5 and 7
stand without it. Patches 5-10 were made from the fork's history (media on
the federation fork, calls, rooms and content on that, the end-to-end
work, then each audit's fixes) and the final code, merged onto 1-4 three ways; where 1-4's
hand-written comments met a later change, the later text was kept. 11 is
the fork's MatrixRTC commit with the same comments taken out, on 1-10,
and 12 its room version 12 fix on 1-11. The user offers it upstream;
nothing here submits it. A later change to the fork is not in the series
until it is made again.

## To-device messages (`mod_matrix_gw_todevice`)

What Matrix sends "to device" is, on the XMPP side, a `<message/>` between
bare JIDs naming the devices inside (megolm-0 §3); the gateway keeps no
queue and knows no device. A local user's `<message
to='u%srv@G'><to-device xmlns='https://ns.another.im/megolm/0' type
txn><device id>JSON</device>…</to-device></message>` (from any of her
resources) is one `m.direct_to_device` EDU through the s2s EDU queue, each
content unchanged, `message_id` the `txn` and a digest of the recipient
(Matrix servers tell to-device messages apart by sender and message id,
and a device writes one `txn` for every user it sends one type to); the
same sender, recipient and `txn` within five minutes is not sent again.
No `type` or `txn`, no `<device/>`, a content that is no JSON object or a
device id empty or over 255 bytes is `bad-request`, over 64 KiB of JSON
`not-acceptable` with `<too-large/>`, a JID of our own domain at `G`
`item-not-found`, a sender of another server `forbidden` (each as a message
error to the sender). An `m.direct_to_device` from a `/send` whose sender is
of the transaction's origin is, for each local user it names, the same
`<to-device type txn='message_id'>` from the sender's JID `u%srv@G` to her
bare JID with `<store xmlns='urn:xmpp:hints'/>`, at most 40000 bytes of
JSON a stanza (more stanzas otherwise): the server delivers it to her
online resources and keeps it in her archive for the others, where a
device finds it at its catch-up. The device ids are Matrix's as given,
`*` included; a row over 64 KiB is dropped, and the same `message_id`
again within five minutes. Only a local user who shares a room or a direct
chat with the sender, or who wrote to the sender in the last day, is
written to (AUDIT2 S6), within the origin's and the gateway's rows and
bytes a minute; a room's first key that comes in the `/send` with the
room's first state is tried again after the PDUs. The process of the
module (one per host, a child of `mod_matrix_gw_sup`) owns the memory of
the `txn`s seen and of who wrote to whom (ets).

The EDU queue (`mod_matrix_gw_s2s`, one per remote server): EDUs go in
transactions of up to 100, each tried five times 30 s apart (a request may
take a minute; a server whose discovery failed is looked up again before
the next try). A transaction out of tries keeps what is not `m.typing` or
`m.receipt` (those are of the moment) in `matrix_edu_retry` (disc, at most
1,000 transactions a server, the oldest dropped with a warning): sent again
under its own transaction id after a minute, then two, four, up to a day,
and at once after any transaction to that server gets through; a new
connection to the server (after an idle stop or a restart) sends what was
held. Room keys (`m.direct_to_device`) so reach a server that was down;
the gateway logs the outage once and the server's return once. In a
`/send` the to-device EDUs are handed on before the PDUs (the key before
the event it opens), typing and receipts after.

## Against a hostile server or user (the audit, 2026-11-02)

- Requests: an origin that is no server name is refused unchecked; an
  unknown origin gets a connection (`mod_matrix_gw_s2s`, its key fetch)
  only within 300 new servers a minute, a connection made for a request
  that did not verify is stopped and that server left alone for a minute;
  every connection unused for an hour with nothing queued stops. A failed
  signature logs the method, path, origin and size, once a minute.
- `/send`: a PDU's content hash is checked (content that does not match is
  kept redacted, the spec's step 3); the end-to-end EDUs (device lists,
  to-device) at most 100 a second from one origin.
- `/v2/invite`: an `m.room.member` invite of a user here, sent by a user of
  the origin, at most 30 a minute from one origin; a direct invite naming
  a room the gateway has (other than that very chat) is refused, and a
  direct chat whose `make_join` fails ends its room process.
- `/user/keys/claim`: 100 keys of our devices a minute per origin
  (`M_LIMIT_EXCEEDED`, 429); a `<keys-claim/>` names at most 100 keys and a
  user claims at most 200 of our devices' keys a minute.
- A Matrix user's megolm/0 node (`<items/>` to `u%srv@matrix.<domain>`):
  at most 60 queries a minute per local user (`resource-constraint`
  beyond); a failed `/user/keys/query` of a user is not tried again for a
  minute, the copy (old, or none) answering meanwhile.
- `/event`, `/backfill`: an event only to a server joined to its room.
- No account enumeration: `/user/devices` and `/user/keys/claim` answer for
  a user of our domain who is not here as for one without devices.
- `<keys-query/>`: device names go only to their own user.
- Remote files (`mod_matrix_gw_media`, `mod_matrix_gw_http:safe_url/1,2`):
  a URL a remote server names (a media `Location`, a redirect, an avatar)
  is fetched only over https from a name whose every address is public
  (RFC 6890; v4-mapped, NAT64 and 6to4 forms of private addresses too),
  connected to by the address checked (no rebinding), or from the store
  (`upload_url`); anything else is refused (`not-allowed`, a warning with
  scheme and host only). At most 4 fetches at once (fewer for a large
  `media_max_bytes`), each with a 300 s deadline; `matrix_media_remote` is
  bounded by `media_max_entries`.
- Rooms: a direct chat only for local users (a remote XMPP user cannot open
  or take over one); member lists, the owner form and the room vCard only
  for members (admin lists for moderators); no event over the spec's 64 KiB
  (`<too-large/>`); a redaction of an event the gateway does not know
  (nor `matrix_sent`: a local user's) is forwarded as its `<event/>`
  without a XEP-0424 retraction, and only when the redactor's power reaches
  the room's `redact` level (the half of the rule that needs no target),
  else dropped with an INFO line (AUDIT2-L L4); the room avatar read back
  at most 1 MiB over verified TLS.
- Queues: an item a device refuses three times is dropped with a warning.
- mod_apush: an `m.call.invite` rings only when it comes from the Matrix
  gateway's host and not in a groupchat.
- The second audit (AUDIT2, security):
  - Connections: `mod_matrix_gw_s2s:get_connection/2` is the one gate,
    whoever asks (a PDU's sender, an alias's server, a local query): a
    server name, not refused a minute ago, within 1,200 new connections a
    minute and 10,000 live ones (`{error, refused}` beyond, logged once a
    minute). A `/send` PDU whose sender is neither of the origin nor of a
    server joined to the room (nor the sender's own join or knock) is
    refused before any key is fetched; a stanza of another XMPP server to
    `#alias%<server>@…` reads the alias cache only.
  - Answers: every federation answer is read through
    `mod_matrix_gw_http:request/5`, streamed and bounded: 64 MiB
    `send_join`/`state`, 16 MiB `get_missing_events`/`backfill`/`state_ids`,
    4 MiB `/user/…`, 1 MiB the rest (keys, profiles, events, directory,
    invites, transactions), 64 KiB `.well-known`; the timeout is the whole
    answer's. (A non-2xx answer with neither a length nor chunks, ended by
    the connection's close, is read whole by httpc until that timeout.)
  - PDUs: every field of the type the spec gives it (at most 20 prev and
    10 auth event ids, content an object, `state_key` a string) before a
    room process sees it; a remote event, whatever brought it (`/send`, a
    gap's missing events, a `/state` filler), passes the auth rules
    against the state before it and is soft-failed against the current
    state; a missing event of another room is dropped; the history a join
    backfills shows only senders with a membership that is not a ban.
  - `/v2/invite` names the room by the signed event's id (through the
    origin); the `invite_room_state` alias and name are only the invite's
    reason.
  - The legacy `/_matrix/media/v3/download` reads a file only in one of
    the fetches' slots (503 `M_LIMIT_EXCEEDED` after 10 s) and only up to
    8 MiB (502 `M_TOO_LARGE`; `allow_redirect=true` still gets the store's
    URL).
  - Inbound `m.direct_to_device`: a row per targeted device (`*` counted
    per device), at most 64 KiB a row, within 1,000 rows and 1 MiB a minute
    from one origin and 20,000 rows and 16 MiB a minute in all (the EDU
    dropped whole beyond, logged once a minute). The rule for who gets a
    row: a local user who shares a room (joined or invited) or a direct
    chat with the sender, or one of whose devices sent the sender a
    to-device message in the last 24 hours (a verification or key request
    across no shared room); anyone else's rows are not made. A received
    `/invite` makes the invitee and the inviter share the room at once,
    and a `/send`'s rows refused for sharing no room are tried once more
    after the transaction's PDUs (its to-device EDUs go first, so a new
    room's first key, sent with the room's first events, found nobody
    sharing it yet: the first message stayed unreadable).
  - Beside the per-origin windows, global ones: invites 30 a minute per
    local user and 300 in all, end-to-end EDUs 1,000 a second in all,
    claims 100 a minute per local device and 1,000 in all.
- The second audit's Lows (AUDIT2 S10-S17): the rate table, when full,
  drops the windows and negative entries that are over, then the tenth
  that ends first, never every window at once; a `/key/v2` answer is taken
  only when every key in its `verify_keys` signed it, and a notary's only
  with the notary's own signature too; typing and receipts only from a
  user joined to the room; a direct chat joined from an invite becomes the
  user's chat with its sender once the join is stored (a failed join
  leaves the one she had); at most 20 active devices per account (a new
  one past it retires the oldest unbound device, else the oldest whose
  resource is offline, told as deleted); a failure logs its class and its
  reason's name with ids only at INFO, the stack (arities, no arguments)
  at DEBUG; a `/send_join` or `/send_leave` event whose sender, state_key,
  `origin_server_ts`, depth or event lists are of the wrong type answers
  400 `M_BAD_JSON`.
- The limits are `mod_matrix_gw_s2s:rate/4` (fixed windows in an ets table
  of the module's process) and constants of the media module, not
  options.

## Not done here

- Content (`mod_matrix_gw_content`): a room's history on join (the backlog)
  carries the text alone, no reply or mention elements; a redacted vote
  takes back one of the voter's answers, not all; a poll's end from Matrix
  counts the votes the room saw (a vote before the gateway joined is the
  creator's to count); XEP-0153 rides on unavailable presence only, and a
  Matrix user's avatar is read from the vCard (no XEP-0084 node is served
  for `u%srv@…`); a local user's avatar is her vCard photo (mod_avatar
  mirrors a XEP-0084 one there), not read from PEP itself.
- `m.presence` is ignored both ways; a read receipt in a room is not
  shown on XMPP (MUC has no read markers of others).
- The gateway publishes the aliases of the rooms made here only, serves
  no `/publicRooms`, `/hierarchy`, `/event_auth`, `/timestamp_to_event`,
  `/openid` (but `/openid/userinfo`), `/v1/send_join`, `/v1/invite`, knocks.
- Upstream's remaining TODOs: `send_join` answers of a multi-user room are
  not signature-checked, `join_authorised_via_users_server` is not
  verified, `/event` scans every room, `get_missing_events` stops at 20.
- MatrixRTC (above), for 1.3.x: sending sticky events (MSC4354's carry
  through signing, the push of our unexpired ones to a joining server, the
  in-room map; `<send sticky_ms/>` answers `feature-not-implemented`, a
  received one is read and forwarded with its `sticky_ms`), MSC4195's
  `get_token` over federation (`<livekit-token/>` answers
  `feature-not-implemented`), the push of a ring (mod_apush maps no
  notification yet); the rig has no LiveKit or lk-jwt-service (lane R).
- The rig has no second homeserver (continuwuity) and no second XMPP
  domain (A2 and A8 are proven in eunit only).
- Left from the second audit (2026-11-02, AUDIT2-S/L): S7's windows are
  fixed ones (a burst at a window's edge gets twice the rate; global caps
  beside them, no sliding windows or token buckets); S4's residual, a
  non-2xx answer with neither a length nor chunks is read whole by httpc
  until the request's timeout; S4 and S12 have no rig check (a hostile
  HTTPS federation server, a non-member's typing: Synapse sends neither;
  both proven in eunit); S3, `/state` outliers keep the spec's own
  auth-events check only (they never become extremities or reach XMPP);
  L9, `/send` answers success for a PDU the room refused to store; L7,
  only the half a failed join's own row covers (the write-after-join is
  S14); L5, a direct chat turned into a room is untested on the device. A reaction from
  before a restart is not taken back by an XMPP reaction set without it
  (the reactions the room keeps are its memory's). A room's history after
  a restart is fetched again at the first join (L12), text only as always.
- Left from the audit (2026-11-02, AUDIT-A/B, Low or needing a design):
  A20, an `m.call.invite` inside an encrypted direct chat is
  `m.room.encrypted` to the gateway and pushes as a message, not a call
  (needs a hint from the gateway or the device); A8, a room's disco#info
  still gives its occupant count to anyone (public-room behaviour of
  XEP-0045); A7, a remote file is held in memory while it crosses (bounded
  by the fetch slots, not streamed into the PUT); A17, local queries may
  contact any server (connections idle-stop after an hour, no allow-list;
  since the second audit within the connection gate's budget);
  A21, one Matrix vhost per node (`ejabberd_config:get_myname/0` throughout);
  A22, a retired device id bound again starts over (M1's ruling; the device
  blocks a changed Ed25519 key); A23, after a cross-signing upload the
  remote side resyncs once (no persisted last stream sent); A15, a
  `<not-mine/>` item stays queued until its device is forgotten; B22, a
  call invite's lifetime is not judged on the device (the gateway's delay
  marks old ones); B23, a `<sent/>` lost to a disconnect is not resent
  (the device asks `<event-id/>`). B18's device half is done since the
  second audit: `<room-info/>` carries `redact` and each `<member power/>`,
  and libtacky applies a redaction only from the row's sender or a member
  with the power.

## MatrixRTC calls

MatrixRTC (MSC4143, Element Call and Element X, DMs included) puts a call's
media through a LiveKit SFU and its membership into the room
(`src/mod_matrix_gw_rtc.erl`; libtacky's `docs/protocol/matrix-rtc-0.md`
is the wire, `https://ns.another.im/matrix-rtc/0`). The gateway moves membership
events, delayed events, OpenID tokens and the media keys' Olm ciphertext
(to-device, unchanged); it never holds a media key and never sees a frame.

- **The types**: `org.matrix.msc3401.call.member` (state, generation A,
  key `_<mxid>_<device>`), `org.matrix.msc4143.rtc.member` / `m.rtc.member`
  (sticky, generation B; read), the slot types (state, `<app>#<slot>`),
  `org.matrix.msc4075.rtc.notification`, `m.rtc.notification`,
  `org.matrix.msc4075.call.notify`, `m.call.notify` (the ring) and
  `org.matrix.msc4310.rtc.decline`. `m.call.notify` goes this way only
  now (the legacy `m.call.*` mapping had it before).
- **Matrix to XMPP**: each RTC event a direct chat or a room takes (a
  remote one or a local device's own, echoed) reaches every resource of
  the local members whose XEP-0115 caps carry `https://ns.another.im/matrix-rtc/0`, as
  `<message type='chat|groupchat' from='<chat JID>'>` with `<state type id
  room sender ts state_key? sticky_ms?>JSON</state>`, `<x
  xmlns='p1:matrix'/>`, `<no-store/>` and `<no-copy/>` (each resource is
  sent its own; carbons would reach the ones without the feature). The
  caps are the ones the resource's last presence carried (mod_caps
  resolves them). A generation A member whose state key is not its
  sender's, a generation B one whose `member.user_id` is not the sender or
  whose `sticky_key` is not its member id, and anything past 600 a minute
  from one server are stored and not forwarded.
- **XMPP to Matrix**: `<send/>` to the chat JID: a state event with the
  device's `state_key` (checked: its own device's key), a ring or a
  decline, or a delayed one (`delay_ms`); `<room-state/>` the current
  events of the asked types (the unexpired sticky ones too); `<delayed/>`,
  `<transports/>`, `<openid/>` to the gateway. A direct chat that does not
  exist yet is made by the first `<send/>`; its `<room-state/>` is empty.
  The RTC types are sent in the clear in an encrypted room, as Element
  does. Rooms the gateway makes give level 0 to the member and ring types
  and 50 to the slots.
- **Delayed events** (MSC4140, our users have no client API): kept on
  disc with the resource that made them, a timer each; `restart`, `send`,
  `cancel`, the list. A row fires through the room with the room's auth
  of that moment, whether or not its resource is still online: the dead
  man's switch that leaves a call for a device that vanished. Rows go
  with a leave of their room and with the account; a restart arms them
  again.
- **OpenID**: `<openid/>` mints an hour's token for `@user:<domain>`;
  `GET /_matrix/federation/v1/openid/userinfo` (unauthenticated, as the
  spec has it; 60 a minute per address) answers `{"sub": …}` to the
  lk-jwt-service that asks. An SFU's operator lists the domain for publish
  rights (`LIVEKIT_FULL_ACCESS_HOMESERVERS`) as for any homeserver.
- **Limits**: 60 sends, 120 delayed actions, 10 tokens a minute per user,
  `rtc_max_delayed_per_user` rows, `rtc_max_delay_ms`, 16 KiB of content;
  `resource-constraint` with `<limit name/>`.
- **Audit**: each send, forward, forgery, delayed fire, token and userinfo
  hit is counted (`ejabberdctl matrix_gw_rtc_status <host>`) and logged at
  info (forgeries and refusals once a minute per source).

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
  with `<event xmlns='https://ns.another.im/megolm/0' type='m.call.invite' id='$event'
  room='!room:example.org' sender='@bob:example.org' ts='…'>` holding the
  event's content as JSON, and upstream's `<x xmlns='p1:matrix' room_id='…'/>`.
  Her own events are not echoed back; events in multi-user rooms are not
  forwarded (1:1 calls only).
- **XMPP to Matrix**: a `<message>` from a local user to `u%srv@<gateway>`
  carrying such an `<event/>` adds the event `{type, content, sender}` to
  the direct room with that user, creating the room first exactly as a
  first text message does: a call event is a room event like any other
  (below, "End-to-end room events"), answered `<sent/>`. A state type is
  refused with `not-acceptable`, content that is not a JSON object with
  `bad-request`; a sender of another server is ignored.
- **Discovery**: the gateway's disco#info and that of each Matrix user's
  JID carry `https://ns.another.im/megolm/0#calls`; a client offers calls in a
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

## End-to-end keys

`src/mod_matrix_gw_e2e.erl` translates; it holds no key and no device
(libtacky's `docs/protocol/megolm-0.md` §10). A local account `L@D` is the
Matrix user `@enc(L):D` (megolm-0 §1.1: the local part's bytes but
`a-z 0-9 . _ - / +` written `=xx`; the server name is the XMPP domain, so
the gateway warns at start when `matrix_domain` is another), the id its
devices sign their keys under before any gateway exists. Its devices are
the items of its PEP node `https://ns.another.im/megolm/0` and their
one-time keys its pool `…megolm/0#otk`, both read through `mod_megolm`
(`ejabberd/modules/mod_megolm`, in the server: `mod_pubsub`'s own
functions, no XEP-0356 grant; the gateway reads those two nodes of local
accounts and nothing else, and retracts only the one pool item a claim
hands out).

- **The federation**: `GET /user/devices/{userId}` and `POST
  /user/keys/query` answer each device's `<keys/>` object as published
  (its `unsigned`, the device's name, left out, as Synapse's default; the
  signed fields as they are: what the device signed over canonical JSON
  is what the other server verifies), the master and self-signing keys of
  the `cross-signing` item (never the user-signing key). `POST
  /user/keys/claim` is `mod_megolm`'s claim, the one an XMPP peer's
  `<claim/>` to the account takes: one pool item, retracted, else the
  fallback key, one claim at a time per account, within the origin's
  budget. A change of the node (`mod_megolm`'s hook `megolm_node_changed`)
  goes to every server the user shares a room or a direct chat with: a
  device's item published is `m.device_list_update` with its keys, one
  retracted the same with `deleted: true`, the cross-signing item
  `m.signing_key_update`; `stream_id` is a counter per user (`prev_id` the
  last one), the gateway's one note of a user besides her rooms.
- **A Matrix user `u%srv@G`** to the local users: her node's items (an iq
  `<pubsub><items node='https://ns.another.im/megolm/0'/></pubsub>` to her
  JID) are her server's `/user/keys/query` as §2's items (a device's
  `<keys/>`, the `cross-signing` item; no fallback key, no `<omemo/>`),
  from a copy fresh for an hour or until her server says it changed or she
  comes to share a room with a local user for the first time (her server
  tells device changes only to the servers already sharing a room) or
  shares one no longer; `<claim/>` to her JID is her server's
  `/user/keys/claim`, answered as §4.1's; when her devices change (an
  `m.device_list_update` or `m.signing_key_update` from her server, or the
  first room shared) the local users sharing a room with her get her node's
  event, a headline `<event xmlns='http://jabber.org/protocol/pubsub#event'>`
  from her JID with every item and a `<retract/>` for each device gone
  (at most ten a minute for one user).
- **Tables** (mnesia `disc_copies`): `matrix_user_stream`,
  `matrix_remote_user` (remote users' keys, at most 10,000, the least
  recently served dropped), `matrix_room_share` (who is in which room, fed
  by `membership/4`, which the rooms call on every `m.room.member` change).
  `matrix_device`, `matrix_otk`, `matrix_xsign` (and the queue's
  `matrix_todevice`, `matrix_todevice_seq`) are matrix-e2e/0's and no
  longer made nor read; a node upgraded from it keeps them on disk until
  they are deleted (`ejabberdctl debug`, `mnesia:delete_table/1`).
- **Discovery**: the gateway advertises `https://ns.another.im/megolm/0`,
  its users' JIDs that and `…megolm/0#claim` (rooms are the rooms' part);
  the server and every account's bare JID advertise `…megolm/0#claim`
  (`mod_megolm`).
- Nothing is logged of key material: device ids, user ids, counts.
- **The rig**: `tests/matrix/e2ekeys.sh` (`MATRIX_ONLY=e2e-keys`): ann's
  devices (`xmppkeys.py`, keys made with vodozemac, published in her PEP
  with §1.2's device ids) are fetched and claimed by Synapse for kay
  (`mxkeys.py`, its client API), her second device and her retracted one
  followed by `m.device_list_update`, her master key by
  `m.signing_key_update`; ann reads kay's node at the gateway, claims one
  of his keys over federation and one of her own device's through her
  server.
## End-to-end room events

The gateway half of `https://ns.another.im/megolm/0`'s room events
(`matrix-e2ee-design.md` §2.4, §2.5; the device's side is libtacky's
`docs/protocol/matrix-e2e-0.md`), in `src/mod_matrix_gw_event.erl` with
one hook each in the room module's `route/1`, `notify_event/2`,
`store_event/2` and `track_event/2`. The gateway reads no ciphertext and
holds no key.

- **XMPP to Matrix**: a local user's `<message>` with `<event
  xmlns='https://ns.another.im/megolm/0' type='T'>JSON</event>` to `u%srv@G`
  (chat) or a room JID (groupchat) is the room event `T` with that content,
  for every message type (`m.room.encrypted`, `m.call.*`, `m.reaction`,
  `m.key.verification.*`, an `m.room.message` with an EncryptedFile); a
  state type (`m.room.*` other than message and encrypted) is
  `not-acceptable`. The sender's full JID gets `<sent xmlns='https://ns.another.im/megolm/0'
  id='XMPP-ID' event='$id' room='!r:srv'/>` from `G` once it is stored,
  or the error (`forbidden` when the room's auth rules refuse it). A
  direct chat that does not exist is made first (encrypted when the event
  is `m.room.encrypted` and `matrix_encrypt_dms` is on).
- **Encrypted rooms**: in a room whose state has `m.room.encryption`, a
  body, a file, a correction or a reaction, and an `<event/>` of another
  type than `m.room.encrypted`, come back `not-acceptable` with
  `<not-encrypted xmlns='https://ns.another.im/megolm/0'/>`; typing and receipts
  still cross.
- **Matrix to XMPP**, the forwarded set, each as `<event type id room
  sender ts>JSON</event>` beside upstream's `<x xmlns='p1:matrix'/>`:
  `m.room.encrypted` (with XEP-0380 EME and the body "Encrypted message
  (Matrix)"), `m.room.redaction` (`redacts` attribute; beside it XEP-0424's
  `<retract/>` with the XEP-0428 fallback and the body "Message retracted"
  for clients that read no `<event/>`, XEP-0425's `<moderated/>` when the
  redactor is not the sender; none when the target is a reaction, whose new
  set the reactions' mapping sends), `m.room.encryption`, `m.room.member`
  in direct chats (its `state_key` also put into the JSON, where the device
  reads it), `m.room.message` of msgtype `m.key.verification.request` and
  `m.key.verification.*`. A plain text or correction keeps its body and
  gains an empty `<event type='m.room.message' id room sender ts/>`, so a
  redaction or an edit can name it. In a direct chat the user's own events
  are not echoed (carbons serve her other devices); a room's come back as
  the MUC echo, with her XMPP id. Unknown types are dropped (debug).
- **Redactions never delete on the XMPP side**: a redaction that applies
  (the redactor's power reaches `redact`, or it comes from the target
  sender's server) prunes the gateway's own copy of the target (the
  spec's redaction algorithm, in memory and in the store) and takes it out
  of the MUC history; clients keep what they have.
- **Room iqs** to `u%srv@G` or the room JID, from a local member:
  `<room-info/>` (get: `id version encryption? rotation_period_ms
  rotation_period_msgs direct power redact`, a `<member id membership
  power/>` each, `redact` and the members' levels for the device to judge
  a forwarded redaction by, AUDIT2 L4/B18;
  `item-not-found` for a chat not made or a room she is not in),
  `<encryption algorithm='m.megolm.v1.aes-sha2'/>` (set: makes a direct
  chat encrypted from its start, or adds the state event; `forbidden` by
  power, `not-acceptable` for another algorithm; answers `<room-info/>`),
  `<redact event reason?/>` (set: her own event or redact power, else
  `forbidden`; an event the room no longer holds is hers by `matrix_sent`,
  or anyone's for one with the redact power (the auth rules need no
  target), else `item-not-found`; answers `<sent event/>`).
- **`<event-id id='XMPP-ID'/>`** (get, to `G`): `<event-id event room/>`
  from `matrix_sent` {{user, xmpp_id}, event_id, room} (mnesia
  `disc_copies`, with `matrix_sent_log` and `matrix_sent_seq` for the
  bound), written for every event a local user sends with an XMPP id, at
  most 10,000 per user, the oldest dropped.
- **Discovery**: room JIDs carry `https://ns.another.im/megolm/0` in disco#info
  (identity `conference/text`); a Matrix user's JID `u%srv@G` answers the
  identity `gateway/matrix`, without the MUC feature.
- **The rig**: `tests/matrix/e2erooms.sh` (`MATRIX_ONLY=e2e`): gwen on
  Synapse with matrix-nio's encryption on (`mxe2e.py`) makes an encrypted
  direct chat with ann and an encrypted room `#enc:synapse.test`; ann
  (`xmppe2e.py`) gets her Megolm events with EME, sends Megolm-shaped JSON
  that Synapse stores as `m.room.encrypted` from ann, reads `<room-info/>`,
  gets gwen's redaction with its retraction, redacts her own (Synapse
  serves it pruned), is refused `<not-encrypted/>` for a plain body, and
  makes a second direct chat encrypted with `<encryption/>`.
## Rooms

A Matrix room is a MUC room at `!<hex>%<server>@matrix.<domain>` or
`#<alias>%<server>@matrix.<domain>` (`src/mod_matrix_gw_muc.erl` maps,
`src/mod_matrix_gw_room.erl` holds the room's state), XEP-0045 both ways,
no MIX, no MUC-Sub:

- **Room versions.** The gateway joins rooms of versions 4 to 12 (12,
  Synapse's default: the room id the create event's hash, no create event
  in `auth_events`, the creators above every level, never in the power
  levels' `users`); the rooms it makes itself are of version 10 and the
  direct chats of 9. A missing event whose prev event it has without its
  state (from send_join) gets that state by `/state`, which is the state
  before the prev event: kept with the prev event itself in it, the state
  after it, as every event's.

- **A direct chat that gains a third member is a room.** When someone
  invites a third user into a direct chat and she joins, the gateway turns
  it into a multi-user room: its `matrix_direct` row goes (the local
  user's next message to the peer makes a new direct chat), she stays a
  member (no leave timer until she has joined it on the XMPP side and left
  it), and she gets a XEP-0045 mediated invite to the room's JID from the
  peer, "<third> joined your chat with <peer>; it goes on as this room".
  From then on the room's messages are groupchat of that JID.

- **Occupants.** Every `m.room.member` change is the occupants' presence:
  a join, a leave, a kick (unavailable, status 307, the actor and the
  reason), a ban (301, affiliation outcast), a display name change (the
  presence again with XEP-0172 `<nick/>`). The nick stays `user:server`
  (upstream's, stable; a join under another nick gets status 210 in its
  own presence); every presence and groupchat message carries the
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
  an outcast = unban (of an invitee: the invite withdrawn, whatever her
  level), affiliation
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
  `/backfill` pages, each with its event id as stanza-id. The room's
  `m.room.encrypted` events are history too, each as the same `<event/>`
  stanza the live path sends (with a XEP-0203 delay), so a device that
  joins again gets the ciphertext it missed.
- **Configuration form.** Besides the name and the description, the form
  has `{https://ns.another.im/megolm/0}history_visibility`
  (list-single: `joined`, `invited`, `shared`), the room's
  `m.room.history_visibility`; another value is `not-acceptable`.
- **Self-ping** (XEP-0410). An iq get with `<ping xmlns='urn:xmpp:ping'/>`
  to an occupant JID of the room is answered by the room: a result while
  the sender's own resource is joined, `not-acceptable` when it is not
  (after a restart of the gateway, a resource has to join again).

The rig's block `rooms` (`tests/matrix/rooms.sh`, `MATRIX_ONLY=rooms`) runs
each of these against Synapse; `test/mod_matrix_gw_muc_tests.erl` the
mapping and a whole room made from XMPP on a running gateway.

## Service users and service rooms

A Megolm channel of a MUX room is a Matrix room hosted here and owned by
the MUX component: MUX needs to be a Matrix user of its own, and rooms
that do not follow their members' phones.

- **A service user** is an XMPP service named in `service_users`
  (`src/mod_matrix_gw_service.erl`): every JID of its `host`, any local
  part and resource, is the Matrix user `@user:<matrix_domain>`, display
  name `name` (`query/profile`, its member events). It has no devices, so
  it never gets a room key. It joins a room by presence from a full JID of
  its own (MUX: the channel's JID with resource `mux`) and gets the room's
  stanzas there, like any occupant resource; its admin and owner requests,
  invites, `<encryption/>` and `<room-info/>` are a local member's. What the
  gateway would send it as a user (a direct chat, an invite from Matrix)
  goes to the bare host, which may drop it; another server cannot invite
  it. Its unavailable presence is its Matrix leave, at once (a component
  has no session to lose); what ejabberd bounces while its stream is down (an error presence, message or iq from its JID) is no leave. A local account with the same local part
  (`mux@<domain>`) is refused (`forbidden`) whatever it sends the gateway.
- **A service room** is a room whose creator is a service user (MUX makes
  one by joining `#<name>%<domain>@matrix.<domain>`). In it a local
  member's Matrix membership does not follow her XMPP sessions: her
  unavailable presence, her session's end and a restart are no leave and
  start no timer; she leaves by a kick or ban (or her own leave from
  Matrix), and comes back by presence with no new event. The service user
  never times out either.
- **After a restart** the members of a service room are all still members
  and the room is kept with none of them online; the service user is no
  occupant until it sends its join presence again, which its self-ping
  (XEP-0410, above) tells it: `not-acceptable`. That join is no new event,
  and its `<history since/>` brings what it missed, the `m.room.encrypted`
  events among them, from the room's memory of its last 100 messages.
  That memory is not kept across a restart: the first join after it
  backfills the room's last 100 messages from a server in the room, and
  everything that arrived since is added. So what a restart loses is what
  only our server had: in a room with no remote member, the messages sent
  before the restart.

The rig's block `service` (`tests/matrix/service.sh`, `MATRIX_ONLY=service`)
runs this with a stand-in component (`tests/matrix/svc.py`) and an
end-to-end Synapse user; `test/mod_matrix_gw_service_tests.erl` the
mapping and a service room on a running gateway.

## Namespaces

The namespaces of ours named here are `https://ns.another.im/...`
(libtacky 1.3 on). Their first names, `urn:tacky:...` (libtacky 1.2.x: the
0.8 apps, the Swift app), are deprecated, accepted beside the new names
for clients that have not moved, and removed in a coming release; until
then they are read, advertised and answered in, as the repository's README
says ("Namespaces").
