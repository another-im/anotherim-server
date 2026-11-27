# mod_schedule

A message sent later: the user's own server holds it and sends it as the
user at the time they chose. The protocol is `https://ns.another.im/schedule/0`
(libtacky's `docs/protocol/schedule-0.md`); this module is its server
scheduler. Telegram contacts are scheduled by the Telegram gateway in
Telegram itself, never here.

```yaml
modules:
  mod_schedule:
    access: accounts            # whose messages are held; the default (local where no rule accounts is defined)
    db_type: mnesia             # default_db's; sql for SQLite or PostgreSQL
    max_horizon: 31536000       # seconds ahead (a year)
    max_per_chat: 100
    max_total: 500
    max_bytes: 262144           # the submitted <message/>, serialised
    pass_through:
      - "telegram.@DOMAIN@"     # gateways that schedule themselves
```

## What a client does

All `<iq/>`s go from the user's full JID to the domain, which lists
`https://ns.another.im/schedule/0` in its disco#info with the four limits as an
XEP-0128 form.

- `<schedule at='…'><forwarded><message/></forwarded></schedule>` (set):
  the message as it is to go, with `to`, a `type` of `chat`, `normal` or
  `groupchat` (a room's bare JID), an XEP-0359 `<origin-id/>` and a body,
  an OMEMO or OpenPGP payload, or an attachment (XEP-0066, XEP-0447).
  Answered `<scheduled id='S' at='…'/>`. An `at` less than 10 seconds
  ahead, or past, is sent at once.
- `<list with='bare-jid'?/>` (get): the user's items in `at` order, each
  `<item id to type at origin-id silent? status='failed'? error? text?>`,
  with its `<forwarded/>` message only when `with` names the chat.
- `<replace id at?><forwarded/>?</replace>`, `<cancel id/>`, `<release
  id/>` (set): change the time or the message (same `to` and `type`),
  delete, send now. A failed item is back to scheduled when replaced, and
  sent again when released.

Errors: `bad-request` (a malformed request or message), `not-acceptable`
with `<too-far/>`, `resource-constraint` with `<too-many/>`,
`policy-violation` with `<too-large/>` (each in the namespace),
`item-not-found` (not the user's, or released already), `redirect` to
`xmpp:<gateway>` for a recipient at a `pass_through` domain, `not-allowed`
for a groupchat message to a room of this server's MUC where the user is
not a MUC/Sub subscriber (or that does not exist), `forbidden` for anyone
but the host's own users, and for a submit, a change or a send now of a
user the `access` rule does not let in (the default `accounts`: this
server's users but its guests, the ACL `anonymous`; `local` where no rule
of that name is defined); such a user may still list and cancel.

Every change (`added`, `changed`, `cancelled`, `released`, `failed` with a
`reason`) is told to the user's online resources by a headline from the
domain: `<changed xmlns='https://ns.another.im/schedule/0' with='chat' id='S'
what='…'/>`.

## The release

The stored `<message/>` goes with `from` the user's bare JID (whatever the
client put there is dropped), no `<delay/>`, through the same
`user_send_packet` hooks a client's own send runs: `mod_mam` archives it
with a stanza-id, `mod_carboncopy` sends every resource of the user a
sent carbon, `mod_apush` sees it marked `tacky_scheduled` and does not
take it for the user being busy. First the `access` rule is checked again
(an item of a user it no longer lets in, a guest's name, is `failed` with
`forbidden` and not sent), then the user's privacy lists: a recipient blocked meanwhile makes the item `failed` with
`blocked`. An error returned to the user's bare JID from the chat (its
bare JID, a room's occupant, or its domain) with the id of a message
released in the last ten minutes makes the item `failed` with the error's
condition and text. A room takes a message from a bare JID only from a
MUC/Sub subscriber, so clients offer it only there, and a submit for one
of this server's rooms is refused `not-allowed` unless the user is one
(another server's room cannot be asked: its error at the release makes
the item failed). Released, it is the room's message as any: in the
room's archive, and a MucSub event to every subscriber, the user's own
devices included.

The silent marker (`https://ns.another.im/silent/0`) and everything else in the
message go as submitted; OMEMO payloads are held as they are and never
re-encrypted.

## Storage, the timer and a cluster

Two backends, chosen by `db_type` as ejabberd's own modules are (the
default is `default_db`, so Mnesia unless that says otherwise):

- `mod_schedule_mnesia`: one table, `schedule`, made through
  `ejabberd_mnesia` like ejabberd's own: `disc_copies` on every node that
  runs the module, so on a cluster (`ejabberdctl join_cluster`) every node
  holds every item, and the limits are counted from the whole table.
  Nothing to configure.
- `mod_schedule_sql`: one SQL table, `schedule`, which the module makes
  when it is missing (SQLite and PostgreSQL; with `sql_schema_multihost`,
  ejabberd's own schema update makes nothing for a module while the users
  are not in SQL, so the module does not use it). With `db_type: sql` and
  no `sql_type: sqlite` or `pgsql` (unset, ejabberd's default is odbc) the
  module logs an error at start and does nothing: no disco feature, so no
  client offers scheduling, and no SQL connection is tried (an odbc pool
  with nothing behind it would hold ejabberd's start).

Items survive restarts. On each node one process per vhost keeps a timer
for the earliest item (at most a minute ahead), set again at every submit
and change, and releases what is due in `at` order, at its start too:
what fell due while the server, or the whole cluster, was down goes late,
at once, as soon as ejabberd has finished starting (the `ejabberd_started`
hook; before that the modules after this one, and this one's own hooks,
are not all in place).

Every node's process looks, so each item is claimed before it is sent: in
a Mnesia transaction (or one conditional SQL UPDATE), `scheduled` and due
to `releasing` with the node and the time; the node that wins sends it,
then marks it `released`. However many nodes look at once, it goes once.
A node that dies between its claim and that mark leaves the item
`releasing`; a minute later another node's timer takes it again (it may
then go twice, if the first had routed it just before it died). The
release is routed by `ejabberd_router`, so it reaches the recipient's and
the user's sessions on whatever node they are. Released items are kept
ten minutes for their errors, then forgotten. An account removed takes
its items with it.

## Tests

`test/mod_schedule_tests.erl` (Mnesia) and `test/mod_schedule_sql_tests.erl`
(SQLite), the same tests (`mod_schedule_tests.hrl`) on an ejabberd started
in the test node with carbons, MAM, blocking and offline storage, the claim
raced by twenty processes among them; the image build runs them and fails
below 99 % of each module's lines. `make test-cluster` runs two nodes of
the image as one cluster (`tests/cluster.sh`). `make test-schedule` runs
the image with real clients (`tests/schedule.sh`).

## Namespaces

The namespaces of ours named here are `https://ns.another.im/...`
(libtacky 1.3 on). Their first names, `urn:tacky:...` (libtacky 1.2.x: the
0.8 apps, the Swift app), are deprecated, accepted beside the new names
for clients that have not moved, and removed in a coming release; until
then they are read, advertised and answered in, as the repository's README
says ("Namespaces").
