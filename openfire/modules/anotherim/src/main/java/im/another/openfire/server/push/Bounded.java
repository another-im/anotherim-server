/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * A map that holds so many entries for so long and drops the one used
 * longest ago. For one thread. Its keys are short whatever a sender chose.
 */
final class Bounded<V> {
    private record Entry<V>(V value, long until) {
    }

    private static final int KEY_MAX = 160;

    private final long life;
    private final LinkedHashMap<String, Entry<V>> map;

    Bounded(int max, long lifeMs) {
        life = lifeMs;
        map = new LinkedHashMap<>(16, 0.75f, true) {
            @Override
            protected boolean removeEldestEntry(Map.Entry<String, Bounded.Entry<V>> eldest) {
                return size() > max;
            }
        };
    }

    V get(String key, long now) {
        Entry<V> e = map.get(key);
        if (e == null) {
            return null;
        }
        if (e.until <= now) {
            map.remove(key);
            return null;
        }
        return e.value;
    }

    void put(String key, V value, long now) {
        map.put(key, new Entry<>(value, now + life));
    }

    V remove(String key, long now) {
        Entry<V> e = map.remove(key);
        return e == null || e.until <= now ? null : e.value;
    }

    /** All of a first part; a key by its hash stays for its time. */
    void forget(String first) {
        map.keySet().removeIf(key -> key.startsWith(first + "\0"));
    }

    int size() {
        return map.size();
    }

    /** The parts as one key; a long one by its hash. */
    static String key(String... parts) {
        String key = String.join("\0", parts);
        return key.length() <= KEY_MAX ? key : "#" + hash(key);
    }

    static String hash(String text) {
        try {
            byte[] sum = MessageDigest.getInstance("SHA-256").digest(text.getBytes(StandardCharsets.UTF_8));
            return Base64.getUrlEncoder().withoutPadding().encodeToString(sum).substring(0, 27);
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}
