/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.slf4j.Logger;

import java.util.concurrent.atomic.AtomicLong;

/** What was passed over for want of room, said in the log once a minute, with how many. */
public final class Lost {
    private static final long EVERY = 60_000_000_000L;

    private final Logger log;
    private final String words;
    private final AtomicLong many = new AtomicLong();
    private final AtomicLong saidAt = new AtomicLong(System.nanoTime() - EVERY);

    /** @param words with {} for how many */
    public Lost(Logger log, String words) {
        this.log = log;
        this.words = words;
    }

    public void one() {
        many.incrementAndGet();
        long now = System.nanoTime();
        long said = saidAt.get();
        if (now - said >= EVERY && saidAt.compareAndSet(said, now)) {
            log.warn(words, many.getAndSet(0));
        }
    }
}
