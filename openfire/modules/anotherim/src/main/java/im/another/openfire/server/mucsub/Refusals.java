/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.function.LongSupplier;

/**
 * Followers of other servers whose accounts are gone. Their server says of a line that nobody took it; of one that was
 * taken nobody says anything. So days are counted on which some were refused and (nearly) none was not, one after the
 * other: an answer may be on its way. In memory: a restart begins anew.
 */
final class Refusals {
    static final long DAY = 86_400_000L;
    static final int DAYS = 7;
    private static final int MOST = 10_000;

    private static final class Tally {
        long from;
        int sent;
        int failed;
        int days;
    }

    private final Map<String, Tally> tallies = new LinkedHashMap<>() {
        @Override
        protected boolean removeEldestEntry(Map.Entry<String, Tally> eldest) {
            return size() > MOST;
        }
    };
    private final LongSupplier clock;

    Refusals(LongSupplier clock) {
        this.clock = clock;
    }

    private static String key(String room, String person) {
        return room + "\n" + person;
    }

    /** A line goes to PERSON; false when he is gone. */
    synchronized boolean isThere(String room, String person) {
        String key = key(room, person);
        Tally t = tallies.get(key);
        if (t == null) {
            return true;
        }
        long now = clock.getAsLong();
        if (now - t.from >= DAY) {
            if (t.failed == 0 || t.sent - t.failed > Math.max(1, t.sent / 10)) {
                tallies.remove(key);
                return true;
            }
            t.from = now;
            t.sent = 0;
            t.failed = 0;
            if (++t.days >= DAYS) {
                tallies.remove(key);
                return false;
            }
        }
        t.sent++;
        return true;
    }

    synchronized void refused(String room, String person) {
        tallies.computeIfAbsent(key(room, person), k -> {
            Tally t = new Tally();
            t.from = clock.getAsLong();
            t.sent = 1;
            return t;
        }).failed++;
    }
}
