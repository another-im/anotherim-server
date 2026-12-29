/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.streammanagement.TerminationDelegate;
import org.xmpp.packet.Packet;

import java.lang.ref.WeakReference;
import java.time.Duration;
import java.util.function.Predicate;

/**
 * What the plugin keeps of a session: whether it stopped acknowledging, and
 * how long it is held for resumption. One with a registration is held longer
 * (a day) while nothing is pushed for it, and woken before that ends.
 */
final class Track implements TerminationDelegate {
    enum Hold { KEEP, WAKE, END }

    /** How long the device has to come back after it was woken. */
    static final long WAKE_MS = 120_000;

    private final WeakReference<LocalClientSession> session;
    private final Predicate<Packet> holds;
    private final Runnable wake;
    /** The newest message pushed for want of an acknowledgement, the queue's copy: away until that comes. */
    volatile Packet away;
    /** Whether it has a registration. */
    volatile boolean registered;
    /** Whether its client said last that it is inactive (XEP-0352). */
    volatile boolean idle;
    volatile long pushedAt;
    private volatile long wokenAt;
    /** When it was first seen without its connection; 0 while it has one. */
    private volatile long detachedAt;
    /** The newest message, the queue's copy, that nobody waits for while the session is connected (Settings, asksEachTime). */
    volatile Packet unsure;

    /** HOLDS: whether the client has yet to acknowledge that copy. */
    Track(LocalClientSession session, Predicate<Packet> holds, Runnable wake) {
        this.holds = holds;
        this.session = new WeakReference<>(session);
        this.wake = wake;
    }

    /** Sees whether the session's connection is gone; it is woken then for a message nobody waited for. */
    synchronized void look(LocalClientSession s) {
        if (!s.isDetached()) {
            detachedAt = 0;
        } else if (detachedAt == 0) {
            detachedAt = System.currentTimeMillis();
            if (registered && unsure != null && holds.test(unsure)) {
                wake.run();
            }
        }
    }

    @Override
    public boolean shouldTerminate(Duration allowed) {
        LocalClientSession s = session.get();
        if (s == null) {
            return true;
        }
        look(s);
        long now = System.currentTimeMillis();
        long since = Math.max(detachedAt, s.getLastActiveDate().getTime());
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
