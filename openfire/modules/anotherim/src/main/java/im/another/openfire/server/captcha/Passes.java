/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Who solved a room's challenge is not asked again there for an hour, counted anew from when they leave it, by bare
 * address, as ejabberd's captcha_grace_period. A moderator's kick takes the pass away. In memory, at most CAPACITY: past
 * it the ones that end first go.
 */
final class Passes {
    static final long GRACE_MS = 3_600_000;
    static final int CAPACITY = 10_000;
    /** How long after a kick the occupant's leaving gives no new pass: it follows at once. */
    private static final long KICKED_MS = 10_000;

    private record Key(String room, String user) {
    }

    /** When each ends. All last equally long and one renewed goes to the end: the first ends first. */
    private final LinkedHashMap<Key, Long> passes = new LinkedHashMap<>();
    private final LinkedHashMap<Key, Long> kicked = new LinkedHashMap<>();

    synchronized boolean has(String room, String user, long now) {
        Long ends = passes.get(new Key(room, user));
        return ends != null && now < ends;
    }

    synchronized void solved(String room, String user, long now) {
        kicked.remove(new Key(room, user));
        put(passes, new Key(room, user), now + GRACE_MS, now);
    }

    synchronized void left(String room, String user, long now) {
        Long until = kicked.get(new Key(room, user));
        if (until == null || now >= until) {
            put(passes, new Key(room, user), now + GRACE_MS, now);
        }
    }

    synchronized void kicked(String room, String user, long now) {
        passes.remove(new Key(room, user));
        put(kicked, new Key(room, user), now + KICKED_MS, now);
    }

    /** The room is gone, or another has its name now. */
    synchronized void forget(String room) {
        passes.keySet().removeIf(k -> k.room().equals(room));
    }

    private static void put(LinkedHashMap<Key, Long> map, Key key, long ends, long now) {
        map.remove(key);
        for (Iterator<Map.Entry<Key, Long>> i = map.entrySet().iterator(); i.hasNext();) {
            if (i.next().getValue() > now && map.size() < CAPACITY) {
                break;
            }
            i.remove();
        }
        map.put(key, ends);
    }

    synchronized int size() {
        return passes.size();
    }
}
