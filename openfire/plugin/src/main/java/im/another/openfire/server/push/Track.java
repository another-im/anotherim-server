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

import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.streammanagement.TerminationDelegate;
import org.xmpp.packet.Packet;

import java.lang.ref.WeakReference;
import java.time.Duration;
import java.time.Instant;

/**
 * What the module keeps of a session: whether it stopped acknowledging, and
 * how long it is held for resumption. One with a registration is held longer
 * (a day) while nothing is pushed for it, and woken before that ends.
 */
final class Track implements TerminationDelegate {
    enum Hold { KEEP, WAKE, END }

    /** How long the device has to come back after it was woken. */
    static final long WAKE_MS = 120_000;

    private final WeakReference<LocalClientSession> session;
    private final Runnable wake;
    /** The newest message pushed for want of an acknowledgement, the queue's copy: away until that comes. */
    volatile Packet away;
    /** Whether it has a registration. */
    volatile boolean registered;
    volatile long pushedAt;
    private volatile long wokenAt;

    Track(LocalClientSession session, Runnable wake) {
        this.session = new WeakReference<>(session);
        this.wake = wake;
    }

    @Override
    public boolean shouldTerminate(Duration allowed) {
        LocalClientSession s = session.get();
        if (s == null) {
            return true;
        }
        long now = System.currentTimeMillis();
        Instant detached = s.getLastDetachedDate();
        long since = Math.max(detached == null ? 0 : detached.toEpochMilli(), s.getLastActiveDate().getTime());
        if (!registered) {
            return now - since > allowed.toMillis();
        }
        Hold hold = decide(now, since, pushedAt, wokenAt, allowed.toMillis(), Settings.holdMs());
        if (hold == Hold.WAKE) {
            wokenAt = now;
            wake.run();
        }
        return hold == Hold.END;
    }

    /**
     * @param since when the session was detached
     * @param pushed when a push last told the user something, which gives them the server's own time to come back
     * @param woken when its device was last woken
     */
    static Hold decide(long now, long since, long pushed, long woken, long allowed, long hold) {
        if (pushed >= since) {
            return now - pushed > allowed ? Hold.END : Hold.KEEP;
        }
        if (woken >= since) {
            return now - woken > WAKE_MS ? Hold.END : Hold.KEEP;
        }
        return now - since > Math.max(hold, allowed) ? Hold.WAKE : Hold.KEEP;
    }
}
