/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import java.util.function.LongSupplier;

/** The computer's clock in ms, but one that goes on from where it was when that is set back: what is compared here. */
final class Clock {
    private final LongSupplier wall;
    private long ahead;
    private long last;

    Clock(LongSupplier wall) {
        this.wall = wall;
        last = wall.getAsLong();
    }

    synchronized long now() {
        long now = wall.getAsLong();
        ahead = Math.max(ahead, last - now);
        last = now + ahead;
        return last;
    }
}
