#!/bin/sh
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# fetch.sh DIR REPOSITORY TAG COMMIT: a tag's tree, which must be that commit.
set -eu
git -c advice.detachedHead=false clone -q --depth 1 -b "$3" "$2" "$1"
got=$(git -C "$1" rev-parse HEAD)
[ "$got" = "$4" ] || { echo "$2 $3 is $got, not $4" >&2; exit 1; }
# for whoever has the image alone: where its sources are
echo "$1 $3: $2, commit $4" >> /sources
