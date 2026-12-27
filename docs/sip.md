# The telephone (SIP)

With `WITH_SIP=yes` the people of your domain call telephone numbers from their XMPP
app and are called on their own number. FreeSWITCH stands between your server
and the telephone company, or a PBX of your own. What makes it speak XMPP is our module
[mod_jingle](https://dev.another.im/another-im/mod_jingle), a repository of its own.

> **Emergency numbers do not work.** 112, 911 and other short numbers are
> refused, also with a country before them (`+372112`), and no call tells
> anybody where the caller is. Tell your people to use an ordinary telephone
> for help.

## Turning it on

1. Get an account (a "SIP trunk") from a telephone company, with a number.
   Ask for a **spending limit** there: a stolen password on your server can
   cost real money, and only the company's own limit is sure.
2. Put its password into a file, and:
   ```sh
   make env DOMAIN=<domain> IP=<address> WITH_SIP=yes \
       SIP_TRUNK=sip.operator.example SIP_USER=<account> SIP_PASSWORD_FILE=<file>
   make up  DOMAIN=<domain>
   ```
3. Open UDP 30400-30499.
4. Say who may use it, in `state/<domain>/sip/table/people`. **Until then
   nobody can.** One line a person:

   ```
   # address           its number    may call     calls at once  minutes a day
   alice@example.org   +37251234567  +372,+371    1              60
   bob@example.org     +37251234568  -            1              0
   ```

**Name an address only once its account exists.** The line is for the name,
whoever has it: were registration open, a stranger could take the free name, and
the telephone with it. When you delete an account, delete its line first.

A changed file counts within seconds. Alice calls Estonia and Latvia, one call
at a time, an hour a day. Bob is only called. `make logs` says `connected as
sip.<domain>`, how many people the table has, and which line it left out.

`make env ... WITH_SIP=no` and `make up` turn it off: running calls end; the table and
the operator's settings stay for the next time. On ejabberd
the first time it is turned on restarts the server, which people notice for some
seconds; off and on again disconnects nobody. Prosody and Openfire restart each time.

## Calling

- In any app with calls: add the contact `+37251234567@sip.<domain>` and press
  the call button. Always the whole number: `+`, the country, and no `0` after
  it, except where it belongs there, as in Italy.
- **Accept the contact request of `sip.<domain>`.** It comes once, when you get
  your line. Our own apps let nobody ring who is no contact, and callers from
  the telephone network are not: until you accept, such a call makes no sound,
  and the caller hears no answer. After it they all ring. Conversations and
  Dino let everybody ring anyway.
- Somebody calls your number: all your devices ring, the first to answer gets
  the call. After 45 seconds the caller hears that nobody answers.
- When a call is refused, a message in that chat says why.
- Digits for menus ("press 1") work in apps that can send them, such as
  Conversations. Our own apps cannot yet.

## What a line allows

- **Prefixes** are the only numbers the person may call. `-` is none.
- **Costly numbers stay shut** inside an allowed country: premium, shared-cost and
  personal numbers, directory services, satellite telephones, the islands that
  share `+1`. To open one, name it: `+372,+37290`. The log says the range when
  somebody is refused. The list is made from Google's
  [libphonenumber](https://github.com/google/libphonenumber) 9.0.46 and some of
  our own, and is not complete.
- A number that is too short or too long for its country is refused too.
- **Minutes** are counted from the answer, for the day in UTC. At the end the
  call is cut, and the person is told. The count is in memory: a restart of
  FreeSWITCH begins it anew.
- **The number** is shown to those the person calls, if the company lets it.
  `-`: the account's own.
- Whoever of your domain has no line is told so. People of other servers can
  neither call nor see who has a number: a call of theirs is not answered, and to
  any other question the answer is "service unavailable", as if nothing were there.

## What is open to the world

| port | who sends there |
|---|---|
| UDP 30400-30499 (`SIP_RTP_PORTS`) | everybody's sound: a port is open only while a call has it, and takes only encrypted sound from the person, and the company's from the address it named |
| nothing else | the SIP port is not open: the company's calls come down the connection FreeSWITCH made to it |

A call takes four ports, so a hundred carry 25 calls.

Calls are taken from the company's addresses alone: those of `SIP_TRUNK`, whose name
is looked up every minute, and those of `SIP_FROM`. When the company moves, its new
address counts within a minute and the old one for five more; running calls go on.

**The company or PBX must take a registration** (`SIP_USER` and a password). One that
sends calls to an address of yours instead can be called through, but its
calls do not reach you: there is no open port for them yet.

## Settings

| setting of `make env` | what it does | default |
|---|---|---|
| `SIP_TRUNK` | the company's or PBX's `host[:port]` | none |
| `SIP_USER`, `SIP_PASSWORD_FILE` | the account there; without a password there is no registration. (`SIP_PASSWORD=` works too, but shows in the list of processes, and make eats a `$` in it) | none |
| `SIP_TRANSPORT` | `tls`, `tcp` or `udp`. With `tls` the company's certificate must be good for the host; one signed by an authority of its own needs that authority, in `TLS_CA_BUNDLE` ([settings.md](settings.md)) or, for the telephone alone, in `state/<domain>/sip/table/ca.pem`. A certificate that is refused shows in the log as `Failed Registration with status Request Timeout [408]` | `tls` |
| `ENABLE_SIP_SRTP=yes` | the sound to the company encrypted too, or no call | no |
| `SIP_FROM` | more addresses its calls come from, by spaces | none |
| `ENABLE_SIP_FOLLOW` | yes: the company's sound is taken from wherever it comes (below) | no; yes with rootless Podman or Docker |
| `SIP_CALLER` | where the person's number stands: `pai` (P-Asserted-Identity) or `from` | `pai` |
| `SIP_DIAL` | what the company wants before the country: `+`, `00` or nothing | `+` |
| `SIP_IP` | the address the sound is sent to; give it at **every** `make env` | `IP` |
| `SIP_RTP_PORTS` | the UDP ports; keep them below 32768, or a port that some program has by chance stops `make up` | `30400-30499` |

Other lines go into `state/<domain>/sip/env` by hand and are kept: `SIP_NEAR=1`, for a
PBX on this very host or in a container beside the gateway, from whose addresses
no calls are taken otherwise; `SIP_RING`
(seconds an incoming call rings); `SIP_DEBUG=1` (the whole log of FreeSWITCH, **with full numbers, addresses
and the calls' keys**). The log names two of these as the module's own settings are called: `trunk-near` is
`SIP_NEAR`, `trunk-from` is `SIP_FROM`.

## Where the company's sound may come from

By default from the one address its server names for the call, and from nowhere
else. `ENABLE_SIP_FOLLOW=yes` takes it from whoever sends first instead. Two set-ups
need that:

- **A PBX behind a NAT** that names its inner address. Sign: she hears nothing,
  or they hear nothing. (Better tell the PBX its outer address: else, when she
  hangs up a call that came in, it hears of that only after some minutes.)
- **Rootless Podman or Docker.** The engine hides where a packet comes from, and
  loses what FreeSWITCH sends there first. `make env` sees that and turns it on.

What one gives up: whoever sends sound to the right port in the first moments
of a call takes the company's place in it, and hears what your person says.
The port is one of a hundred and open for that call alone, but it can be
guessed. With `ENABLE_SIP_SRTP=yes`, where the company offers it, a stranger can neither
hear nor speak, at worst cut the sound. Or run the engine as root.

## In a cluster

One gateway runs, on the host with `ENABLE_CLUSTER_PARTS=yes`, for the people of all nodes
([cluster.md](cluster.md)). It is connected to one node; when that one is stopped or
dies, it is at another within a minute. When the host vanishes without a word
(power, cable), it takes about a minute and a half: the other nodes wait that long
before they give a node up.

- Turning it on for the first time: `make env ... WITH_SIP=yes` on the host with
  `ENABLE_CLUSTER_PARTS=yes`, which makes a secret, the line `EJABBERD_MACRO_SIP_COMPONENT=` in
  `state/<domain>/secrets.env`. **Copy that line into the same file of every other
  host before `make env ... WITH_SIP=yes` there**, or it makes one of its own, and that
  node will not take the gateway. Then `make up`, one host after the other.
- Open its UDP ports at **that host**, and give `SIP_IP` the address of that host
  there: never a balancer's.
- A call goes on while the gateway changes nodes: the sound does not go by them. A
  person whose own node dies loses the call as soon as the app signs in again.
- Calls that begin in that time may not come through. How the running ones end is told
  as soon as there is a node again.
- A node that has lost the others, but not the gateway, keeps it: people at the other
  nodes cannot call until the hosts see each other again.
- `state/<domain>/sip/table/people` counts on that host alone.
- **To another host**: as MUX and the gateways, `ENABLE_CLUSTER_PARTS=no` there first. What
  moves is `state/<domain>/sip/`. Two gateways with one account at the company would take
  each other's calls.

## Without the internet

It asks nothing outside: no STUN server, no name but the company's. In a LAN
give `IP` or `SIP_IP` the LAN's address, and `SIP_TRUNK` a PBX there by address or
by a name your DNS knows. If the name has no address yet, as after a power cut when
the router comes up last, the gateway waits for it and then registers by itself. For the
first two minutes it does not answer your people either; then it tells them that the
telephone network cannot be reached. Until there is an address `make status` shows the
container as unhealthy, and the log says why.

## Privacy

- **Such a call is not end-to-end encrypted.** The app encrypts it as far as your
  server; there it is decrypted, and goes on as a telephone call.
- Nothing is recorded, and no list of calls is kept. The log has the time, the
  person's address and the number shortened (`+3725...67`).
- The company learns the number called, the person's number and your server's
  address; not the person's XMPP address.

## Backup

`state/<domain>/` holds everything. There is no volume.

## When something breaks in a call

- FreeSWITCH or the company's server gone: the app shows the end within a minute.
- FreeSWITCH killed without a word (it says goodbye when it is stopped): the company
  hears nothing more, and ends the call when it notices. One that confirms calls
  by session timers (RFC 4028) does so within 5 minutes; ask yours what it does
  otherwise, since the call costs until then.
- Your XMPP server gone: they go on talking. When it is back, our own app gives
  the call up, since it has to sign in anew.
- A side from which no sound at all comes for a minute is taken for gone, and the
  call ends.

## What it does not do

Voicemail, conferences, SMS, video, music on hold, call transfer, several
companies. What the company says before the answer
("this number is not in service") is not heard: the call ends with a reason.

## What was seen working, and what was not tried

This is its first release. Seen in our own tests, with an Asterisk that played the
telephone company and our own client:

- **ejabberd**: calls out and in with sound, all of a person's devices, refusals, limits,
  digits, hold, a phone that changes its network, TLS and encrypted sound to the
  company, six minutes on the line, the server, the gateway and the company killed in
  a call, turning it off and on; three nodes of a cluster, with calls, and the gateway on another node.
- **ejabberd, Prosody and Openfire**: a deployment of 202612.2 updated, and then turned on.
- **Prosody and Openfire**: the same but for the six minutes and the cluster.
- Through published ports, on ejabberd with rootless Podman: calls out and in.

**Not tried:**

- a real telephone company. Try yours with one person, a small limit and a few calls
  before others get a line;
- Conversations, Dino and other apps. By their code they should do; ours alone was
  seen;
- Docker, and an engine that runs as root.
