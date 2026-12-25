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
 * is counted again when that says a file does not fit (at most every ten seconds, and a hundredth of the time) or is
 * an hour old. An account has at most 200 slots not used yet. A slot asked for and
 * not answered yet is in no table: it is kept here until then, a minute at most.
 */
final class Accounting {
    interface Count {
        Uploads.Counted of(String owner) throws SQLException, IOException;
    }

    interface Given {
        void slot(String id, String owner, long size) throws SQLException;
    }

    interface Delete {
        Uploads.Deletion file(String owner, String id) throws SQLException, IOException;
    }

    private static final long SECOND = 1_000_000_000L;
    private static final long FRESH = 3600 * SECOND;
    private static final long PAUSE = 10 * SECOND;
    private static final long UNANSWERED = 60 * SECOND;
    private static final int REMEMBERED = 10_000;
    /** Slots an account may have open: each count goes through them all. */
    private static final int OPEN = 200;

    /** What there was at a time, and how long the count took. */
    private record Known(long bytes, int open, long at, long took) {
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

    enum Answer { YES, FULL, MANY }

    /** Whether OWNER may have a slot of SIZE; it is then expected to be answered. */
    Answer ask(String owner, String key, long size, long limit) throws SQLException, IOException {
        Account account = account(owner);
        synchronized (account) {
            long now = clock.getAsLong();
            account.asked.values().forEach(all -> all.removeIf(a -> now - a.at() > UNANSWERED));
            account.asked.values().removeIf(Deque::isEmpty);
            if (limit == Limits.NONE) {
                account.known = null; // not followed: counted when a limit comes
            } else {
                if (account.known == null || now - account.known.at() > FRESH) {
                    account.known = count(owner, account);
                }
                if (fits(account.known, size, limit) != Answer.YES && now - account.known.at() >= Math.max(PAUSE, 100 * account.known.took())) {
                    account.known = count(owner, account);
                }
                Answer answer = fits(account.known, size, limit);
                if (answer != Answer.YES) {
                    return answer;
                }
                account.known = new Known(account.known.bytes() + size, account.known.open() + 1, account.known.at(), account.known.took());
            }
            account.asked.computeIfAbsent(key, k -> new ArrayDeque<>()).add(new Asked(size, now));
            return Answer.YES;
        }
    }

    private static Answer fits(Known known, long size, long limit) {
        return known.bytes() + size > limit ? Answer.FULL : known.open() >= OPEN ? Answer.MANY : Answer.YES;
    }

    /**
     * Deletes the file ID of OWNER; its bytes are free at once, without another count. Both under the account's lock, so
     * that of two requests for one file one alone frees them, and no count comes between.
     */
    Uploads.Deleted delete(String owner, String id, Delete delete) throws SQLException, IOException {
        Account account = account(owner);
        synchronized (account) {
            Uploads.Deletion deletion = delete.file(owner, id);
            if (account.known != null && deletion.what() == Uploads.Deleted.DONE) {
                account.known = new Known(Math.max(account.known.bytes() - deletion.bytes(), 0), account.known.open(), account.known.at(),
                    account.known.took());
            }
            return deletion.what();
        }
    }

    private Known count(String owner, Account account) throws SQLException, IOException {
        long begun = clock.getAsLong();
        Uploads.Counted counted = count.of(owner);
        long bytes = account.asked.values().stream().flatMap(Deque::stream).mapToLong(Asked::size).sum();
        int open = account.asked.values().stream().mapToInt(Deque::size).sum();
        return new Known(counted.bytes() + bytes, counted.open() + open, begun, clock.getAsLong() - begun);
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
