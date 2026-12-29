/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.Arrays;
import java.util.List;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;
import java.util.function.Supplier;
import java.util.stream.Collectors;
import java.util.stream.IntStream;

/**
 * The plugin's threads: a few lanes, each one thread with a bounded queue and a Decider, an account always on the same one,
 * so its stanzas are decided in order and nothing is locked. Openfire's threads only add to the queues; what does not fit is
 * dropped, and said once a minute.
 */
final class Lanes {
    private static final Logger Log = LoggerFactory.getLogger(Lanes.class);
    private static final int LANES = 4;
    private static final int QUEUE = 4500;
    private static final long TICK_MS = 250;

    private record Lane(Decider decider, ScheduledThreadPoolExecutor thread) {
    }

    private final List<Lane> lanes;
    private final Supplier<Settings> settings;
    /** For what is done now and then beside the lanes. */
    private final ScheduledThreadPoolExecutor clock = thread("clock");
    private final Lost lost = new Lost(Log, "Too much to decide at once: {} stanzas were passed over");

    Lanes(Supplier<Decider> deciders, Supplier<Settings> settings) {
        this.settings = settings;
        lanes = IntStream.range(0, LANES).mapToObj(i -> new Lane(deciders.get(), thread(String.valueOf(i)))).toList();
        lanes.forEach(lane -> lane.decider.settings(settings.get()));
    }

    private static ScheduledThreadPoolExecutor thread(String name) {
        return new ScheduledThreadPoolExecutor(1, task -> {
            Thread t = new Thread(task, "devicepush-" + name);
            t.setDaemon(true);
            return t;
        }, new ScheduledThreadPoolExecutor.DiscardPolicy());
    }

    void start() {
        lanes.forEach(lane -> lane.thread.scheduleWithFixedDelay(() -> guarded(() -> {
            lane.decider.settings(settings.get());
            lane.decider.tick();
        }), TICK_MS, TICK_MS, TimeUnit.MILLISECONDS));
    }

    void every(Runnable task, long seconds) {
        clock.scheduleWithFixedDelay(() -> guarded(task), seconds, seconds, TimeUnit.SECONDS);
    }

    /** Has the account's Decider do something; false when its lane is full, or stopped. */
    boolean submit(String username, Consumer<Decider> task) {
        return later(username, 0, task);
    }

    /** Has the account's Decider do something delay ms from now. */
    boolean later(String username, long delay, Consumer<Decider> task) {
        Lane lane = lanes.get(Math.floorMod(username.hashCode(), LANES));
        if (lane.thread.getQueue().size() >= QUEUE) {
            lost.one();
            return false;
        }
        lane.thread.schedule(() -> guarded(() -> task.accept(lane.decider)), delay, TimeUnit.MILLISECONDS);
        return !lane.thread.isShutdown();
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
        lanes.forEach(lane -> lane.thread.shutdownNow());
        try {
            for (Lane lane : lanes) {
                if (!lane.thread.awaitTermination(2, TimeUnit.SECONDS)) {
                    Log.warn("A lane still runs");
                }
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
