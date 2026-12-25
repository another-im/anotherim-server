/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.quota;

import java.io.IOException;
import java.sql.SQLException;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.function.LongSupplier;

/**
 * Whether a slot fits, one at a time for each account.
 *
 * What an account had when it was last counted is remembered with the slots asked for since, never less than the truth; it
 * is counted again when that says a file does not fit (at most every ten seconds) or is an hour old. A slot asked for and
 * not answered yet is in no table: it is kept here until then, a minute at most.
 */
final class Accounting {
    interface Count {
        long of(String owner) throws SQLException, IOException;
    }

    interface Given {
        void slot(String id, String owner, long size) throws SQLException;
    }

    private static final long SECOND = 1_000_000_000L;
    private static final long FRESH = 3600 * SECOND;
    private static final long PAUSE = 10 * SECOND;
    private static final long UNANSWERED = 60 * SECOND;
    private static final int REMEMBERED = 10_000;

    private record Known(long bytes, long at) {
    }

    private record Asked(long size, long at) {
    }

    /** An account in hand: its lock, and what it asked for by the request's sender and id. */
    private static final class Account {
        private Known known;
        private final Map<String, Deque<Asked>> asked = new HashMap<>();
    }

    private final Count count;
    private final Given given;
    private final LongSupplier clock;
    private final Map<String, Account> accounts = new LinkedHashMap<>(16, 0.75f, true) {
        @Override
        protected boolean removeEldestEntry(Map.Entry<String, Account> eldest) {
            return size() > REMEMBERED;
        }
    };

    Accounting(Count count, Given given, LongSupplier clock) {
        this.count = count;
        this.given = given;
        this.clock = clock;
    }

    private Account account(String owner) {
        synchronized (accounts) {
            return accounts.computeIfAbsent(owner, o -> new Account());
        }
    }

    /** Whether OWNER may have a slot of SIZE; it is then expected to be answered. */
    boolean ask(String owner, String key, long size, long limit) throws SQLException, IOException {
        Account account = account(owner);
        synchronized (account) {
            long now = clock.getAsLong();
            account.asked.values().forEach(all -> all.removeIf(a -> now - a.at() > UNANSWERED));
            account.asked.values().removeIf(Deque::isEmpty);
            if (limit == Limits.NONE) {
                account.known = null; // not followed: counted when a limit comes
            } else {
                if (account.known == null || now - account.known.at() > FRESH) {
                    account.known = count(owner, account, now);
                }
                if (account.known.bytes() + size > limit && now - account.known.at() >= PAUSE) {
                    account.known = count(owner, account, now);
                }
                if (account.known.bytes() + size > limit) {
                    return false;
                }
                account.known = new Known(account.known.bytes() + size, account.known.at());
            }
            account.asked.computeIfAbsent(key, k -> new ArrayDeque<>()).add(new Asked(size, now));
            return true;
        }
    }

    /** Files of OWNER were deleted: what it has is counted at the next slot. */
    void deleted(String owner) {
        Account account = account(owner);
        synchronized (account) {
            account.known = null;
        }
    }

    private Known count(String owner, Account account, long now) throws SQLException, IOException {
        long open = account.asked.values().stream().flatMap(Deque::stream).mapToLong(Asked::size).sum();
        return new Known(count.of(owner) + open, now);
    }

    /** The plugin's answer to it: the slot ID, or null for none. */
    void answer(String owner, String key, String id) throws SQLException {
        Account account = account(owner);
        synchronized (account) {
            Deque<Asked> asked = account.asked.get(key);
            Asked first = asked == null ? null : asked.poll();
            if (id != null) {
                given.slot(id, owner, first == null ? 0 : first.size());
            }
        }
    }
}
