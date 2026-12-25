# Not yet: telephone calls, Delta Chat, Matrix

They come with the next release. Leave their switches alone until then.

## Telephone calls (SIP)

People will call ordinary numbers from their XMPP app and be called on one, over
a telephone company of your choice.

- One switch, `SIP=1|0`. `make env` answers `SIP=1` with "not available yet".
- [FreeSWITCH](https://signalwire.com/freeswitch) will run beside the server as the
  component `sip.<domain>`. A number is the address `+37251234567@sip.<domain>`.
- **Nobody may call out until you allow it**, person by person: with which
  number, to which countries, how many minutes a day.
- Such a call is encrypted as far as your server and not end to end.

## Delta Chat and Matrix

Neither gateway is in this release. `make env` answers `DELTAGRAM=1`,
`MATRIGRAM=1` and the words `imap` and `matrix` of `PROTOCOLS` with "not
available yet", unless you name an image of your own (`DELTAGRAM_IMAGE=`,
`MATRIGRAM_IMAGE=`). Without them no mail runs and no Matrix server is
reachable.

The Matrix gateway inside ejabberd (`MATRIX_GW=1`) is gone. A deployment that
had it goes on without it, and `make env` says so once. Run that before any
`docker compose` line of these pages. Keep its
`secrets.env` and database: they hold its Matrix key (`MATRIX_KEY`) and the only
list of its users' Matrix rooms (the table `matrix_gw`). Nothing here deletes
them.

What the two will be, and what is prepared:

| | [deltagram](https://dev.another.im/another-im/deltagram) | [matrigram](https://dev.another.im/another-im/matrigram) |
|---|---|---|
| gives | chats with Delta Chat users, by encrypted mail; every user is reachable there under their own address | chats and rooms with Matrix users; every user is `@name:<domain>` there |
| is not | a mail server with mailboxes | a server for Matrix apps |
| name | `delta.<domain>` | `matrix.<domain>` |
| port to open | 25 tcp, in and out | 8448 tcp |
| settings | `LEGACY_MX=host[:port]`: where other mail of the domain goes; `SMARTHOST='host:port [user:pass]'`: a way out where port 25 is blocked | `MATRIX_FEDERATION=on`: lets it federate although `FEDERATION` is `off` or a list |
| **back up** | `state/<domain>/deltagram/key` and `dkim.pem`, and the volume `deltagram` | the volume `matrigram`: a lost signing key makes the domain a stranger to every Matrix server, for good |
| serves | the first domain | the first domain; one instance, in a cluster too |

deltagram makes this host the domain's mail server, so before you try it:

- `make dns ... DELTAGRAM=1` prints MX, SPF, DKIM and DMARC. **The domain's mail
  then comes here.** If there is an SPF record, add `a mx` to it; do not add a
  second one.
- Ask your hosting provider to point the address back at the domain (PTR).
  Most receivers refuse mail without it.
- Rootless Podman needs `sysctl net.ipv4.ip_unprivileged_port_start=25`.
- A lost `dkim.pem` is made anew by `make env`; change the DNS record with it.
  With a lost `key` the queued mail and the users' settings are gone.
- Strangers' messages come as contact requests.
  `DELTAGRAM_STRANGERS=encrypted` in a compose override refuses them. Each user
  chooses in the gateway's settings whether ordinary mail reaches them.
