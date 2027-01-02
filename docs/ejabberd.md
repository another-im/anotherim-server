# ejabberd: patches and modules

The image is ejabberd 26.12, built from source, with our patches and seven
modules of ours. We ship source code and container images, no packages.

## Our modules

Each is a folder of `ejabberd/modules/`.

| module | what it does |
|---|---|
| `mod_apush` | what a phone is rung for, sealed to it |
| `mod_account_quota` | the limits on an account's messages and files, for everybody or for one |
| `mod_message_bounds` | a limit on the size and structure of a message |
| `mod_registration` | who may register in an app: `REGISTRATION` |
| `mod_client_access` | the user's devices, listed and ended (XEP-0494) |
| `mod_guests` | what an anonymous guest may do |
| `mod_tombstones` | a deleted name is never registered again |

## On an ejabberd of your own

`make modules OUT=<folder>` lays our modules out as source, with a README: which
ejabberd they are made for and where they go. ejabberd builds each itself
(`ejabberdctl module_install`). No patch is needed: each is tested by itself on
ProcessOne's own container of ejabberd 26.12, with Mnesia, SQLite and PostgreSQL
(`make test-ejabberd-alone`), and has a README with its options and what it needs.
We run them in our image alone, and give no support elsewhere. Our patches are in
the image alone.

## The patches

What each of them changes, why, and where it stands upstream:
[upstream.md](upstream.md#what-we-change). How a newer ejabberd is taken is
[there](upstream.md#when-upstream-moves) too.

With `privilege-nodes`, `mod_privilege` can name the PEP nodes a component may
use (`nodes`) in place of all of them. The image's Telegram gateway gets the
bookmarks, the Delta Chat one also the OpenPGP public keys. Neither can change
OMEMO device lists, nor send a made-up notice of a change as a user; with a
grant of all of pubsub, or none of single nodes, a component can send such
notices. The same `nodes` work for pubsub#owner: there a component can only read
a node's options and raise its max_items to "max" or set persist_items. The
Telegram gateway gets that for the bookmarks. In an `ejabberd.yml` of your own nothing changes until you write it so.
After such a change the gateway has to connect anew: `reload_config` alone
leaves it the rights it had.
