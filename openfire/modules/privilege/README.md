# Privileged Entity (XEP-0356) for Openfire

Lets external components you choose act for the users of your server
([XEP-0356](https://xmpp.org/extensions/xep-0356.html), `urn:xmpp:privilege:2`):
read and change their rosters, send messages and requests as them, see their
presence. A gateway needs it to put a user's contacts into their roster, or to
show what they wrote elsewhere as their own.

It stands alone, for any component, and needs no patched Openfire.
It is made for the version our image is built from. GPL-3 (`LICENSE`); nothing is bundled. It was
written with the Openfire plugin of tackygram, by og9jcr2gy and under the
GPL-3, as its model, and keeps that licence; it is the one module of
anotherim-server that is not under the MPL 2.0.

`M2=<a Maven repository with that Openfire's artifacts> build.sh [OUT]`
builds `privilege.jar` and runs its unit tests in a container.

## Granting

Nothing is granted until you do. A component's grant is one system property,
`plugin.privilege.grant.` and the component's whole domain in small letters,
with entries divided by semicolons:

| Entry | |
|---|---|
| `roster get`, `set` or `both` | read, change, or both; with reading come the pushes of every change, unless `nopush` follows |
| `message outgoing` | send messages as a user; a pubsub notification among them only with `iq set` or `both` on all of pubsub, since a made-up one passes for a change of the user's OMEMO device list |
| `presence managed_entity` | see when users come, change and go |
| `presence roster` | and the presence of their contacts elsewhere; needs `roster get` or `both` |
| `iq get`, `set` or `both` and a namespace | send requests in that namespace as a user; one entry a namespace |
| ... `http://jabber.org/protocol/pubsub node` and nodes | only these of the user's own personal nodes: read, publish, retract. A name that ends in `:*` stands for every node that goes on after that colon: `urn:xmpp:openpgp:0:public-keys:*` for the keys' own nodes, and not for `urn:xmpp:openpgp:0:public-keys` itself. A publish of `urn:xmpp:bookmarks:1` must say `pubsub#access_model` `whitelist` in its options, since it may create the node |
| ... `http://jabber.org/protocol/pubsub#owner node` and nodes | only the options of these of the user's own personal nodes: read them, and raise them, with `pubsub#max_items` `max`, `pubsub#persist_items` `true`, or both, and no other field |

A gateway that keeps contacts, mirrors messages and keeps its rooms in the
users' bookmarks:

    plugin.privilege.grant.gateway.example.org =
      roster both; message outgoing; iq both http://jabber.org/protocol/pubsub node urn:xmpp:bookmarks:1

- Any word that is not understood refuses the whole grant; the log says which.
- The component needs a secret of its own (Server Settings, External
  Components). With the default secret, or one another component has too, any of
  them could connect under its name: it gets nothing, and the log says so.
- A change is in force at once and the component is told.

A component with a grant is trusted with every account of the server. `iq both`
on a namespace is all of it, for every one of them. Grant
what its documentation asks for and no more.

## What it does and does not

- A privileged stanza counts only on the connection of the component that
  authenticated for that domain, whatever the stanza says of its sender. From a
  client, another server or another component it is refused.
- Only for accounts of this server, and nothing they could not do: a message
  to somebody the user blocks is refused, a roster change follows RFC 6121 (one
  item, no subscription state).
- Requests go out under an id of the plugin's own; the answer must come from the
  address asked. A component may have 500 waiting; after a minute one ends with
  `remote-server-timeout`.
- Presence of contacts elsewhere is passed on by one thread; more than 1000
  waiting are dropped. Who was there before the component came is told for the
  accounts, not for their contacts elsewhere: Openfire does not keep that.
- Not done: messages in the name of the server itself (the XEP allows them),
  requests that another plugin of Openfire answers (`service-unavailable`; its
  answer has no way to a user without a client). A component connected to
  another node of a cluster gets no pushes and presence from this one. Of several
  connections of one component (`allowMultiple`) the first alone is told at its
  start; all may use the grant.
- Of Openfire's own handlers a few need a client of the user's: such a request
  ends with `internal-server-error` (`get` of the block list does not, the
  plugin reads it itself).
- One plugin should grant a component privileges. When something else on the
  server does too, the log says so.
- The settings are system properties; there is no page of their own.

## Tested

Its unit tests, and `tests/openfire-privilege.py` with a stand-in gateway on an
unpatched Openfire main (0493fa90) with its embedded database: roster, message,
`presence managed_entity` and iq, each with its refusals, and the plugin
unloaded and loaded again under a connected component. By unit tests alone:
`presence roster`, roster pushes, a grant changed while the component is
connected. Not tried: a cluster, a component over TLS, a real gateway.
