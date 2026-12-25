# Whose code this is, and what we change

The servers are other people's work. We take a fixed version of each, apply a
few patches, add modules of our own and build an image. This page says where
each piece comes from and lists every change.

## Where the code comes from

What a server's image takes is in one file for each, `<server>/upstream.txt`: a line
for each piece, with its version, the SHA-256 of the file or of the image's digest,
the licence and the address. The build fetches by that file and stops when the sum
is another. The tables here are made from it and show twelve digits of the sum.

**ejabberd** (`SERVER=ejabberd`, the default), from [ProcessOne](https://github.com/processone/ejabberd)

<!-- made pins ejabberd/upstream.txt -->
| what | version | sum | licence | from |
|---|---|---|---|---|
| `ejabberd` | `26.12` | `sha256:9944fa2dcecb` | GPL-2.0-or-later | `https://github.com/processone/ejabberd/archive/refs/tags/26.12.tar.gz` |
| `image/erlang` | `OTP-28` | `sha256:c4bccaf81286` | Apache-2.0 | `docker.io/library/erlang` |
| `image/debian` | `trixie` | `sha256:7792b1f7702a` | various | `docker.io/library/debian` |
<!-- end -->

The libraries ejabberd is built from are the ones its own `rebar.lock` names;
that file is in the source archive, and `rebar3` checks them.

**Prosody** (`SERVER=prosody`), its own Debian package from [prosody.im](https://prosody.im), and
files of the [community modules](https://modules.prosody.im)

<!-- made pins prosody/upstream.txt -->
| what | version | sum | licence | from |
|---|---|---|---|---|
| `prosody/amd64` | `13.0.9-1~trixie2` | `sha256:d02e6ddc40c3` | MIT | `https://packages.prosody.im/debian/pool/main/p/prosody/prosody_13.0.9-1~trixie2_amd64.deb` |
| `prosody/arm64` | `13.0.9-1~trixie2` | `sha256:7d26d9fdb304` | MIT | `https://packages.prosody.im/debian/pool/main/p/prosody/prosody_13.0.9-1~trixie2_arm64.deb` |
| `prosody-modules/mod_sasl2/mod_sasl2.lua` | `ab902813457ccbe7b691f156cb0b7b509dcff8ef` | `sha256:aab7c412d0d7` | MIT | `https://hg.prosody.im/prosody-modules/raw-file/ab902813457ccbe7b691f156cb0b7b509dcff8ef/mod_sasl2/mod_sasl2.lua` |
| `prosody-modules/mod_sasl2_bind2/mod_sasl2_bind2.lua` | `ab902813457ccbe7b691f156cb0b7b509dcff8ef` | `sha256:c111a83c79d7` | MIT | `https://hg.prosody.im/prosody-modules/raw-file/ab902813457ccbe7b691f156cb0b7b509dcff8ef/mod_sasl2_bind2/mod_sasl2_bind2.lua` |
| `prosody-modules/mod_sasl2_sm/mod_sasl2_sm.lua` | `ab902813457ccbe7b691f156cb0b7b509dcff8ef` | `sha256:5b0b96fc765a` | MIT | `https://hg.prosody.im/prosody-modules/raw-file/ab902813457ccbe7b691f156cb0b7b509dcff8ef/mod_sasl2_sm/mod_sasl2_sm.lua` |
| `prosody-modules/mod_sasl2_fast/mod_sasl2_fast.lua` | `ab902813457ccbe7b691f156cb0b7b509dcff8ef` | `sha256:1c21d97918b0` | MIT | `https://hg.prosody.im/prosody-modules/raw-file/ab902813457ccbe7b691f156cb0b7b509dcff8ef/mod_sasl2_fast/mod_sasl2_fast.lua` |
| `prosody-modules/mod_client_management/mod_client_management.lua` | `ab902813457ccbe7b691f156cb0b7b509dcff8ef` | `sha256:ef3b8bd63d12` | MIT | `https://hg.prosody.im/prosody-modules/raw-file/ab902813457ccbe7b691f156cb0b7b509dcff8ef/mod_client_management/mod_client_management.lua` |
| `prosody-modules/mod_muc_moderation/mod_muc_moderation.lua` | `ab902813457ccbe7b691f156cb0b7b509dcff8ef` | `sha256:26da8e40c7c1` | MIT | `https://hg.prosody.im/prosody-modules/raw-file/ab902813457ccbe7b691f156cb0b7b509dcff8ef/mod_muc_moderation/mod_muc_moderation.lua` |
| `prosody-modules/mod_privilege/mod_privilege.lua` | `ab902813457ccbe7b691f156cb0b7b509dcff8ef` | `sha256:1ec96fa10c48` | MIT | `https://hg.prosody.im/prosody-modules/raw-file/ab902813457ccbe7b691f156cb0b7b509dcff8ef/mod_privilege/mod_privilege.lua` |
| `prosody-modules/mod_block_registrations/mod_block_registrations.lua` | `ab902813457ccbe7b691f156cb0b7b509dcff8ef` | `sha256:a4fe83ced7df` | MIT | `https://hg.prosody.im/prosody-modules/raw-file/ab902813457ccbe7b691f156cb0b7b509dcff8ef/mod_block_registrations/mod_block_registrations.lua` |
| `image/debian` | `trixie` | `sha256:7792b1f7702a` | various | `docker.io/library/debian` |
<!-- end -->

**Openfire** (`SERVER=openfire`), from [Ignite Realtime](https://github.com/igniterealtime): a commit
of `main` (5.2.0 to be), since the newest release, 5.1.2, lacks the newer sign-in
methods, and four of their own plugins. Three have patches and are built from
their source; their `.jar` as released is for an image without patches alone
(`PATCHES=0`). Maven builds, and is not in our image.

<!-- made pins openfire/upstream.txt -->
| what | version | sum | licence | from |
|---|---|---|---|---|
| `openfire` | `0493fa90039e18242ed40f4f054ffcfde05106f1` | `sha256:974408eb7421` | Apache-2.0 | `https://codeload.github.com/igniterealtime/Openfire/tar.gz/0493fa90039e18242ed40f4f054ffcfde05106f1` |
| `monitoring` | `2.8.1` | `sha256:69d9bdec090d` | Apache-2.0 | `https://github.com/igniterealtime/openfire-monitoring-plugin/archive/refs/tags/v2.8.1.tar.gz` |
| `httpfileupload` | `1.5.1` | `sha256:0bb197fd778a` | Apache-2.0 | `https://github.com/igniterealtime/openfire-httpFileUpload-plugin/archive/refs/tags/v1.5.1.tar.gz` |
| `externalservicediscovery` | `1.0.4` | `sha256:869e8c60e970` | Apache-2.0 | `https://github.com/igniterealtime/openfire-externalservicediscovery-plugin/archive/refs/tags/v1.0.4.tar.gz` |
| `monitoring.jar` | `2.8.1` | `sha256:4f10f887596d` | Apache-2.0 | `https://github.com/igniterealtime/openfire-monitoring-plugin/releases/download/v2.8.1/monitoring.jar` |
| `httpfileupload.jar` | `1.5.1` | `sha256:e79c1a7e27aa` | Apache-2.0 | `https://github.com/igniterealtime/openfire-httpFileUpload-plugin/releases/download/v1.5.1/httpfileupload.jar` |
| `externalservicediscovery.jar` | `1.0.4` | `sha256:ad6a969bc615` | Apache-2.0 | `https://github.com/igniterealtime/openfire-externalservicediscovery-plugin/releases/download/v1.0.4/externalservicediscovery.jar` |
| `restAPI.jar` | `1.12.0` | `sha256:a1cd5b71437e` | Apache-2.0 | `https://github.com/igniterealtime/openfire-restAPI-plugin/releases/download/v1.12.0/restAPI.jar` |
| `image/maven` | `3.9.16` | `sha256:80034909d9a9` | Apache-2.0 | `docker.io/library/maven` |
| `image/eclipse-temurin` | `21-jre` | `sha256:29a28010cbba` | GPL-2.0-with-classpath-exception | `docker.io/library/eclipse-temurin` |
<!-- end -->

**Beside the server**

| what | from | pin | licence | where the pin is |
|---|---|---|---|---|
| [PostgreSQL](https://hub.docker.com/_/postgres) 17.12, unchanged | `docker.io/library/postgres` | `sha256:97fb53376be3` | PostgreSQL License | [Makefile](../Makefile) `POSTGRES_IMAGE` |
| [ntfy](https://github.com/binwiederhier/ntfy) 2.39.0, the UnifiedPush server of `NTFY=1`, unchanged | `docker.io/binwiederhier/ntfy` | `sha256:0d9454429e6a` | Apache-2.0 or GPL-2.0 | [components/ntfy/component](../components/ntfy/component) `image_default` |
| [eturnal](https://github.com/processone/eturnal) 1.12.3, the TURN server with Prosody and Openfire, unchanged (ejabberd has its own) | `ghcr.io/processone/eturnal` | `sha256:88258657ba5e` | Apache-2.0 | [Makefile](../Makefile) `TURN_IMAGE` |
| [fpush](https://github.com/monal-im/fpush), Monal's push service, for `PUSH_SERVICE=fpush` alone: built from its source, unchanged, by `make fpush-image`; the crates it uses are its own `Cargo.lock`'s | `https://github.com/monal-im/fpush` | `9c69814d60d22eb4c7fe6ce97f409b40ae1e61fc` | MIT | [components/fpush/Dockerfile](../components/fpush/Dockerfile) `FPUSH_COMMIT` |
| [Rust](https://hub.docker.com/_/rust) image, which builds it and is not in it | `docker.io/library/rust` | `sha256:618466f4caae` | MIT or Apache-2.0 | [components/fpush/Dockerfile](../components/fpush/Dockerfile) `rust@` |
| [Debian](https://hub.docker.com/_/debian) image, trixie, under fpush | `docker.io/library/debian` | `sha256:110eb7328fd5` | each package its own | [components/fpush/Dockerfile](../components/fpush/Dockerfile) `debian@` |
| [a2](https://crates.io/crates/a2) 0.10.0, only in the build of fpush for our test, which is never published | `https://static.crates.io/crates/a2/a2-0.10.0.crate` | `sha256:f279fc8b1f1a` | MIT | [components/fpush/Dockerfile](../components/fpush/Dockerfile) `a2.crate` |

**Our own images.** Each is built in its own repository, from its own source.
The versions are tags in the file named.

| image | repository | licence | where the tag is |
|---|---|---|---|
| apushd, push | [apushd](https://dev.another.im/another-im/apushd) | MIT | [Makefile](../Makefile) `APUSHD_IMAGE` |
| MUX, group rooms | [mux](https://dev.another.im/another-im/mux) | GPL-3.0 | [components/mux/component](../components/mux/component) `image_default` |
| tackygram, the Telegram gateway | [tackygram](https://dev.another.im/another-im/tackygram) | GPL-3.0 | [components/tackygram/component](../components/tackygram/component) `image_default` |
| the web client | [anotherim-js](https://dev.another.im/another-im/anotherim-js) | MPL-2.0 | [components/web/component](../components/web/component) `image_default` |

**Not pinned**: what `apt` installs in a build comes from Debian (for Openfire
from Ubuntu) as it is on that day. That includes
[lego](https://github.com/go-acme/lego) (MIT), which gets the certificates for
Prosody and Openfire; ejabberd asks for its own. What Maven fetches for Openfire
is fixed by version, not by a sum. Images that only the tests use are named in
`tests/`; nobody who runs a server gets them.

## What we change

A patch changes a file of theirs. The aim is none: a patch goes when a release
has the change. In the last column:

- **offered**: a pull request of ours is open. None of these is taken yet.
- **not offered yet**: we have not sent it. "No ticket found" means we looked
  for the subject in their tracker. All of Openfire's are new: we wrote them on
  2026-12-24 and 25.

States of 2026-12-25.

### ejabberd

<!-- made patches ejabberd/patches/ejabberd -->
19 patches, applied in the order of the numbers.

| patch | what it does | why | upstream |
|---|---|---|---|
| [`01-muc-captcha-subscribe-grace`](../ejabberd/patches/ejabberd/01-muc-captcha-subscribe-grace.patch) | a CAPTCHA solved to subscribe to a room (MUC/Sub) counts for the next join | the same person was asked again | offered, [#4683](https://github.com/processone/ejabberd/pull/4683) |
| [`02-sm-replaced-wait`](../ejabberd/patches/ejabberd/02-sm-replaced-wait.patch) | resuming a session no longer waits a second | each time a phone woke it took a second longer | offered, [#4662](https://github.com/processone/ejabberd/pull/4662) |
| [`03-blocking-error`](../ejabberd/patches/ejabberd/03-blocking-error.patch) | a stanza to somebody you blocked is refused with XEP-0191's `<blocked/>` | a client could not tell a block from another refusal | offered, [#4684](https://github.com/processone/ejabberd/pull/4684) |
| [`04-blocked-not-archived`](../ejabberd/patches/ejabberd/04-blocked-not-archived.patch) | a message refused because of a block is not archived nor copied to your other devices | it looked there as if it had been sent | offered, [#4685](https://github.com/processone/ejabberd/pull/4685) |
| [`05-muc-membersonly`](../ejabberd/patches/ejabberd/05-muc-membersonly.patch) | a members-only room holds nobody who is not a member | a remembered role let one back in, and a subscriber stayed | offered, [#4686](https://github.com/processone/ejabberd/pull/4686) |
| [`06-captcha-pow-web`](../ejabberd/patches/ejabberd/06-captcha-pow-web.patch) | a CAPTCHA by proof of work can be solved in a web page | a client that cannot compute it was stuck | offered, [#4682](https://github.com/processone/ejabberd/pull/4682) |
| [`07-invite-preauth-captcha`](../ejabberd/patches/ejabberd/07-invite-preauth-captcha.patch) | who registers with an invitation is asked for no CAPTCHA; an option asks it when the inviter was invited too | some clients cannot show that form, and could not use an invitation | offered, [#4680](https://github.com/processone/ejabberd/pull/4680) and [#4715](https://github.com/processone/ejabberd/pull/4715) |
| [`08-muc-captcha-pass-bound`](../ejabberd/patches/ejabberd/08-muc-captcha-pass-bound.patch) | remembers solved CAPTCHAs only in rooms that ask for one, and at most 10000 | every room kept them, without a bound | offered, [#4694](https://github.com/processone/ejabberd/pull/4694) |
| [`09-muc-captcha-retry`](../ejabberd/patches/ejabberd/09-muc-captcha-retry.patch) | a second try to join is not failed by the challenge left open at the first | it said the CAPTCHA had failed while it was still being solved | offered, [#4695](https://github.com/processone/ejabberd/pull/4695) |
| [`10-http-upload-cluster-slot`](../ejabberd/patches/ejabberd/10-http-upload-cluster-slot.patch) | an upload may reach another node than the one that allowed it | it was refused in a cluster | offered, [#4712](https://github.com/processone/ejabberd/pull/4712) |
| [`11-captcha-cluster`](../ejabberd/patches/ejabberd/11-captcha-cluster.patch) | a challenge can be answered on another node of a cluster | only the node that gave it knew it | not offered yet; to be reshaped after [#4682](https://github.com/processone/ejabberd/pull/4682) |
| [`12-sql-schema-lock`](../ejabberd/patches/ejabberd/12-sql-schema-lock.patch) | nodes that share a PostgreSQL update its tables one at a time | started together on an empty database, one of them stopped | offered, [#4713](https://github.com/processone/ejabberd/pull/4713) |
| [`13-muc-admin-affiliations`](../ejabberd/patches/ejabberd/13-muc-admin-affiliations.patch) | `get_room_affiliations` works on rooms stored before 26.12 | it crashed on them | offered, [#4711](https://github.com/processone/ejabberd/pull/4711) |
| [`14-register-web-host`](../ejabberd/patches/ejabberd/14-register-web-host.patch) | the registration page opens under a host name that is no domain of the server | it crashed since 26.12 | offered, [#4716](https://github.com/processone/ejabberd/pull/4716) |
| [`15-http-upload-slot-timeout`](../ejabberd/patches/ejabberd/15-http-upload-slot-timeout.patch) | an option for how long an upload may wait to begin: 10 minutes in our image, 5 hours before | the quota counts an announced file for as long | not offered yet |
| [`16-http-upload-delete`](../ejabberd/patches/ejabberd/16-http-upload-delete.patch) | an option that lets a person delete a file they uploaded | only the administrator could, on the disk. As proposed in [xsf/xeps 1584](https://github.com/xsf/xeps/pull/1584), which is open | not offered yet |
| [`17-privilege-nodes`](../ejabberd/patches/ejabberd/17-privilege-nodes.patch) | `mod_privilege` can name the personal nodes (PEP) a gateway may use | before, it was all of them or none; more in [ejabberd.md](ejabberd.md#the-patches) | not offered yet |
| [`18-push-final-errors`](../ejabberd/patches/ejabberd/18-push-final-errors.patch) | `mod_push` drops a device's push registration only when the push service says that the device is gone or not accepted | any error dropped it: a push service restarted at the wrong moment, and the phone stayed silent until its app was opened | not offered yet |
| [`19-push-cache-order`](../ejabberd/patches/ejabberd/19-push-cache-order.patch) | `mod_push` clears its cached list of a person's devices after the change is in the database, not before | whoever read the list in between kept the old one for the cache's life, two hours in our image: a phone that signed in at that moment stayed silent, or one that was signed off was still pushed to | not offered yet |
<!-- end -->

**Ours, new code** (`ejabberd/modules/`):

- [mod_apush](../ejabberd/modules/mod_apush): what a phone is rung for, sealed to it
- [mod_account_quota](../ejabberd/modules/mod_account_quota): the quotas of messages and files
- [mod_message_bounds](../ejabberd/modules/mod_message_bounds): a limit on the size and structure of a message
- [mod_client_access](../ejabberd/modules/mod_client_access): a person's devices, listed and ended (XEP-0494)
- [mod_guests](../ejabberd/modules/mod_guests): what a guest without an account may do
- [mod_tombstones](../ejabberd/modules/mod_tombstones): a deleted name is not registered again

Also ours: the configuration, `ejabberd/ejabberd.yml`, and `ejabberd/sql/`, which
splits ejabberd's message archive by month ([postgresql.md](postgresql.md)).

### Prosody

Prosody itself is unchanged.

<!-- made patches prosody/patches/prosody-modules -->
3 patches, applied in the order of the numbers.

| patch | what it does | why | upstream |
|---|---|---|---|
| [`01-client-management-revoke`](../prosody/patches/prosody-modules/01-client-management-revoke.patch) | taking a device's access away also ends its sign-in token | the token stayed valid | not offered yet |
| [`02-privilege-nodes`](../prosody/patches/prosody-modules/02-privilege-nodes.patch) | `mod_privilege` can name the personal nodes (PEP) a gateway may use | before, it was all of them or none | not offered yet |
| [`03-disabled-tokens`](../prosody/patches/prosody-modules/03-disabled-tokens.patch) | a disabled account's login tokens end with it | they go the way of its password, which is refused then | not offered yet |
<!-- end -->

**Ours, new code** (`prosody/`):

- [mod_apush](../prosody/modules/mod_apush): what a phone is rung for, sealed to it
- [mod_account_quota](../prosody/modules/mod_account_quota): the quotas of messages and files
- [mod_message_bounds](../prosody/modules/mod_message_bounds): a limit on the size and structure of a message
- [mod_guests](../prosody/modules/mod_guests): anonymous logins for the guests of rooms
- [mod_captcha_pow](../prosody/modules/mod_captcha_pow),
  [mod_register_pow](../prosody/modules/mod_register_pow),
  [mod_muc_captcha](../prosody/modules/mod_muc_captcha): ejabberd's proof of work for
  registration and rooms; they use Prosody's hooks and patch nothing
- [mod_token_session](../prosody/modules/mod_token_session): no password change with a device's token alone
- [mod_push_fence](../prosody/modules/mod_push_fence): closes `push.<domain>` to other servers
- [mod_tombstones_stored](../prosody/modules/mod_tombstones_stored): a deleted name is refused at once; goes when Prosody's own module does it
- [mod_proxy65_flush](../prosody/modules/mod_proxy65_flush): file transfers through `proxy65` that finish; for a fault of Prosody 13.0

Also ours: the configuration, `prosody/prosody.cfg.lua`.

### Openfire

<!-- made patches openfire/patches/openfire -->
26 patches, applied in the order of the numbers.

| patch | what it does | why | upstream |
|---|---|---|---|
| [`01-pubsub-purge`](../openfire/patches/openfire/01-pubsub-purge.patch) | removes a node's items over its limit from that node alone, on PostgreSQL | bookmarks and other personal nodes of different accounts share item ids | not offered yet; no ticket found; main has the old statement |
| [`02-sender-check`](../openfire/patches/openfire/02-sender-check.patch) | takes an external component's stanzas from the component's own addresses alone | the push daemon, MUX and the Telegram gateway each answer for their own name | not offered yet; no ticket found |
| [`03-certificate-reload`](../openfire/patches/openfire/03-certificate-reload.patch) | keeps the connections there are when a certificate is renewed | a certificate is renewed while the server runs; without it `openfire/entrypoint.sh` starts Openfire again for a new one | not offered yet; no ticket found |
| [`04-stream-feature-providers`](../openfire/patches/openfire/04-stream-feature-providers.patch) | lets a plugin add an element to the stream features of clients (TCP, WebSocket, BOSH), not before TLS | the guests' proof of work and the invitations' `<register/>` are announced there | not offered yet; no ticket found |
| [`05-blocking-open-sessions`](../openfire/patches/openfire/05-blocking-open-sessions.patch) | applies an account's first block to its sessions that are open already | without it a session goes on getting everything from the blocked address until it is made anew | not offered yet; no ticket found |
| [`06-instant-room`](../openfire/patches/openfire/06-instant-room.patch) | saves a room made with the default configuration (XEP-0045's instant room) when rooms are persistent by default | our clients make rooms so; without it such a room, with its owner, is gone after a restart | not offered yet; no ticket found |
| [`07-pubsub-empty-collection`](../openfire/patches/openfire/07-pubsub-empty-collection.patch) | takes a node's configuration form back as the server gave it out, with no collection named | Dino opens its OMEMO device list so; it was refused, and nobody who was not a contact yet could be written to encrypted | not offered yet; no ticket found; main and 5.1.2 refuse it |
| [`08-open-new-rooms`](../openfire/patches/openfire/08-open-new-rooms.patch) | a setting that leaves a new room open to others before its owner has sent its settings (`room.lockUntilConfigured`, false in our image) | Dino never sends them: nobody else got into a room made there | not offered yet; no ticket found |
| [`09-offline-race`](../openfire/patches/openfire/09-offline-race.patch) | delivers a message that comes at the very moment its receiver signs in, and deletes only the stored messages it has read | such a message came at the next login only | not offered yet; no ticket found; main has the old order |
| [`10-room-archiving-field`](../openfire/patches/openfire/10-room-archiving-field.patch) | names the archive in a room's form `muc#roomconfig_enablearchiving`, as Prosody does | Gajim turns "public logging" off and archiving on; it found only the first in the form, and its rooms kept no history | not offered yet; no ticket found |
| [`11-send-last-item`](../openfire/patches/openfire/11-send-last-item.patch) | knows XEP-0060's `pubsub#send_last_published_item` | a client that keeps its bookmarks by XEP-0402's own options could keep one, the second was refused | not offered yet; no ticket found |
| [`12-no-such-user`](../openfire/patches/openfire/12-no-such-user.patch) | answers a component's or another server's request to a name nobody has with an error (RFC 6121 8.5.1) | there was silence and an exception in the log: a gateway waited, and could not tell nobody from slow. An account's answers are as they were | not offered yet; no ticket found |
| [`13-member-affiliation`](../openfire/patches/openfire/13-member-affiliation.patch) | knows XEP-0060's affiliation `member` and refuses one it does not know | it took both for `outcast`: what a person shared with one contact by a node's list, he alone could not read. Who was named before is an outcast in the database and stays one until named again | not offered yet; no ticket found |
| [`14-disabled-avatar`](../openfire/patches/openfire/14-disabled-avatar.patch) | takes the picture out of the vCard when its owner takes his avatar away | a published avatar is copied there, a withdrawn one stayed for all who look at the vCard | not offered yet; no ticket found |
| [`15-pubsub-id-length`](../openfire/patches/openfire/15-pubsub-id-length.patch) | refuses an item or node whose name is longer than its column (100 characters; 600 for an item in our image, `openfire/Setup.java`), and writes each item by itself when writing them together fails | one bookmark for a room with a long address was answered as kept, then lost, and took with it the other bookmarks written in the same seconds | not offered yet; no ticket found |
| [`16-room-field-lengths`](../openfire/patches/openfire/16-room-field-lengths.patch) | refuses a kept room whose name (50 characters before the `@`), title, description (255) or password (50) is too long for the database | it was made, worked, and was gone after a restart, its owner with it | not offered yet; no ticket found |
| [`17-private-carbons`](../openfire/patches/openfire/17-private-carbons.patch) | a message marked `<private/>`, or `<no-copy/>` to one device, is copied to no other device | the mark was taken out before it was looked for, so everybody's other devices had a copy. It stays in the message now, which may be routed twice | not offered yet; no ticket found |
| [`18-archive-feature`](../openfire/patches/openfire/18-archive-feature.patch) | a room without an archive does not name one | clients asked for a history that never came | not offered yet; no ticket found |
| [`19-publish-order`](../openfire/patches/openfire/19-publish-order.patch) | carries out what one person asks of one node in the order it came; past 1,000 waiting, or a megabyte, a request is refused | of three writes of one item at once any could be the one that stayed, for good: seen in 26 rounds of 30 on the released image. Read marks and bookmarks live on it | not offered yet; no ticket found |
| [`20-loginlimit-exempt-hosts`](../openfire/patches/openfire/20-loginlimit-exempt-hosts.patch) | neither counts nor refuses sign-ins from the hosts named in `xmpp.auth.loginlimit.exemptHosts` | a part that asks about everybody's password from its one address, such as the mail server of `DELTAGRAM=1`; without it a stranger who guesses there shuts others out | not offered yet; no ticket; not looked for |
| [`21-closed-connection`](../openfire/patches/openfire/21-closed-connection.patch) | a message for a session whose connection has just closed has one keeper: stream management, or else the store | it had both, so it came twice: seen with 300 messages handed to a phone that dropped its line | not offered yet; upstream knows it for a queue that is full (OF-3434), not for the usual one |
| [`22-lost-connection`](../openfire/patches/openfire/22-lost-connection.patch) | a client whose line is reset keeps its session for the five minutes promised, as one whose line ends cleanly does | a reset was taken for an error of the stream and ended the session at once: a phone that changed networks while something came for it was out of its rooms. 0 of 5 resumes before | not offered yet; no ticket found |
| [`23-component-not-connected`](../openfire/patches/openfire/23-component-not-connected.patch) | what is sent to a gateway that is not connected is answered at once, also in the moment its line breaks | in that moment it was dropped without a word (up to 28 ms measured); later the error took 1 to 2 seconds, since Openfire looked for another server of that name | not offered yet; no ticket found |
| [`24-voice-request`](../openfire/patches/openfire/24-voice-request.patch) | a visitor of a moderated room asks for the right to speak and a moderator gives it, by the form of XEP-0045 | the request was refused as a bad one, and no moderator heard of it | not offered yet; no ticket found |
| [`25-pep-node-items`](../openfire/patches/openfire/25-pep-node-items.patch) | lists the items of a personal node, by service discovery, to who may read them | a node with items was answered as one that is not there | not offered yet; no ticket found |
| [`26-room-limit-option`](../openfire/patches/openfire/26-room-limit-option.patch) | a room's limit of people is among the choices of the owner's form, whatever it is | a room for 200 had 10 to 50 and none to choose from. A client that shows the first choice for a value it does not find, as Psi does, made it 10 when the owner changed the name alone | not offered yet; no ticket found |
<!-- end -->

### Openfire's plugins

Monitoring, the message archive. What is kept and what is not:
[its README](../openfire/patches/monitoring/README.md).

<!-- made patches openfire/patches/monitoring -->
7 patches, applied in the order of the numbers.

| patch | what it does | why | upstream |
|---|---|---|---|
| [`01-hints`](../openfire/patches/monitoring/01-hints.patch) | keeps no message its sender marked `<no-store/>` or `<no-permanent-store/>` (XEP-0334) | such a message is not to outlive its delivery | not offered yet; issue [359](https://github.com/igniterealtime/openfire-monitoring-plugin/issues/359), open |
| [`02-bodiless`](../openfire/patches/monitoring/02-bodiless.patch) | keeps messages that have no body but belong to a conversation ([the rule](../openfire/patches/monitoring/README.md#the-rule)) | a device that was away learns of calls, reactions, retractions, read positions | not offered yet; issue [166](https://github.com/igniterealtime/openfire-monitoring-plugin/issues/166) and [37](https://github.com/igniterealtime/openfire-monitoring-plugin/issues/37), open; somebody else's pull request [179](https://github.com/igniterealtime/openfire-monitoring-plugin/pull/179) (2021), open, stores every kind by a setting each |
| [`03-page-order`](../openfire/patches/monitoring/03-page-order.patch) | orders a page by the id it is asked by | two messages of the same millisecond could be skipped at a page's edge | not offered yet; issue [93](https://github.com/igniterealtime/openfire-monitoring-plugin/issues/93) is near it, open |
| [`04-routed-again`](../openfire/patches/monitoring/04-routed-again.patch) | archives a message once when Openfire delivers it a second time after a session ended unacknowledged, and keeps its stanza id | the same message shows twice | not offered yet; issue [391](https://github.com/igniterealtime/openfire-monitoring-plugin/issues/391), open |
| [`05-complete`](../openfire/patches/monitoring/05-complete.patch) | answers a query for a room without an archive as complete | Gajim waited for the rest for ever ("Fetching messages...") | not offered yet; no ticket found |
| [`06-store-hint`](../openfire/patches/monitoring/06-store-hint.patch) | keeps a message to an account here that asks for it by `<store/>`, whoever sent it | what a component under this server's domain sends is dropped before any rule unless it calls itself a gateway; MUX tells of a mention so, and it was missing in the archive. Telegram's, Delta Chat's and Matrix's gateways call themselves gateways and were kept | not offered yet; no ticket found |
| [`07-component-chat`](../openfire/patches/monitoring/07-component-chat.patch) | keeps a chat between an account and a component's user, whether or not the component calls itself a gateway | such a message was not in the archive, and so had no stanza id a client could name; a gateway's neither, in the first seconds after it connected, before Openfire had asked who it is | not offered yet; no ticket found |
<!-- end -->

HTTP File Upload

<!-- made patches openfire/patches/httpfileupload -->
2 patches, applied in the order of the numbers.

| patch | what it does | why | upstream |
|---|---|---|---|
| [`01-local-users-only`](../openfire/patches/httpfileupload/01-local-users-only.patch) | slots for this server's accounts and its components (the gateways) alone; others get `forbidden` (`plugin.httpfileupload.localUsersOnly=true`) | as the other two servers | not offered yet; no ticket found |
| [`02-purge-property`](../openfire/patches/httpfileupload/02-purge-property.patch) | keeps every file in the configured directory (`plugin.httpfileupload.purgeEnabled=false`) | the plugin removes the oldest files once all of them take more than the disk has left | not offered yet; no ticket found; the library's issue 14 asks for it |
<!-- end -->

External Service Discovery, which tells clients the TURN server

<!-- made patches openfire/patches/externalservicediscovery -->
2 patches, applied in the order of the numbers.

| patch | what it does | why | upstream |
|---|---|---|---|
| [`01-local-users-only`](../openfire/patches/externalservicediscovery/01-local-users-only.patch) | with `plugin.externalservicediscovery.localUsersOnly=true`, answers this server's accounts alone; others, guests too, get `forbidden` | as the other two servers | not offered yet; no ticket found |
| [`02-log-credentials`](../openfire/patches/externalservicediscovery/02-log-credentials.patch) | keeps credentials out of the log | they are valid for a day | not offered yet; no ticket found |
<!-- end -->

**Ours, new code**:

- [openfire/modules/anotherim](../openfire/modules/anotherim/README.md): push, registration, rooms behind a CAPTCHA, moderation, quotas, guests, deleted names, a limit on the size and structure of a message
- [openfire/modules/privilege](../openfire/modules/privilege/README.md): what a gateway may do for people (XEP-0356). GPL-3.0, after tackygram's plugin

Also ours: `openfire/Setup.java`, which prepares the database and the settings,
and `openfire/openfire.properties`. The image leaves out Openfire's `search`
plugin and its documentation.

### See it for yourself

In the repository's folder. This fetches the untouched source, checks its sum,
applies our patches to a copy and shows the difference. Nothing is built.

```sh
./upstream.sh see ejabberd ejabberd /tmp/see      # makes /tmp/see/theirs and /tmp/see/ours
diff -ru /tmp/see/theirs /tmp/see/ours | less
```

The others the same way, each into a folder of its own: `see prosody
prosody-modules`, `see openfire openfire`, `see openfire monitoring`, `see openfire
httpfileupload`, `see openfire externalservicediscovery`.

## How it gets into an image

- ejabberd: compiled from the patched source, then our modules against it. The patches' and modules' unit tests run in the build, and a failed one stops it.
- Prosody: its package is installed as it is; the community modules, patched, and ours are copied in.
- Openfire: compiled from the patched source, and so are its three patched plugins and our two. The REST API plugin is copied as released.
- PostgreSQL, eturnal, fpush, apushd, MUX, tackygram and the web client run from their own images.
- A release is this source code and the images; there are no packages.
- Who runs a server builds nothing: `make up` fetches the finished images. `make image` is for those who want to build the server's image themselves.

## When upstream moves

1. In `<server>/upstream.txt` the version and the sum. For Prosody's community
   modules the commit stands on every line, and each file has its sum.
2. Delete the patches the new version has. The others keep their numbers; a
   new one takes the next.
3. `tests/upstream.sh --write` makes this page's tables anew, and `tests/upstream.sh`
   checks them. `tests/upstream.sh --ask` asks GitHub which of our pull requests
   were taken.
4. `make image` with the server's name: a patch that no longer fits stops the
   build. Then the server's test: `make test-ejabberd`, `test-prosody` or
   `test-openfire`.

PostgreSQL and eturnal: the digest in the Makefile, and here.

A patch is a file `<server>/patches/<project>/NN-name.patch` and begins so:

```
Subject: what it does, in one sentence
Why: what was wrong without it
Upstream: offered URL | taken VERSION | not offered | not for upstream
Applies-to: the version it was last made for
```
