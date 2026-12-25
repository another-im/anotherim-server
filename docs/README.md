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
- [update-backup.md](update-backup.md): backup, restore, updates, images and tags
- [postgresql.md](postgresql.md): the bundled one, your own, the archive's partitions
- [federation-domains.md](federation-domains.md): which servers yours talks to; more domains

**Parts and larger set-ups**

- [push.md](push.md): waking phones; which push service; keys for Apple and Google
- [ntfy.md](ntfy.md): a UnifiedPush server for Android phones without Google
- [rooms.md](rooms.md): the server's rooms, and MUX's with voice
- [web.md](web.md): the web client in the browser, and its proxy
- [guests.md](guests.md): people without an account in a room
- [telegram.md](telegram.md): the Telegram gateway
- [not-yet.md](not-yet.md): telephone calls, Delta Chat and Matrix, which are not in it yet
- [cluster.md](cluster.md): several ejabberd hosts for one domain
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
