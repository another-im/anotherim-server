# mod_pep_quota

A byte quota on everything an account keeps in its PEP (XEP-0163: every
node on its bare JID — the sync store's tiers, shared items and their
data, stickers, bookmarks, OMEMO, the avatar, read positions…). A publish
that would take the account past the limit is refused, before it is
stored, with `<resource-constraint/>` (type `wait`); nothing is evicted and
nothing else changes. A publish that does not grow the account — an item
replaced by one no larger — always passes, so a full account can shrink.

```yaml
modules:
  mod_pubsub:                # PEP: the pep plugin, Mnesia or SQL
    plugins: [flat, pep]
    max_items_node: 10000    # see "Item counts" below
  mod_pep_quota:
    limit: 10485760          # bytes, the default (10 MiB)
    access: all              # whose accounts are limited, the default
```

```xml
<iq type='set' id='p1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='https://ns.another.im/sync/0'><item id='b1c'>…</item></publish>
  </pubsub>
</iq>

<iq type='error' id='p1'>
  <error type='wait'>
    <resource-constraint xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>
    <text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>The account's PEP storage is full</text>
  </error>
</iq>
```

No disco feature, no usage query: the refusal is the whole interface.

## What counts

An item's payload as serialised XML (`fxml:element_to_binary/1` of each
element), summed over every item of every node of the account. Item ids,
node configuration and subscriptions do not count. A publish to a node
that keeps no item (`pubsub#persist_items` false and nothing kept to
send) does not count; one that keeps its last item does. The check is on
every publish into a local account's PEP, from the account's own sessions
and from a component privileged for it (XEP-0356); the server's own
modules' publishes (`mod_pubsub:publish_item/6,8` called in Erlang) are
counted but not checked.

## What ejabberd offers (26.09) and why a module

- `mod_pubsub` `max_items_node` (default 1000, `?MAXITEMS` in
  `include/pubsub.hrl`) counts items per node, not bytes; `max_nodes_discoitems`
  only bounds a disco#items answer.
- A node's `pubsub#max_payload_size` (default 250000, `?MAX_PAYLOAD_SIZE`,
  `node_pep.erl` options) bounds one item, measured as
  `term_to_binary` (`mod_pubsub:publish_item/8`); the c2s listener's
  `max_stanza_size` (262144 in this repository's ejabberd.yml) bounds one
  stanza.
- The hook `pubsub_publish_item` runs after the item is stored
  (`mod_pubsub:publish_item/8`), `pubsub_delete_item` and
  `pubsub_delete_node` after theirs; a purge, an item evicted by a node's
  `max_items` (`node_flat:remove_extra_items/3`) and an item expired by
  `pubsub#item_expire` run none. No hook runs before an item is stored.

So the check sits on the router's `filter_packet` (global; for an iq set
to a local account's bare JID with a `<publish/>`), which every such
publish passes before `ejabberd_sm` hands it to `mod_pubsub`, and the
module keeps a ledger.

## The ledger and its consistency

A cache, never the truth: an ordered_set in Mnesia, `ram_copies` on every
node (Mnesia replicates it), one row per item
(`{{User, Server}, Node, ItemId}` → bytes), read as one account's range,
never as the whole table. It follows the hooks (a publish, a replaced id,
a retract, a deleted node, a removed account) and is rebuilt for an
account from `mod_pubsub`'s own storage — its node plugins, so Mnesia or
SQL alike — the first time the account publishes after a start, and again
whenever a publish would be refused (at most once in 10 s per account).
What changes without a hook (a purge, an expired item) only makes the
ledger larger than the truth, so a refusal is always decided on the
storage: an account is never refused for bytes it no longer has. An item
evicted at publish by the node's `max_items` is caught at once (the node
is read again when the ledger holds more of it than `max_items`), and the
refusal counts what the publish itself will evict (a new avatar under a
new id in a node of one item replaces the old one).

Consistency: per account, exact at the moment of a refusal; in a cluster,
eventually (the ledger's rows replicate as Mnesia dirty writes; the
storage the rebuild reads is the cluster's own). Two publishes of one
account at the same moment are each checked against the total before the
other's, so together they may pass the limit by at most one item each (an
item is at most the node's `max_payload_size`).

## Item counts

The quota bounds bytes; a node's `max_items` still evicts its oldest item
when it is full, silently. The another.im clients ask `pubsub#max_items`
`max` for the nodes that grow (bookmarks, the sync store's tiers, shared
items, read positions), which is `max_items_node`: this repository's
ejabberd.yml sets it to 10000 so that no such node evicts below the quota
(`unlimited` works too: the quota bounds the bytes). Nodes made with a
small `max_items` on purpose (the avatar's, OMEMO's device list) evict as
their owner asked.

## Upgrade and removal

Nothing to migrate: the ledger is built from the storage as accounts
publish. Accounts already past the limit keep everything; their publishes
that grow them are refused until they shrink. Removing the module from
ejabberd.yml removes the check; its two Mnesia tables
(`pep_quota_item`, `pep_quota_account`) are in RAM only and go with the
next restart.

The another.im client's sync store keeps its open tier within 4 MiB since
libtacky develop c775ea5bb (the verified and secret tiers 1 MiB each), which
fits under the 10 MiB.
