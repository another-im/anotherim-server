/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import java.util.ArrayDeque;
import java.util.HashMap;
import java.util.Map;

/**
 * At most so many events per key within any stretch of time as long as the window. At most {@code capacity} keys are
 * kept: past it a new key is refused until windows end, so that a flood of addresses neither grows memory nor frees
 * the addresses already counted.
 */
public final class RateLimit {
    private static final class Window {
        /** When each event was, the oldest first. */
        final ArrayDeque<Long> events = new ArrayDeque<>();
        /** When the last of them is out of the window. */
        long ends;

        void add(long windowMs, long now) {
            events.add(now);
            ends = now + windowMs;
        }

        void forget(long windowMs, long now) {
            while (!events.isEmpty() && now - events.peek() >= windowMs) {
                events.remove();
            }
        }
    }

    private final int capacity;
    private final Map<String, Window> windows = new HashMap<>();
    private long nextPrune;

    public RateLimit(int capacity) {
        this.capacity = capacity;
    }

    /** Counts an event of KEY now; false when it is one too many (and is not counted). MAX or WINDOW 0: no limit. */
    public synchronized boolean acquire(String key, int max, long windowMs, long now) {
        if (max <= 0 || windowMs <= 0) {
            return true;
        }
        Window w = windows.get(key);
        if (w == null || w.ends - now <= 0) {
            if (w == null && windows.size() >= capacity) {
                prune(now);
                if (windows.size() >= capacity) {
                    return false;
                }
            }
            w = new Window();
            windows.put(key, w);
        }
        w.forget(windowMs, now);
        if (w.events.size() >= max) {
            return false;
        }
        w.add(windowMs, now);
        return true;
    }

    /**
     * Counts an event of KEY that no limit held back. WINDOW 0: no limit, nothing is kept; and
     * nothing for a new key when there is no room.
     */
    public synchronized void note(String key, long windowMs, long now) {
        if (windowMs <= 0) {
            return;
        }
        Window w = windows.get(key);
        if (w == null || w.ends - now <= 0) {
            if (w == null && windows.size() >= capacity) {
                prune(now);
                if (windows.size() >= capacity) {
                    return;
                }
            }
            w = new Window();
            windows.put(key, w);
        }
        w.forget(windowMs, now);
        w.add(windowMs, now);
    }

    /** Takes back an event that came to nothing. */
    public synchronized void release(String key) {
        Window w = windows.get(key);
        if (w != null) {
            w.events.pollLast();
            if (w.events.isEmpty()) {
                windows.remove(key);
            }
        }
    }

    /** Drops the ended windows, a full pass at most once a second. */
    private void prune(long now) {
        if (nextPrune == 0 || nextPrune - now <= 0) {
            nextPrune = now + 1000;
            windows.values().removeIf(w -> w.ends - now <= 0);
        }
    }

    synchronized int size() {
        return windows.size();
    }
}
