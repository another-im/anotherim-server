# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

# mod_jingle, built against an installed FreeSWITCH (pkg-config freeswitch) and libstrophe.
#
#   make            mod_jingle.so
#   make install    into FreeSWITCH's modules directory
#   make test       the unit tests under ASan and UBSan; no FreeSWITCH needed
CFLAGS  ?= -O2 -g
WARN     = -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers
HARDEN   = -fstack-protector-strong -D_FORTIFY_SOURCE=2 -Wl,-z,relro,-z,now
FS       = $(shell pkg-config --cflags freeswitch)
MODDIR   = $(shell pkg-config --variable=modulesdir freeswitch)
SAN      = -std=gnu11 -g -O1 $(WARN) -Werror -fsanitize=address,undefined -fno-sanitize-recover=all

mod_jingle.so: src/*.c src/*.h
	$(CC) -std=gnu11 -shared -fPIC $(WARN) $(CFLAGS) $(HARDEN) $(FS) -o $@ src/*.c $(shell pkg-config --libs freeswitch) -lstrophe -lcrypto

install: mod_jingle.so
	install -m 755 mod_jingle.so $(DESTDIR)$(MODDIR)/

test:
	$(CC) $(SAN) -o /tmp/test_people tests/test_people.c src/people.c -lpthread && /tmp/test_people
	$(CC) $(SAN) -o /tmp/test_jingle_sdp tests/test_jingle_sdp.c src/jingle_sdp.c -lstrophe && /tmp/test_jingle_sdp
	$(CC) $(SAN) -o /tmp/test_trunk tests/test_trunk.c src/trunk.c && /tmp/test_trunk

.PHONY: install test
