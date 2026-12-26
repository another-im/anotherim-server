/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/** One thread of a module's own with a bounded queue, for database work that must not hold Openfire's threads. */
public final class Worker {
    private static final Logger Log = LoggerFactory.getLogger(Worker.class);

    private final String name;
    private final ThreadPoolExecutor executor;

    public Worker(String name, int queue) {
        this.name = name;
        executor = new ThreadPoolExecutor(1, 1, 30, TimeUnit.SECONDS, new LinkedBlockingQueue<>(queue), r -> {
            Thread t = new Thread(r, "anotherim-" + name);
            t.setDaemon(true);
            return t;
        });
        executor.allowCoreThreadTimeOut(true);
    }

    /** Runs TASK later; false when the queue is full or the worker stopped, and the task is dropped. */
    public boolean submit(SqlTask task) {
        try {
            executor.execute(() -> {
                try {
                    task.run();
                } catch (Exception e) {
                    Log.warn("A task of {} failed", name, e);
                }
            });
            return true;
        } catch (RejectedExecutionException e) {
            Log.debug("A task of {} dropped", name);
            return false;
        }
    }

    /** Runs what is queued for up to two seconds, then drops the rest. */
    public void stop() {
        stop(2);
    }

    /** Runs what is queued for up to so many seconds, then drops the rest: how many tasks. */
    public int stop(int seconds) {
        executor.shutdown();
        try {
            return executor.awaitTermination(seconds, TimeUnit.SECONDS) ? 0 : executor.shutdownNow().size();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return executor.shutdownNow().size();
        }
    }

    /** What the worker runs. */
    public interface SqlTask {
        void run() throws Exception;
    }
}
