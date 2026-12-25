/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.PriorityQueue;
import java.util.Set;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;
import java.util.stream.Collectors;

/**
 * The module's threads: a few lanes, each one thread with a bounded queue
 * and a Decider, an account always on the same one, so its stanzas are
 * decided in order and nothing is locked. Openfire's threads only add to the
 * queues; what does not fit is dropped, and said once a minute.
 */
final class Lanes {
    private static final Logger Log = LoggerFactory.getLogger(Lanes.class);
    private static final int LANES = 4;
    private static final int QUEUE = 2000;
    private static final int CHECKS = 2500;
    private static final long TICK_MS = 250;

    private record Check(long due, Runnable run) {
    }

    private final class Lane {
        final Decider decider;
        final ThreadPoolExecutor thread;
        final AtomicBoolean ticking = new AtomicBoolean();
        /** Of the lane's thread alone. */
        final PriorityQueue<Check> checks = new PriorityQueue<>(Comparator.comparingLong(Check::due));

        Lane(int n, Decider decider) {
            this.decider = decider;
            thread = new ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS, new ArrayBlockingQueue<>(QUEUE), task -> {
                Thread t = new Thread(task, "anotherim-push-" + n);
                t.setDaemon(true);
                return t;
            });
        }

        boolean submit(Runnable task) {
            try {
                thread.execute(() -> guarded(task));
                return true;
            } catch (RejectedExecutionException e) {
                return false;
            }
        }

        void tick() {
            if (ticking.compareAndSet(false, true) && !submit(() -> {
                ticking.set(false);
                decider.settings(settings.get());
                long now = clockMs();
                while (!checks.isEmpty() && checks.peek().due <= now) {
                    guarded(checks.poll().run);
                }
                decider.tick();
            })) {
                ticking.set(false);
            }
        }
    }

    private final List<Lane> lanes = new ArrayList<>();
    private final Supplier<Settings> settings;
    private final ScheduledExecutorService clock = Executors.newSingleThreadScheduledExecutor(task -> {
        Thread t = new Thread(task, "anotherim-push-clock");
        t.setDaemon(true);
        return t;
    });
    private final Lost lost = new Lost(Log, "Too much to decide at once: {} stanzas were passed over");

    Lanes(Supplier<Decider> deciders, Supplier<Settings> settings) {
        this.settings = settings;
        for (int i = 0; i < LANES; i++) {
            lanes.add(new Lane(i, deciders.get()));
        }
    }

    void start() {
        clock.scheduleWithFixedDelay(() -> lanes.forEach(lane -> guarded(lane::tick)), TICK_MS, TICK_MS, TimeUnit.MILLISECONDS);
    }

    /** Runs a task now and then beside the lanes. */
    void every(Runnable task, long seconds) {
        clock.scheduleWithFixedDelay(() -> guarded(task), seconds, seconds, TimeUnit.SECONDS);
    }

    private Lane of(String username) {
        return lanes.get(Math.floorMod(username.hashCode(), lanes.size()));
    }

    /** Has the account's Decider do something; false when its lane is full. */
    boolean submit(String username, Consumer<Decider> task) {
        Lane lane = of(username);
        boolean taken = lane.submit(() -> task.accept(lane.decider));
        if (!taken) {
            lost.one();
        }
        return taken;
    }

    /**
     * Has each account's Decider do something with what is the account's of a set, in one task a lane. The set may be a
     * live one: it is sorted out on the lanes, the caller's thread only finds out which of them it concerns.
     */
    <T> void each(Collection<T> all, Function<T, String> username, Task<T> task) {
        Set<Lane> concerned = new HashSet<>();
        for (T t : all) {
            if (concerned.add(of(username.apply(t))) && concerned.size() == lanes.size()) {
                break;
            }
        }
        for (Lane lane : concerned) {
            if (!lane.submit(() -> {
                Map<String, List<T>> own = new HashMap<>();
                for (T t : all) {
                    String user = username.apply(t);
                    if (of(user) == lane) {
                        own.computeIfAbsent(user, u -> new ArrayList<>()).add(t);
                    }
                }
                own.forEach((user, its) -> guarded(() -> task.run(lane.decider, user, its)));
            })) {
                lost.one();
            }
        }
    }

    interface Task<T> {
        void run(Decider decider, String username, List<T> its);
    }

    /** Has the account's Decider do something delay ms from now. */
    void later(String username, long delay, Consumer<Decider> task) {
        Lane lane = of(username);
        long due = clockMs() + delay;
        if (!lane.submit(() -> {
            if (lane.checks.size() < CHECKS) {
                lane.checks.add(new Check(due, () -> task.accept(lane.decider)));
            } else {
                lost.one();
            }
        })) {
            lost.one();
        }
    }

    /** Not the time of day: that may be set back. */
    private static long clockMs() {
        return System.nanoTime() / 1_000_000;
    }

    /** What was thrown and where, for the log: not its message, nor its cause's, which may quote a stanza. */
    static String where(Throwable e) {
        return e.getClass().getName() + Arrays.stream(e.getStackTrace()).limit(8).map(f -> " at " + f).collect(Collectors.joining());
    }

    static void guarded(Runnable task) {
        try {
            task.run();
        } catch (Exception | Error e) { // whatever it is: a clock's task that throws is never run again
            Log.error("A push decision failed: {}", where(e));
        }
    }

    void stop() {
        clock.shutdownNow();
        lanes.forEach(l -> l.thread.shutdownNow());
        for (Lane lane : lanes) {
            try {
                if (!lane.thread.awaitTermination(2, TimeUnit.SECONDS)) {
                    Log.warn("A lane still runs");
                }
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                return;
            }
        }
    }
}
