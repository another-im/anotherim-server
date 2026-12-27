/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.Riddle;

import java.util.ArrayList;
import java.util.EnumMap;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;

/**
 * The challenges that are open: found by their id, for one answer, for Hashcash.LIFETIME_MS or Picture.LIFETIME_MS. A new one is always taken;
 * past a bound the oldest falls out, of its key (an address, an account, another server) or of the whole table. Each
 * kind has a table of its own, so that a flood of one takes no place of another. A registration's challenge is good on
 * any stream, since a client may ask for the form on one and send it on the next (Dino); its own stream keeps it too, so
 * that it can answer it after it fell out.
 */
public final class Challenges {
    public enum Kind { REGISTRATION, HERE, ELSEWHERE }

    static final int PER_KEY = 100;
    static final int PER_KIND = 5000;

    /**
     * An open challenge. HOLDER: who alone may answer it by XMPP; END is told once whether it was solved, false also
     * when its time is up or it fell out; both null for a registration's. ANSWERED: it has had its one answer, which a
     * registration's stream sees by it.
     */
    record Open(Kind kind, String key, Riddle challenge, String holder, Consumer<Boolean> end, AtomicBoolean answered) {
        Open(Kind kind, String key, Riddle challenge, String holder, Consumer<Boolean> end) {
            this(kind, key, challenge, holder, end, new AtomicBoolean());
        }
    }

    enum Result { SOLVED, WRONG, NOT_FOUND }

    private static final class Table {
        /** By id, the oldest first; all live equally long, so that is the order they end in too. */
        final LinkedHashMap<String, Open> open = new LinkedHashMap<>();
        final Map<String, Set<String>> byKey = new HashMap<>();
    }

    private final Map<Kind, Table> tables = new EnumMap<>(Kind.class);

    public Challenges() {
        for (Kind kind : Kind.values()) {
            tables.put(kind, new Table());
        }
    }

    /** A registration's, of the address KEY; what its stream keeps of it, for registered. */
    public Object registration(String key, Riddle challenge) {
        Open open = new Open(Kind.REGISTRATION, key, challenge, null, null);
        add(open);
        return open;
    }

    /** Whether SOLUTION solves the registration's challenge ID, KEPT by this stream or of any other: its one answer. */
    public boolean registered(Object kept, String id, String solution, long now) {
        Open open = kept instanceof Open own && own.challenge().id().equals(id) ? own : find(id, now);
        if (open == null || open.kind() != Kind.REGISTRATION || !open.answered().compareAndSet(false, true)) {
            return false;
        }
        remove(id);
        return open.challenge().solvedBy(solution, now);
    }

    void add(Open open) {
        List<Open> out = new ArrayList<>();
        synchronized (this) {
            Table table = tables.get(open.kind());
            Set<String> same = table.byKey.get(open.key());
            if (same != null && same.size() >= PER_KEY) {
                out.add(remove(same.iterator().next()));
            }
            if (table.open.size() >= PER_KIND) {
                out.add(remove(table.open.keySet().iterator().next()));
            }
            table.open.put(open.challenge().id(), open);
            table.byKey.computeIfAbsent(open.key(), k -> new LinkedHashSet<>()).add(open.challenge().id());
        }
        end(out);
    }

    private synchronized Open remove(String id) {
        for (Table table : tables.values()) {
            Open open = table.open.remove(id);
            if (open != null) {
                Set<String> same = table.byKey.get(open.key());
                same.remove(id);
                if (same.isEmpty()) {
                    table.byKey.remove(open.key());
                }
                return open;
            }
        }
        return null;
    }

    /** Takes a challenge away, nobody told: another one replaced it. */
    void drop(String id) {
        remove(id);
    }

    synchronized Open find(String id, long now) {
        for (Table table : tables.values()) {
            Open open = table.open.get(id);
            if (open != null) {
                return now < open.challenge().expiresAt() ? open : null;
            }
        }
        return null;
    }

    /** HOLDER's answer by XMPP; any answer uses the challenge up. ANSWERED runs before the one waiting is told. */
    Result answer(String id, String holder, String solution, long now, Consumer<Result> answered) {
        Open open = find(id, now);
        return open == null || open.holder() == null || !open.holder().equals(holder) ? tell(Result.NOT_FOUND, answered)
            : answer(id, solution, now, answered);
    }

    /** The answer of the web page, whoever has its address: the counter alone, or a picture's text. A registration's is not taken here. */
    Result page(String id, String sent, long now) {
        Open open = find(id, now);
        return open == null || open.end() == null ? Result.NOT_FOUND
            : answer(id, open.challenge() instanceof Picture ? sent : open.challenge().prefix() + sent, now, r -> { });
    }

    private Result answer(String id, String solution, long now, Consumer<Result> answered) {
        Open open = remove(id); // of two answers at once one finds it
        if (open == null) {
            return tell(Result.NOT_FOUND, answered);
        }
        boolean solved = open.challenge().solvedBy(solution, now);
        tell(solved ? Result.SOLVED : Result.WRONG, answered);
        open.end().accept(solved);
        return solved ? Result.SOLVED : Result.WRONG;
    }

    private static Result tell(Result result, Consumer<Result> answered) {
        answered.accept(result);
        return result;
    }

    /** Ends those whose time is up. */
    void expire(long now) {
        List<Open> out = new ArrayList<>();
        synchronized (this) {
            for (Table table : tables.values()) {
                while (!table.open.isEmpty()) {
                    Open first = table.open.values().iterator().next();
                    if (now < first.challenge().expiresAt()) {
                        break;
                    }
                    out.add(remove(first.challenge().id()));
                }
            }
        }
        end(out);
    }

    /** Outside the lock: the end sends stanzas. */
    private static void end(List<Open> out) {
        for (Open open : out) {
            if (open.end() != null) {
                open.end().accept(false);
            }
        }
    }

    synchronized int size(Kind kind) {
        return tables.get(kind).open.size();
    }
}
