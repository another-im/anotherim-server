# Patches of Openfire's core

Applied in order to the pinned commit (`OF_REF` in `../Dockerfile`), each with a test of its own that runs in the image's
build. They are temporary: each is a change for Openfire itself, and goes when the pinned commit has it.
`make image SERVER=openfire PATCHES=0` builds the image without them.
