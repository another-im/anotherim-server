/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import im.another.openfire.server.common.Lost;
import im.another.openfire.server.push.Server.Device;
import org.json.JSONObject;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The sealed wake: what an encrypted line in a mentions-only room says, and
 * so whom it mentions, the server cannot read. A registration that asks for
 * it (apushSealed, and a key) is woken for such lines, connects, decrypts and
 * rings if it is named. A line whose sender says that somebody is mentioned
 * (hints/0's mention, any='1') is signed and wakes at once; those with no sign
 * one at once and then one per window, for all rooms together. Of one lane, as
 * its Decider.
 *
 * All that waits at a registration is in one place, the newest line of each
 * room and kind, and is looked at as a whole: a line that comes joins it, and
 * what may go then goes as one wake.
 */
final class SealedWakes {
    private static final Logger Log = LoggerFactory.getLogger(SealedWakes.class);
    /** After so many wakes in a row the windows are long. */
    static final int ROW = 10;
    static final long LONG_WINDOW = 600_000;
    /** How long a registration's wakes are remembered: longer than all of them take to be back. */
    private static final long BRAKE_LIFE = 7_200_000;
    /** How long a line waits for an App Server that is away. */
    private static final long AWAY_MAX = 3_600_000;
    private static final int ROOMS_MAX = 100;

    /** What waits at a registration, by room, and its window. */
    private static final class Wait {
        /** As it was when last looked up. */
        Registration r;
        final String account;
        final Map<String, Event> signed = new LinkedHashMap<>();
        final Map<String, Event> unsigned = new LinkedHashMap<>();
        /** The end of the window that a wake for an unsigned line opened; 0 for none. */
        long ends;
        /** The unsigned lines' wakes in a row. */
        int row;
        /** The App Server was away when this was last looked at. */
        boolean away;
        /** When to look again. */
        long due;

        Wait(Registration r, String account) {
            this.r = r;
            this.account = account;
        }

        Map<String, Event> of(boolean any) {
            return any ? signed : unsigned;
        }

        void clear() {
            signed.clear();
            unsigned.clear();
        }

        void dropRoom(String room) {
            signed.remove(room);
            unsigned.remove(room);
        }

        boolean isEmpty() {
            return signed.isEmpty() && unsigned.isEmpty();
        }
    }

    /** A registration's last wake, and its last for a signed line, which an unsigned one's does not stand for. */
    private record Woken(long any, long signed) {
    }

    private final Decider decider;
    private final Server server;
    private final Map<String, Wait> waits = new LinkedHashMap<>();
    /** When all of a registration's wakes are back. */
    private final Bounded<Long> brakes = new Bounded<>(Decider.STATES, BRAKE_LIFE);
    private final Bounded<Woken> woken = new Bounded<>(Decider.STATES, BRAKE_LIFE);
    private final Lost lost = new Lost(Log, "Too many phones wait to be woken for a mention: {} messages were passed over");
    /** How many wakes an App Server that came back gets yet in this tick. */
    private int pace;

    SealedWakes(Decider decider, Server server) {
        this.decider = decider;
        this.server = server;
    }

    /**
     * A line the registration is woken for.
     *
     * @param any whether its sender says that somebody is mentioned
     */
    void line(Registration r, String account, Event e, boolean any) {
        long now = server.now();
        Woken last = woken.get(r.id, now);
        if (last != null && (any ? last.signed : last.any) > e.at() && now - e.at() >= 1000) {
            return; // it waited in a session's queue, and the wake that went since fetches it
        }
        if (decider.isReadSince(account, e.bare(), e.at())) {
            return;
        }
        Wait w = waits.get(r.id);
        boolean room = w != null || waits.size() < Decider.PARKED_MAX;
        if (w == null) {
            w = new Wait(r, account);
        }
        Map<String, Event> held = w.of(any);
        held.remove(e.bare()); // the newest is the last
        held.put(e.bare(), e.slim());
        if (held.size() > ROOMS_MAX) {
            held.remove(held.keySet().iterator().next());
            lost.one();
        }
        look(w, room, now);
        if (w.ends == 0 && w.isEmpty()) {
            waits.remove(r.id);
        } else if (room) {
            waits.put(r.id, w);
        } else {
            lost.one();
        }
    }

    /**
     * Sends what may go of what waits: a wake for the newest signed line, and one for the newest unsigned if no window is
     * open. A line of a room the user is in on another device waits by itself, as does all while the App Server is away
     * or the brake is on; none is let go before a wake has gone that tells of it.
     *
     * @param room whether there is room for another window
     */
    private void look(Wait w, boolean room, long now) {
        Registration r = w.r;
        if (server.device(r.username, r.resource) == Device.ACTIVE) {
            w.clear(); // it is back, and fetches it
        }
        w.due = w.ends > now ? w.ends : Long.MAX_VALUE;
        boolean away = server.isAway(r.serviceDomain());
        if (away) {
            w.away = true;
            w.signed.values().removeIf(e -> now - e.at() > AWAY_MAX);
            w.unsigned.values().removeIf(e -> now - e.at() > AWAY_MAX);
        } else if (w.away && (w.isEmpty() || pace > 0)) {
            w.away = false;
            pace -= w.isEmpty() ? 0 : 1;
        }
        if (!w.away) {
            Event signed = next(w, true, now);
            if (signed != null) {
                wake(w, signed, true, now);
            }
            Event unsigned = w.ends > now || !room ? null : next(w, false, now);
            if (unsigned != null && signed == null) { // else that wake tells of it too
                w.row++;
                w.ends = now + length(w.row);
                w.due = Math.min(w.due, w.ends);
                wake(w, unsigned, false, now);
            }
        }
        if (w.ends <= now) { // a window that ended with no wake: the row goes on while something still waits
            w.ends = 0;
            w.row = w.unsigned.isEmpty() ? 0 : w.row;
        }
    }

    /** The newest of the lines that may go now, all of them taken out; null for none. */
    private Event next(Wait w, boolean any, long now) {
        List<Event> free = new ArrayList<>();
        w.of(any).values().removeIf(e -> decider.isReadSince(w.account, e.bare(), e.at()));
        for (Event e : w.of(any).values()) {
            long busy = decider.busyMs(w.r.username, w.account, e.bare(), w.r.resource);
            if (busy == 0) {
                free.add(e);
            } else {
                w.due = Math.min(w.due, now + busy);
            }
        }
        long brake = free.isEmpty() ? 0 : brakeMs(w.r, any, now);
        if (brake > 0) {
            w.due = Math.min(w.due, now + brake);
            return null;
        }
        Registration r = free.isEmpty() ? null : decider.now(w.r); // as it is now: its lists, or gone
        if (r == null) {
            free.forEach(e -> w.of(any).remove(e.bare()));
            return null;
        }
        w.r = r;
        Event newest = null;
        for (Event e : free) {
            w.of(any).remove(e.bare());
            if (Boolean.valueOf(any).equals(Rules.sealed(r, e, w.account, server, decider.settings(), server.wall() / 1000))
                && decider.isStillOf(r, e)) {
                newest = e;
            }
        }
        return newest;
    }

    private long length(int row) {
        long window = decider.settings().sealedWindowMs();
        return row >= ROW ? Math.max(LONG_WINDOW, window) : window;
    }

    private void wake(Wait w, Event e, boolean any, long now) {
        Registration r = w.r;
        take(r, now);
        Woken last = woken.get(r.id, now);
        woken.put(r.id, new Woken(now, any ? now : last == null ? 0 : last.signed), now);
        // an older line of the room is told with this one; a signed one by a signed one's alone
        w.unsigned.remove(e.bare());
        JSONObject s = Summary.of("sealed", w.account).put("any", any).put("t", server.wall()).putOpt("id", e.id());
        if (any) {
            s.put("chat", e.bare());
            s.putOpt("name", Event.capped(server.bookmarkName(r.username, e.bare()), Event.NAME_MAX));
        }
        if (Summary.sealed(s) != null) {
            decider.publish(r, s, false);
        }
    }

    /** One of the registration's wakes is used. */
    void take(Registration r, long now) {
        brakes.put(r.id, back(r, now) + every(r), now);
    }

    // apushd drops without a word what passes the limits of a device's token, so it is held here: its measure for FCM, and
    // half of it at an App Server that is not this server's own, where all others share one. A few seconds more each,
    // against a push that was quicker than the one before. Lines with no sign leave half of the wakes to the signed.

    private boolean isOurs(Registration r) {
        return Jids.key(r.serviceDomain()).equals("push." + server.domain());
    }

    private int burst(Registration r) {
        return isOurs(r) ? 10 : 5;
    }

    private long every(Registration r) {
        return isOurs(r) ? 365_000 : 725_000;
    }

    /** 0 when the registration has a wake for such a line, or how long until it has. */
    private long brakeMs(Registration r, boolean any, long now) {
        int burst = burst(r);
        return Math.max(0, back(r, now) - now - ((any ? burst : burst / 2) - 1) * every(r));
    }

    /** When all wakes are back: not before now. */
    private long back(Registration r, long now) {
        Long back = brakes.get(r.id, now);
        return back == null ? now : Math.max(now, back);
    }

    // ---- what ends them ---------------------------------------------------

    /** The user read or wrote in the room. */
    void read(String account, String room) {
        waits.values().stream().filter(w -> w.account.equals(account)).forEach(w -> w.dropRoom(room));
    }

    /** The device is connected and fetches what it was to be woken for. */
    void connected(String username, String resource) {
        waits.values().stream().filter(w -> w.r.username.equals(username) && w.r.resource.equals(resource)).forEach(Wait::clear);
    }

    /** The app came to the front there: no row of wakes any more. */
    void inUse(String username, String resource) {
        waits.values().removeIf(w -> w.r.username.equals(username) && w.r.resource.equals(resource));
    }

    void drop(Registration r) {
        waits.remove(r.id);
    }

    /**
     * What is due.
     *
     * @param all  everything is looked at, as once a second: is the App Server back, a device, or the desktop gone
     * @param most how many wakes an App Server that came back may get
     */
    void tick(long now, boolean all, int most) {
        pace = most;
        waits.values().removeIf(w -> {
            if (all || w.due <= now || w.away && pace > 0) {
                try {
                    look(w, true, now);
                } catch (RuntimeException | StackOverflowError e) { // it costs no other phone its wake, now or at the next tick
                    Log.error("What waits for a phone is given up: {}", Lanes.where(e));
                    return true;
                }
            }
            return w.ends == 0 && w.isEmpty();
        });
        pace = 0;
    }

    /** At how many registrations something waits or a window is open. */
    int size() {
        return waits.size();
    }
}
