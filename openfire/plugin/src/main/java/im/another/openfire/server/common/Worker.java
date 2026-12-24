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
        executor.shutdown();
        try {
            if (!executor.awaitTermination(2, TimeUnit.SECONDS)) {
                executor.shutdownNow();
            }
        } catch (InterruptedException e) {
            executor.shutdownNow();
            Thread.currentThread().interrupt();
        }
    }

    /** What the worker runs. */
    public interface SqlTask {
        void run() throws Exception;
    }
}
