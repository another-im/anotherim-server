# Patches of Openfire's core

Applied in order to the pinned commit (`openfire` in `../../upstream.txt`), each with a test of its own that runs in the image's
build. They are temporary: each is a change for Openfire itself and goes when the pinned commit has it.
`make image SERVER=openfire PATCHES=0` builds the image without them, and `tests/openfire.sh` on that image marks what
each one changes.

What each does, why, and its state upstream: its header, and
[docs/upstream.md](../../../docs/upstream.md).

A request to an account's bare address, a ping for one, is answered with a result, to a stranger from another server too, and
one to a name nobody has with an error, so he can learn whether a name is taken. Before `12` he could as well, by an answer or none.
The other two servers tell him the same by a message without text: `service-unavailable` for nobody, silence for an account.
