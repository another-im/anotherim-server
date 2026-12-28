# mod_account_quota

One storage quota per account (bare JID) over what the server keeps for
it, so that a sudden rise in users or in what they keep cannot outgrow
the server's disk; and another over the files it sent by HTTP upload
(XEP-0363, `mod_http_upload`). Either limit is the option's or the
account's own, changed while ejabberd runs ("An account's own limits").
From "What counts" to "The policy" it is about the first.

```yaml
modules:
  mod_pubsub:                # PEP: the pep plugin, Mnesia or SQL
    plugins: [flat, pep]
    max_items_node: 10000    # see "Item counts" below
  mod_mam:
    db_type: sql             # the archive is measured and trimmed on SQL only
  mod_account_quota:
    limit: 134217728         # bytes, the default (128 MiB)
    access: all              # whose accounts are limited, the default
    cleanup_interval: 1h     # the default; infinity: by ejabberdctl only
    cleanup_batch: 500       # accounts one query of the cleanup measures
    delete_batch: 1000       # archived messages one query deletes at most
    uploads_limit: 1073741824  # bytes of files; the default: infinity, no limit
```

## What counts

Bytes of serialised XML, per account:

| part | what | measured as |
|---|---|---|
| `pep` | every item of every node on the account's bare JID (XEP-0163): the avatar, OMEMO, bookmarks, the sync store, sticker packs, saved GIFs and apps… | each item's payload, `fxml:element_to_binary/1`, from `mod_pubsub`'s node plugins (Mnesia or SQL) |
| `vcard` | the vCard (vcard-temp, with the avatar's `PHOTO`) | `mod_vcard:get_vcard/2` |
| `private` | private XML storage (XEP-0049) | `mod_private:get_data/2` |
| `offline` | the messages in the offline spool | the spool's stored elements (`read_message_headers`) |
| `mam` | the message archive (XEP-0313) | `mod_mam_sql`'s `archive` table: the database's own byte length of the `xml` column of the account's rows |

Item ids, node configuration, subscriptions, the roster and the database's
own overhead do not count. A room's archive (its rows are under
`room@service`) is the room's, not an account's.

## The policy: soft

**The archive is trimmed, nothing is refused for it.** Every
`cleanup_interval` (one hour by default), and on demand by ejabberdctl,
the cleanup measures each account that has an archive; an account whose
total passes `limit` loses its **oldest** archived messages until it is
within the limit again, or its archive is empty. The archive is the only
thing ever deleted: PEP (OMEMO bundles, the avatar…), the vCard, private
storage and the offline spool are never touched. Clients keep working as
before; the server only stops promising that the oldest history of an
account past its quota is still there.

**The person is told at 80 and at 95 per cent.** The same run sends an
ordinary message (type `chat`, English) from the host's own address when an
account's total has come to 80 or 95 per cent of its limit, the one that
holds for it: once for a mark, and again only after the total was five
points below it. The mark is in the table `quota_told` (Mnesia without
`default_db: sql`); it is changed from the value that was read, and the node
that changed it sends, so in a cluster too one message comes
(`mod_account_quota_told`).

**What cannot be trimmed is bounded where it grows.** The kept part — PEP
+ vCard + private storage — is checked at a PEP publish, the one write
that grows without a natural bound: a publish that would take the kept
part past `limit` is refused, before it is stored, with
`<resource-constraint/>` (type `wait`); nothing is evicted and nothing else
changes. A publish that does not grow the account (an item replaced by
one no larger) always passes, so a full account can still shrink. The
archive and the spool never cause a refusal, so an account is refused
only when it would be over with its archive emptied.

```xml
<iq type='error' id='p1'>
  <error type='wait'>
    <resource-constraint xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>
    <text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>The account's storage is full</text>
  </error>
</iq>
```

Decided and not done:

- **vCard and private storage sets are counted, not refused.** A vCard is
  one element, bounded by the c2s listener's `max_stanza_size` (262144
  here). Private storage (XEP-0049) could grow by namespaces; the
  another.im apps keep nothing there (bookmarks are in PEP), so it is
  counted in the kept part — it leaves PEP less room — and not checked.
- **The offline spool is counted, not trimmed.** It is bounded by
  `mod_offline`'s `max_user_offline_messages` (100, 5000 for the admin
  here), written by others and emptied as the account comes online; with
  `use_mam_for_storage` (this repository's ejabberd.yml) it holds little
  beside the archive. Its bytes count toward the total, so an account
  past the limit with a full spool loses that much more of its archive.
- **The archive on Mnesia** (`mod_mam` `db_type: mnesia`) is neither
  measured nor trimmed: `mam` is 0 there. SQLite, PostgreSQL and MySQL
  are spoken.

## Large PEP items (saved GIFs, apps)

Each item counts at its serialised size, however large, and a publish is
all or nothing. But one item cannot be larger than what ejabberd 26.09
lets through, and this module does not raise it:

- a node's `pubsub#max_payload_size` defaults to 250000 bytes
  (`?MAX_PAYLOAD_SIZE`, measured as `term_to_binary` in
  `mod_pubsub:publish_item/8`), and `mod_pubsub:decode_node_config/3`
  refuses any value above that same 250000: a client cannot raise it for
  its own node, the server only with a patch to `mod_pubsub`;
- the c2s listener's `max_stanza_size` (262144 in ejabberd.yml) bounds
  the publish stanza itself.

Kept as they are: raising both would let every session send stanzas of
that size, and the quota already bounds the account's total. A saved GIF
or app above ~240 KB is kept as several items (each counted), or uploaded
by HTTP with its reference in PEP. Two publishes of one account at the
same moment are each checked against the total before the other, so
together they may pass the limit by at most one item each (≤ 250000
bytes).

## Cost

- **The archive:** the cleanup reads the `archive` table's
  `(server_host, username, timestamp)` index in username order, a page of
  `cleanup_batch` accounts per query (`select username,
  sum(octet_length(xml)) … where username > $last group by username order
  by username limit N`); on PostgreSQL `octet_length` of a TOASTed value
  is read from its header, without fetching or decompressing it. The
  oldest rows of an account past the limit are the start of its range of
  that index: a page of `delete_batch` `(timestamp, bytes)`, then one
  `delete … where username = $u and timestamp <= $t`, until enough is
  freed. The commands measure one account by one aggregate.
- **The rest:** for each account with an archive, its PEP, vCard, private
  storage and spool are read once per cleanup.
- **A publish:** the RAM ledger alone, as long as it fits.

In a cluster the timer's cleanup runs on one node (the least of the
cluster's node names); the commands run where they are called.

## ejabberdctl

```
$ ejabberdctl account_quota_usage alice example.com
pep	52311
vcard	10480
private	0
offline	0
mam	140112093
total	140174884
limit	134217728
$ ejabberdctl account_quota_cleanup_account alice example.com
alice@example.com: 1312 archived messages (5957156 bytes) deleted
$ ejabberdctl account_quota_cleanup
3 accounts trimmed: 4810 archived messages (21043118 bytes) deleted
```

`account_quota_cleanup` runs over every host the module runs on; the
admin API has the same three commands.

## What ejabberd offers (26.09) and why a module

- `mod_pubsub` `max_items_node` (default 1000, `?MAXITEMS` in
  `include/pubsub.hrl`) counts items per node, not bytes; a node's
  `pubsub#max_payload_size` bounds one item (above); no hook runs before
  an item is stored (`pubsub_publish_item` runs after it), and a purge, an
  item evicted by `max_items` (`node_flat:remove_extra_items/3`) or one
  expired by `pubsub#item_expire` run none.
- `mod_mam` trims by age only (`ejabberdctl delete_old_mam_messages`,
  for the whole server), not per account by size.
- `mod_offline` bounds the spool by count (`max_user_offline_messages`).

So the PEP check sits on the router's `filter_packet` (global; an iq set
to a local account's bare JID with a `<publish/>`, from its sessions or a
component privileged for it, XEP-0356), which every such publish passes
before `ejabberd_sm` hands it to `mod_pubsub`; the server's own modules'
publishes (`mod_pubsub:publish_item/6,8` called in Erlang) are counted but
not checked.

## The ledger and its consistency

A cache of PEP, never the truth: an ordered_set in Mnesia, `ram_copies`
on every node, one row per item (`{{User, Server}, Node, ItemId}` →
bytes), read as one account's range. It follows the hooks (a publish, a
replaced id, a retract, a deleted node, a removed account) and is rebuilt
for an account from `mod_pubsub`'s storage — with the account's vCard and
private storage read again — the first time the account publishes after
a start, and again whenever a publish would be refused (at most once in
10 s per account). What changes without a hook (a purge, an expired item)
only makes the ledger larger than the truth, so a refusal is decided on
the storage. An item evicted at publish by the node's `max_items` is
caught at once, and the refusal counts what the publish itself will evict
(a new avatar under a new id in a node of one item replaces the old one).
The cleanup reads the storage itself, not the ledger.

## Item counts

The quota bounds bytes; a node's `max_items` still evicts its oldest item
when it is full, silently. The another.im clients ask `pubsub#max_items`
`max` for the nodes that grow (bookmarks, the sync store's tiers, shared
items, read positions, saved items), which is `max_items_node`: this
repository's ejabberd.yml sets it to 10000 so that no such node evicts
below the quota (`unlimited` works too). Nodes made with a small
`max_items` on purpose (the avatar's, OMEMO's device list) evict as their
owner asked. The apps' saved GIFs and apps are many data items (≤ 72 KB
each) in one node per audience: at 128 MiB that is up to ~1800 items in
one node, so `max_items_node` must stay at 10000 (or `unlimited`)
wherever this module runs — an ejabberd of your own needs
that line in its own ejabberd.yml too. Those items count like any other.

## Files (HTTP upload)

A slot for a file that would take the account past `uploads_limit` is
refused, by `mod_http_upload`'s hook, with XEP-0363's
`<resource-constraint/>` (type `wait`) and the text "Your storage for files
on this server is full (1 GiB)"; a limit of 0 refuses all, `<forbidden/>`.
No file is ever deleted but by `account_quota_files_delete`, or by who
uploaded it, on an ejabberd with our patch `16-http-upload-delete` and
its option `allow_delete`; what it took is free at once.

Counted is what is stored, read from the account's directory under
`docroot` (files from before the module too), and each slot not used yet at
its full size, for as long as it can be used. On an ejabberd without our
patch `15-http-upload-slot-timeout` that is five hours; with it,
`slot_timeout` of `mod_http_upload`. A long upload counts whole until it is
done. The directory is read at an account's first slot after a start, once
an hour, and before a refusal (at most every ten seconds); between that a
row in Mnesia (RAM, on every node) follows the slots. Slots of an account
are given one at a time across the cluster. An
account has at most 200 slots not used yet. With more domains it may ask
the upload service of any: it has its own domain's limit, and one sum over
all of them. Uploaders that are no accounts
(gateways) have no limit; whose their directories are is written down
(`upload_owner`), for the list.

### With other programs that keep files of the accounts

`board: /board` names a directory where they tell each other how many bytes each has of
an account; the limit is then one for all of them, and the refusal names the parts.
`src/mod_account_quota_board.erl` says what lies there and what of it is believed.
Without the directory, or with no program in it, nothing changes.

## An account's own limits

```
$ ejabberdctl account_quota_get alice example.com
{"account":"alice@example.com","files":{"limit":1073741824,"own":false,"used":52311},"messages":{"limit":134217728,"own":false,"used":10480},"uploads":{"limit":1073741824,"own":false,"used":52311}}
$ ejabberdctl account_quota_set alice example.com files 5G no
$ ejabberdctl account_quota_reset alice example.com files no
$ ejabberdctl account_quota_list example.com
$ ejabberdctl account_quota_files alice example.com
$ ejabberdctl account_quota_files_delete alice example.com 365 no
```

`files` or `messages` (`uploads` is what `files` was called before: understood,
and in the JSON beside it, until 2027.02), `all` for a reset of both; a size such as `500M` or `5G`, a number of bytes,
or `unlimited` (`null` in the JSON). The last word: `yes` sets a limit on
messages under what is kept, which deletes the oldest at the next cleanup,
and deletes the files older than so many days; `no` refuses the first and
counts the second. The admin API has the same commands; each answers the
JSON as a string. The limits are in the table `account_limit` with
`default_db: sql` on PostgreSQL or SQLite, else in Mnesia on disk; they go
with the account. An account the `access` rule leaves free has no limit on
messages whatever was set, and a limit on files as any other.

When the tables cannot be made at the start (PostgreSQL away, or a user
that may not create tables), ejabberd starts and logs it: no account has a
limit of its own and no archive is trimmed until they can; it is tried
again hourly (`cleanup_interval`) and by `account_quota_set`.

With `jid_in_url: node` in `mod_http_upload` names that differ in signs
only, and accounts of domains with one `docroot`, share a directory: they
share its count too, and `account_quota_files_delete` deletes nothing there.

## Upgrade and removal

On an ejabberd of your own ([docs/ejabberd.md](../../../docs/ejabberd.md)), in
`/opt/ejabberd/conf/ejabberd.yml` under `modules`:

```yaml
  mod_pubsub:
    max_items_node: 10000    # beside its other options
  mod_account_quota:
    limit: 134217728
```

then restart ejabberd, on each node (`ejabberdctl reload_config` for a change
of the options of a running module). With
`mod_mam` on SQL the archive is trimmed; on Mnesia it is not counted.

Nothing to migrate: the ledger is built from the storage as accounts
publish. An account already past the limit loses its oldest history at
the first cleanup after the module starts (one `cleanup_interval` later;
`ejabberdctl account_quota_cleanup` for at once); if it is still past it
with its archive empty, its publishes that grow it are refused until it
shrinks. Removing the module from ejabberd.yml removes the check and the
cleanup; its two Mnesia tables (`account_quota_item`,
`account_quota_account`) are in RAM only and go with the next restart.
It replaces `mod_pep_quota` (never released), whose PEP check it keeps.
