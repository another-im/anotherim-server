/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import im.another.openfire.server.push.Server.Device;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The sealed wake: what an encrypted line in a mentions-only room says, and
 * so whom it mentions, the server cannot read. A registration that asks for
 * it (apushSealed, and a key) is woken for such lines, connects, decrypts and
 * rings if it is named. A line whose sender says that somebody is mentioned
 * (hints/0's mention, any='1') wakes at once; those with no sign one at once
 * and then one per window, for all rooms together. Of one lane, as its Decider.
 */
final class SealedWakes {
    /** After so many wakes in a row the windows are long. */
    static final int ROW = 10;
    static final long LONG_WINDOW = 600_000;
    /** How long a registration's wakes are remembered: longer than all of them take to be back. */
    private static final long BRAKE_LIFE = 7_200_000;
    private static final int ROOMS_MAX = 100;

    /** What waits at a registration, the newest line of each room; for lines with no sign the window too. */
    private static final class Slot {
        final Registration r;
        final String account;
        final boolean any;
        final Map<String, Event> held = new LinkedHashMap<>();
        /** The wakes in a row. */
        int row;
        long due;

        Slot(Registration r, String account, boolean any, int row, long due) {
            this.r = r;
            this.account = account;
            this.any = any;
            this.row = row;
            this.due = due;
        }

        void hold(Event e) {
            held.remove(e.bare());
            held.put(e.bare(), e.slim());
            if (held.size() > ROOMS_MAX) {
                held.remove(held.keySet().iterator().next());
            }
        }
    }

    private final Decider decider;
    private final Server server;
    private final Map<String, Slot> slots = new LinkedHashMap<>();
    /** When all of a registration's wakes are back. */
    private final Bounded<Long> brakes = new Bounded<>(Decider.STATES, BRAKE_LIFE);
    private final Bounded<Long> woken = new Bounded<>(Decider.STATES, BRAKE_LIFE);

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
        if (decider.isReadSince(account, e.bare(), e.at())) {
            return;
        }
        Long last = woken.get(r.id, now);
        if (last != null && last >= e.at() && now - e.at() >= 1000) {
            return; // it waited in a session's queue, and the wake that went since fetches it
        }
        String key = key(r, any);
        Slot slot = slots.get(key);
        if (slot != null) {
            slot.hold(e);
            return;
        }
        long wait = wait(r, account, e, any, now);
        if (wait > 0) {
            Slot held = open(key, new Slot(r, account, any, 0, now + wait));
            if (held != null) {
                held.hold(e);
            }
            return;
        }
        if (!any && open(key, new Slot(r, account, false, 1, now + length(1))) == null) {
            return; // no window, no wake: a room's every line must not make one
        }
        wake(r, account, e, any, now);
    }

    /** How long the line may not go yet: the user is in the room elsewhere, the App Server is away, the brake is on. */
    private long wait(Registration r, String account, Event e, boolean any, long now) {
        long busy = decider.busyMs(r.username, account, e.bare(), r.resource);
        if (busy > 0) {
            return busy;
        }
        return server.isAway(r.serviceDomain()) ? Decider.LOOK_EVERY : brakeMs(r, any, now);
    }

    private Slot open(String key, Slot slot) {
        if (slots.size() >= Decider.PARKED_MAX) {
            return null;
        }
        slots.put(key, slot);
        return slot;
    }

    private long length(int row) {
        long window = decider.settings().sealedWindowMs();
        return row >= ROW ? Math.max(LONG_WINDOW, window) : window;
    }

    private void wake(Registration r, String account, Event e, boolean any, long now) {
        long every = every(r);
        Long back = brakes.get(r.id, now);
        brakes.put(r.id, (back == null ? now : Math.max(back, now)) + every, now);
        woken.put(r.id, now, now);
        JSONObject s = Summary.of("sealed", account).put("any", any).put("t", now).putOpt("id", e.id());
        if (any) {
            s.put("chat", e.bare());
            s.putOpt("name", Event.capped(server.bookmarkName(r.username, e.bare()), Event.NAME_MAX));
        }
        if (Summary.sealed(s) != null) {
            decider.publish(r, s, false);
        }
    }

    // apushd drops without a word what passes the limits of a device's token, so it is held here: its measure for FCM, and
    // half of it at an App Server that is not this server's own, where all others share one. A few seconds more each,
    // against a push that was quicker than the one before. Lines with no sign leave half of the wakes to the signed.

    private boolean isOurs(Registration r) {
        return Jids.key(r.serviceDomain()).equals("push." + server.domain());
    }

    private long every(Registration r) {
        return isOurs(r) ? 365_000 : 725_000;
    }

    /** 0 when the registration has a wake for such a line, or how long until it has. */
    private long brakeMs(Registration r, boolean any, long now) {
        int burst = isOurs(r) ? 10 : 5;
        Long back = brakes.get(r.id, now);
        return back == null ? 0 : Math.max(0, back - now - ((any ? burst : burst / 2) - 1) * every(r));
    }

    // ---- what ends them ---------------------------------------------------

    /** The user read or wrote in the room. */
    void read(String account, String room) {
        slots.values().stream().filter(s -> s.account.equals(account)).forEach(s -> s.held.remove(room));
    }

    /** The device is connected and fetches what it was to be woken for. */
    void connected(String username, String resource) {
        slots.values().stream().filter(s -> s.r.username.equals(username) && s.r.resource.equals(resource))
            .forEach(s -> s.held.clear());
    }

    /** The app came to the front there: no row of wakes any more. */
    void inUse(String username, String resource) {
        slots.values().removeIf(s -> s.r.username.equals(username) && s.r.resource.equals(resource));
    }

    void drop(Registration r) {
        slots.values().removeIf(s -> s.r.id.equals(r.id));
    }

    /** Every LOOK_EVERY: what waits for a device that is back is not needed. */
    void look() {
        slots.values().stream().filter(s -> !s.held.isEmpty() && server.device(s.r.username, s.r.resource) == Device.ACTIVE)
            .forEach(s -> s.held.clear());
    }

    void tick(long now) {
        List<String> due = new ArrayList<>();
        slots.forEach((key, s) -> {
            if (s.due <= now) {
                due.add(key);
            }
        });
        for (String key : due) {
            Slot s = slots.get(key);
            if (!close(s, now)) {
                slots.remove(key);
            }
        }
    }

    /** A window's end: one wake, the newest line's that still wants one. False when the slot is done with. */
    private boolean close(Slot s, long now) {
        Registration r = decider.now(s.r); // as it is now: its lists, or gone
        if (r == null || s.held.isEmpty() || server.device(r.username, r.resource) == Device.ACTIVE) {
            return false;
        }
        if (server.isAway(r.serviceDomain())) {
            s.due = now + Decider.LOOK_EVERY;
            return true;
        }
        long brake = brakeMs(r, s.any, now);
        if (brake > 0) {
            s.due = now + brake;
            return true;
        }
        s.held.values().removeIf(e -> decider.isReadSince(s.account, e.bare(), e.at())
            || !Boolean.valueOf(s.any).equals(Rules.sealed(r, e, s.account, server, decider.settings(), now / 1000)));
        long busy = Long.MAX_VALUE;
        List<Event> newestFirst = new ArrayList<>(s.held.values());
        Collections.reverse(newestFirst);
        for (Event e : newestFirst) {
            long ms = decider.busyMs(r.username, s.account, e.bare(), r.resource);
            if (ms == 0) {
                s.held.clear();
                s.row++;
                s.due = now + length(s.row);
                wake(r, s.account, e, s.any, now);
                return !s.any;
            }
            busy = Math.min(busy, ms);
        }
        if (s.held.isEmpty()) {
            return false;
        }
        s.due = now + busy;
        return true;
    }

    private static String key(Registration r, boolean any) {
        return Bounded.key(r.id, any ? "any" : "none");
    }

    /** How many wait. */
    int size() {
        return slots.size();
    }
}
