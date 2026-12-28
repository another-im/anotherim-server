# Documentation

Start with the [README](../README.md).

**Running a server**

- [install.md](install.md): what the host needs, the commands, what `make up` does, throwing a trial away
- [settings.md](settings.md): every setting, its default, what is fixed; the files of a deployment
- [servers.md](servers.md): ejabberd, Prosody and Openfire compared
- [accounts.md](accounts.md): the administrator, invitations, logins, reserved and deleted names, the quotas
- [clients.md](clients.md): what works, and what does not, in Dino, Conversations and Psi
- [certificates-dns-ports.md](certificates-dns-ports.md): certificates, records, ports, `make check`, failed logins
- [uploads.md](uploads.md): the proxy for files, limits, deleting, sticker packs
- [store.md](store.md): the S3 store of the parts that keep files
- [update-backup.md](update-backup.md): backup, restore, updates, images and tags
- [postgresql.md](postgresql.md): the bundled one, your own, the archive's partitions
- [federation-domains.md](federation-domains.md): which servers yours talks to; more domains

**Parts and larger set-ups**

- [push.md](push.md): waking phones; which push service; keys for Apple and Google
- [ntfy.md](ntfy.md): a UnifiedPush server for Android phones without Google
- [rooms.md](rooms.md): the server's rooms, and MUX's with voice
- [livekit.md](livekit.md): the voice channels' media server on its own
- [web.md](web.md): the web client in the browser, and its proxy
- [guests.md](guests.md): people without an account in a room
- [sso.md](sso.md): one sign-on for chat, mail and files, by Keycloak, your company's provider or its LDAP
- [telegram.md](telegram.md): the Telegram gateway
- [matrix.md](matrix.md): the Matrix gateway, which is not in this release
- [nextcloud.md](nextcloud.md): files for every account, a trial; [for its people](nextcloud-first-minute.md)
- [sip.md](sip.md): calls to and from telephone numbers
- [deltagram.md](deltagram.md): Delta Chat, mail and mailboxes
- [not-yet.md](not-yet.md): Matrix, not there yet
- [cluster.md](cluster.md): several ejabberd hosts for one domain
- [migrate.md](migrate.md): moving here from an ejabberd or a Prosody, or several; [details](migrate-details.md)
- [move-from-package.md](move-from-package.md): from ProcessOne's ejabberd package to the image

**Each server**

- [ejabberd.md](ejabberd.md), [prosody.md](prosody.md), [openfire.md](openfire.md)

**For developers**

- [upstream.md](upstream.md): where the servers' code comes from, every change we make to it, taking a newer version
- [components.md](components.md): adding a part or a server
- [out-of-standard.md](out-of-standard.md): what of ours is not in the XMPP standards, and what others see of it
- [cores.md](cores.md): one main protocol and its transports; what stays open for mail or Matrix alone
- [scale.md](scale.md): converting and measuring a large archive
- [tests.md](tests.md): how to run which test
- [results.md](results.md): what was run on this release, what never was, and how much of the code is ours

**What is where in the tree**

```
Makefile, *.sh          the commands: env, dns, check, show, up, quota, invite
compose/                the containers, one file for each server and part; compose.yaml is where they start
components/             what each part is and needs
ejabberd/               its image, configuration, what we take (upstream.txt), patches/, our modules/
prosody/, openfire/     the same for the other two
tests/                  live tests of all of it
state/<domain>/         a deployment's settings, secrets and certificate (not in git)
```
