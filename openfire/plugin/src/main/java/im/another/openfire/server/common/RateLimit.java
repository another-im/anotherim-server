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

import java.util.HashMap;
import java.util.Map;

/**
 * At most so many events per key in a window that starts with the key's first one. At most {@code capacity} keys are
 * kept: past it a new key is refused until windows end, so that a flood of addresses neither grows memory nor frees
 * the addresses already counted.
 */
public final class RateLimit {
    private static final class Window {
        long ends;
        int count;
    }

    private final int capacity;
    private final Map<String, Window> windows = new HashMap<>();
    private long nextPrune;

    public RateLimit(int capacity) {
        this.capacity = capacity;
    }

    /** Counts an event of KEY now; false when it is one too many (and is not counted). MAX or WINDOW 0: no limit. */
    public synchronized boolean acquire(String key, int max, long windowMs, long now) {
        if (max <= 0 || windowMs <= 0) {
            return true;
        }
        Window w = windows.get(key);
        if (w == null || w.ends - now <= 0) {
            if (w == null && windows.size() >= capacity) {
                prune(now);
                if (windows.size() >= capacity) {
                    return false;
                }
            }
            w = new Window();
            w.ends = now + windowMs;
            windows.put(key, w);
        }
        if (w.count >= max) {
            return false;
        }
        w.count++;
        return true;
    }

    /** Takes back an event that came to nothing. */
    public synchronized void release(String key) {
        Window w = windows.get(key);
        if (w != null && --w.count <= 0) {
            windows.remove(key);
        }
    }

    /** Drops the ended windows, a full pass at most once a second. */
    private void prune(long now) {
        if (nextPrune == 0 || nextPrune - now <= 0) {
            nextPrune = now + 1000;
            windows.values().removeIf(w -> w.ends - now <= 0);
        }
    }

    synchronized int size() {
        return windows.size();
    }
}
