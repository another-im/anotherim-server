/*
 * Copyright (C) 2026 Paavel A.
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package im.another.openfire.server.push;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.PriorityQueue;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Consumer;
import java.util.function.Supplier;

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
                long now = System.currentTimeMillis();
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
    private final AtomicLong lost = new AtomicLong();
    private final AtomicLong saidAt = new AtomicLong();

    Lanes(Supplier<Decider> deciders, Supplier<Settings> settings) {
        this.settings = settings;
        for (int i = 0; i < LANES; i++) {
            lanes.add(new Lane(i, deciders.get()));
        }
    }

    void start() {
        clock.scheduleWithFixedDelay(() -> lanes.forEach(Lane::tick), TICK_MS, TICK_MS, TimeUnit.MILLISECONDS);
    }

    /** Runs a task now and then beside the lanes. */
    void every(Runnable task, long firstMinutes, long minutes) {
        clock.scheduleWithFixedDelay(() -> guarded(task), firstMinutes, minutes, TimeUnit.MINUTES);
    }

    private Lane of(String username) {
        return lanes.get(Math.floorMod(username.hashCode(), lanes.size()));
    }

    /** Has the account's Decider do something; false when its lane is full. */
    boolean submit(String username, Consumer<Decider> task) {
        Lane lane = of(username);
        boolean taken = lane.submit(() -> task.accept(lane.decider));
        if (!taken) {
            lost();
        }
        return taken;
    }

    /** The same, delay ms from now. */
    void later(String username, long delay, Consumer<Decider> task) {
        Lane lane = of(username);
        long due = System.currentTimeMillis() + delay;
        if (!lane.submit(() -> {
            if (lane.checks.size() < CHECKS) {
                lane.checks.add(new Check(due, () -> task.accept(lane.decider)));
            } else {
                lost();
            }
        })) {
            lost();
        }
    }

    private void lost() {
        lost.incrementAndGet();
        long now = System.currentTimeMillis();
        long said = saidAt.get();
        if (now - said > 60_000 && saidAt.compareAndSet(said, now)) {
            Log.warn("Too much to decide at once: {} stanzas were passed over", lost.getAndSet(0));
        }
    }

    private static void guarded(Runnable task) {
        try {
            task.run();
        } catch (RuntimeException | StackOverflowError e) {
            Log.error("A push decision failed", e);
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
