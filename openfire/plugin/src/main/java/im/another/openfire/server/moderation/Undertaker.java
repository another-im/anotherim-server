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
package im.another.openfire.server.moderation;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;

import java.sql.SQLException;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/**
 * Puts the tombstones into the tables, one at a time on a thread of its own: Openfire's never wait for the database. A
 * message is written some time after it was sent (in batches), so one that is not there yet is looked for again.
 */
final class Undertaker implements Moderation.Archive {
    interface Place {
        boolean bury(Moderation.Job job) throws SQLException;
    }

    /** Waiting in all, and for one room, so that a room cannot take every place. */
    static final int MOST = 200;
    static final int MOST_OF_ROOM = 20;

    private static final Logger Log = LoggerFactory.getLogger(Undertaker.class);

    private final Place place;
    private final long[] delaysMs;
    private final ScheduledThreadPoolExecutor thread;
    private final Map<JID, Integer> waiting = new HashMap<>();
    private int total;

    /** Each job is tried after each of the delays, until it is done. */
    Undertaker(Place place, long... delaysMs) {
        this.place = place;
        this.delaysMs = delaysMs;
        thread = new ScheduledThreadPoolExecutor(1, r -> {
            Thread t = new Thread(r, "anotherim-moderation");
            t.setDaemon(true);
            return t;
        });
        thread.setExecuteExistingDelayedTasksAfterShutdownPolicy(false);
    }

    @Override
    public boolean submit(Moderation.Job job) {
        synchronized (waiting) {
            if (total >= MOST || waiting.getOrDefault(job.room(), 0) >= MOST_OF_ROOM) {
                return false;
            }
            total++;
            waiting.merge(job.room(), 1, Integer::sum);
        }
        if (!later(job, 0)) {
            done(job);
            return false;
        }
        return true;
    }

    private boolean later(Moderation.Job job, int attempt) {
        try {
            thread.schedule(() -> run(job, attempt), delaysMs[attempt], TimeUnit.MILLISECONDS);
            return true;
        } catch (RejectedExecutionException e) {
            return false;
        }
    }

    private void run(Moderation.Job job, int attempt) {
        boolean over = attempt + 1 == delaysMs.length;
        try {
            over |= place.bury(job);
        } catch (SQLException e) {
            // not its message: a database may put the row there
            Log.warn("A moderated message of {} is not taken out of the archive (attempt {}): {} {}", job.room(), attempt + 1,
                e.getClass().getSimpleName(), e.getSQLState());
        } catch (RuntimeException e) {
            Log.warn("A moderated message of {} is not taken out of the archive (attempt {})", job.room(), attempt + 1, e);
        }
        if (over || !later(job, attempt + 1)) {
            done(job);
        }
    }

    private void done(Moderation.Job job) {
        synchronized (waiting) {
            total--;
            waiting.computeIfPresent(job.room(), (r, n) -> n == 1 ? null : n - 1);
        }
    }

    int waiting() {
        synchronized (waiting) {
            return total;
        }
    }

    void stop() {
        thread.shutdown();
        try {
            if (!thread.awaitTermination(5, TimeUnit.SECONDS)) {
                thread.shutdownNow();
            }
        } catch (InterruptedException e) {
            thread.shutdownNow();
            Thread.currentThread().interrupt();
        }
    }
}
