/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import im.another.openfire.devicepush.Rules.Verdict;
import im.another.openfire.devicepush.Server.Bookmark;
import im.another.openfire.devicepush.Server.Device;
import org.dom4j.Element;
import org.json.JSONObject;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;

import java.security.GeneralSecurityException;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * What an account's devices are woken for, and what they are told: the decisions of anotherim-server's mod_apush (ejabberd),
 * whose README names each rule. A message comes in at arrived(), stands() or queued(); each registration consider()s it, and
 * message() pushes it, holds it back or drops it. tick() lets go what was held.
 *
 * For one thread: an account is always the same Decider's (Lanes). What it knows is in memory and bounded; a restart starts it over.
 */
final class Decider {
    private static final Logger Log = LoggerFactory.getLogger(Decider.class);

    static final int PARKED_MAX = 2500;
    static final int STATES = 5000;
    private static final long HOUR = 3_600_000L;
    private static final long DAY = 24 * HOUR;
    /** Of how many rooms of an account it is remembered whether they are bookmarked. */
    private static final int ROOMS_MAX = 1000;
    /** How long a call pushed is remembered for its end. */
    static final long CALL_LIFE = 120_000;
    /** How long a call waits for an App Server that is away. */
    static final long CALL_HOLD = 60_000;
    /** How long it is not asked again whether a room is among the user's bookmarks, and how long when it is not. */
    static final long MARKED_FOR = 60_000;
    private static final long UNMARKED_FOR = 5_000;
    /** How often what is held is looked at again: is the App Server back, the busy device gone. */
    static final long LOOK_EVERY = 1000;
    /** What an App Server that came back gets of the held at once, per tick and lane; apushd takes 512 at a time. */
    static final int PACE = 12;
    /** How long after a join a line with anybody's delay is one of the room's history. */
    private static final long ENTERING = 60_000;
    private static final long NAMELESS = 10_000;
    private static final int PUSHED_MAX = 16;
    /** A registration's pushes, and an account's enables: so many at once, then one each so many ms. */
    private static final double BURST = 60;
    private static final double BURST_CALLS = 20;
    private static final double EVERY = 1000;
    private static final double EVERY_CALLS = 5000;

    static final String BUSY = "too many enables";

    private enum Mode {
        /** As the message comes. */
        NOW,
        /** At the end of the chat's window. */
        TRAILING,
        /** Held by the grace period or for an App Server away. */
        DEFERRED
    }

    private enum Why { WINDOW, GRACE, AWAY }

    /** A chat's window at a registration, or what is held for one: the latest message only. */
    private static final class Slot {
        final Registration r;
        final String chat;
        Why why;
        long due;
        Event held;
        boolean mention;

        Slot(Registration r, String chat, Why why, long due) {
            this.r = r;
            this.chat = chat;
            this.why = why;
            this.due = due;
        }

        void hold(Event e, boolean mention) {
            held = e.slim();
            this.mention = mention;
        }
    }

    private record Count(int n, String last) {
    }

    private record Pushed(String archiveId, String id, long at) {
    }

    private record Marked(Bookmark bookmark, long until) {
    }

    private record Call(String caller, Set<String> registrations) {
    }

    private final Server server;
    private final RegistrationStore store;
    private Settings settings = Settings.DEFAULTS;

    private final Bounded<Long> seen = new Bounded<>(4 * STATES, DAY);
    private final Bounded<Count> counts = new Bounded<>(STATES, 7 * DAY);
    private final Bounded<Long> readAt = new Bounded<>(STATES, 25 * HOUR);
    private final Bounded<Map<String, Long>> present = new Bounded<>(STATES, HOUR);
    private final Bounded<Boolean> noticed = new Bounded<>(STATES, 7 * DAY);
    private final Bounded<List<Pushed>> pushed = new Bounded<>(STATES, 7 * DAY);
    private final Bounded<Boolean> sent = new Bounded<>(STATES, HOUR);
    private final Bounded<Call> calls = new Bounded<>(1000, CALL_LIFE);
    private final Bounded<Boolean> ended = new Bounded<>(STATES, CALL_LIFE);
    /** An account's rooms. */
    private final Bounded<Map<String, Marked>> marked = new Bounded<>(STATES, HOUR);
    private final Bounded<Boolean> blocking = new Bounded<>(STATES, MARKED_FOR);
    /** The rooms an account's sessions came into just now. */
    private final Bounded<Boolean> entered = new Bounded<>(STATES, ENTERING);
    private final Bounded<Boolean> asked = new Bounded<>(STATES, DAY);
    private final Bounded<double[]> rates = new Bounded<>(STATES, HOUR);
    private final Map<String, Slot> parked = new LinkedHashMap<>();
    final SealedWakes sealed;
    private long looked;
    /** The last room's message looked at, and who was in the room. */
    private Event spoken;
    private Set<String> there;

    Decider(Server server, RegistrationStore store) {
        this.server = server;
        this.store = store;
        sealed = new SealedWakes(this, server);
    }

    void settings(Settings now) {
        settings = now;
    }

    Settings settings() {
        return settings;
    }

    String account(String username) {
        return username + "@" + server.domain();
    }

    // ---- a message, from its arrival to its push ---------------------------

    /** A message to the account was routed: for its devices that have no session. */
    void arrived(String username, Event e) {
        if (isOld(username, e) || isEcho(username, e)) {
            return;
        }
        Boolean blocked = null;
        for (Registration r : List.copyOf(store.of(username))) {
            if (server.device(username, r.resource) == Device.NONE) {
                blocked = blocked == null ? server.isBlocked(username, e.from(), false) : blocked;
                if (blocked) {
                    return;
                }
                consider(r, e);
            }
        }
    }

    /**
     * A room's message to a session of the account that is in the room: for its devices that have no session, and those of
     * another.im's whose session sleeps and that have not come into the room again, where it is this server's. That
     * another device merely stands there silences nothing. A room that the device's app does not know does not ring it:
     * one that is no bookmark and on none of the registration's lists.
     */
    void stands(String username, Event e) {
        if (isOld(username, e) || isEcho(username, e)) {
            return;
        }
        for (Registration r : List.copyOf(store.of(username))) {
            Device device = server.device(username, r.resource);
            if (device == Device.ACTIVE || device != Device.NONE && !(r.apush && isOutside(username, r, e))) {
                continue;
            }
            if (!r.apush) {
                if (!blocks(username, e)) {
                    consider(r, e);
                }
            } else if (wants(r, e) && (r.names(e.bare()) || Rules.isKept(bookmark(username, e.bare()))) && !blocks(username, e)) {
                consider(r, e);
            }
        }
    }

    /** Whether the message is new for the registration and says something to it. No database is asked. */
    private boolean wants(Registration r, Event e) {
        if (e.kind() == Event.Kind.CALL || r.callsOnly() || isSeen(r, e, server.now())) {
            return false;
        }
        String account = account(r.username);
        if (Rules.isOurs(r, e, server)) {
            return false;
        }
        long now = server.wall() / 1000;
        return e.kind() == Event.Kind.MESSAGE && (Rules.filter(r, e, false, account, now).goes
                || Rules.filter(r, e, Rules.mentions(r, e, account, server), account, now).goes)
            || Rules.sealed(r, e, server, settings, now) != null;
    }

    /** Whether the device is not in a room of this server's; of another's it is not known. */
    private boolean isOutside(String username, Registration r, Event e) {
        Set<String> in = presentAt(e);
        return !in.isEmpty() && !in.contains(username + "/" + r.resource);
    }

    private Set<String> presentAt(Event e) {
        if (spoken != e) {
            Set<String> in = server.present(e.bare());
            there = in == null ? Set.of() : in;
            spoken = e;
        }
        return there;
    }

    private Bookmark bookmark(String username, String room) {
        long now = server.now();
        Map<String, Marked> rooms = marked.get(username, now);
        Marked m = rooms == null ? null : rooms.get(room);
        if (m == null || m.until <= now) {
            Bookmark b = server.bookmark(username, room);
            m = new Marked(b, now + (b == Bookmark.ENTERED ? MARKED_FOR : UNMARKED_FOR));
            rooms = rooms == null || rooms.size() >= ROOMS_MAX ? new HashMap<>() : rooms;
            rooms.put(room, m);
            marked.put(username, rooms, now);
        }
        return m.bookmark;
    }

    /** The user changed their bookmarks. */
    void bookmarked(String username) {
        marked.remove(username, server.now());
    }

    /** Whether the user blocks the sender; that they block nobody is kept a minute, since Openfire asks its database for it. */
    private boolean blocks(String username, Event e) {
        long now = server.now();
        Boolean any = blocking.get(username, now);
        if (any == null) {
            any = server.blocksAnybody(username);
            blocking.put(username, any, now);
        }
        return any && server.isBlocked(username, e.from(), false);
    }

    /**
     * Whether the user is still of the room of a message that waited: it does not shut them out, and a session is there or
     * their app knows the room still.
     */
    boolean isStillOf(Registration r, Event e) {
        if (!e.group()) {
            return true;
        }
        if (!server.letsIn(r.username, e.bare())) {
            return false;
        }
        Set<String> in = server.present(e.bare());
        if (in == null || r.names(e.bare()) || in.stream().anyMatch(o -> o.startsWith(r.username + "/"))) {
            return true;
        }
        return bookmark(r.username, e.bare()) != Bookmark.NONE;
    }

    /** A message waits for the account's session at the resource, which is held for resumption, or connected and does not acknowledge. */
    void queued(String username, String resource, Event e) {
        if (!isEcho(username, e) && !isOld(username, e)) {
            at(username, resource).forEach(r -> consider(r, e));
        }
    }

    /** Whether a registration at the resource asks for the sealed wake. */
    boolean wantsSealed(String username, String resource) {
        return at(username, resource).stream().anyMatch(r -> r.sealed);
    }

    /** A session of the user's goes into a room. */
    void enters(String username, String room) {
        entered.put(Bounded.key(username, room), true, server.now());
    }

    /** A line of a room's history, sent at a join. */
    private boolean isOld(String username, Event e) {
        return e.history() || e.dated() && entered.get(Bounded.key(username, e.bare()), server.now()) != null;
    }

    /** The user's own message back from the room. */
    private boolean isEcho(String username, Event e) {
        return e.group() && (e.id() != null && sent.get(Bounded.key(username, e.bare(), e.id()), server.now()) != null
            || Rules.isOwn(e, username, server));
    }

    /** Decided already. A room's message with no name of its own is known by its text, and so for a moment only. */
    private boolean isSeen(Registration r, Event e, long now) {
        Long at = seen.get(Bounded.key(r.id, e.key()), now);
        return at != null && (e.isNamed() || now - at < NAMELESS);
    }

    private void consider(Registration r, Event e) {
        long now = server.now();
        if (isSeen(r, e, now)) {
            return;
        }
        seen.put(Bounded.key(r.id, e.key()), now, now);
        if (!r.apush) {
            another(r, e);
            return;
        }
        if (Rules.isOurs(r, e, server)) {
            return;
        }
        if (e.kind() == Event.Kind.CALL) {
            call(r, e);
        } else if (e.kind() == Event.Kind.MESSAGE && !r.callsOnly()) {
            message(r, e, Rules.mentions(r, e, account(r.username), server), Mode.NOW);
        } else if (e.kind() == Event.Kind.OTHER) { // a change of a message: a wake for one signed, or nothing
            sealed(r, e);
        }
    }

    /**
     * Another client's: for a message with a text, or encrypted, the form the pushnotification plugin sends, which says that
     * there is one and neither what nor from whom; for a call and anything else a push that says nothing, as XEP-0357 has it.
     */
    private void another(Registration r, Event e) {
        boolean seen = e.content() && (e.kind() == Event.Kind.MESSAGE || e.kind() == Event.Kind.OTHER && !e.noPush());
        if (!server.isAway(r.serviceDomain()) && allowed(r, false)) {
            send(r, seen ? Summary.placeholder() : null, seen || e.kind() != Event.Kind.OTHER);
        }
    }

    /** An encrypted line of a mentions-only room: whom it mentions the device finds out. */
    private void sealed(Registration r, Event e) {
        Boolean any = Rules.sealed(r, e, server, settings, server.wall() / 1000);
        if (any != null) {
            sealed.line(r, e, any);
        }
    }

    private void message(Registration r, Event e, boolean mention, Mode mode) {
        long now = server.now();
        if (isReadSince(r.username, e.bare(), e.at())) {
            return; // read or written on a device of the account since it came
        }
        if (mode != Mode.NOW && server.device(r.username, r.resource) == Device.ACTIVE) {
            return; // its app has it
        }
        if (mode != Mode.NOW && !isStillOf(r, e)) {
            return;
        }
        Verdict verdict = Rules.filter(r, e, mention, account(r.username), server.wall() / 1000);
        if (!verdict.goes) {
            Log.debug("No push to {}: {}", r, verdict);
            if (verdict == Verdict.NO_MENTION && mode == Mode.NOW) {
                sealed(r, e);
            }
            return;
        }
        String key = Bounded.key(r.id, e.chat());
        long busy = busyMs(r, e.bare());
        if (busy > 0) {
            bump(r.username, e);
            park(key, r, e, mention, Why.GRACE, now + busy);
            return;
        }
        Slot slot = parked.get(key);
        boolean window = slot != null && slot.why == Why.WINDOW;
        if (window && verdict != Verdict.MENTION) {
            bump(r.username, e);
            slot.hold(e, mention);
            return;
        }
        if (server.isAway(r.serviceDomain())) {
            bump(r.username, e);
            park(key, r, e, mention, Why.AWAY, now);
            return;
        }
        int count = bump(r.username, e);
        if (!allowed(r, false)) {
            return;
        }
        if (window) {
            slot.held = null; // the mention's count tells of it
        } else {
            parked.remove(key);
            if (settings.windowMs() > 0 && mode != Mode.TRAILING && parked.size() < PARKED_MAX) {
                parked.put(key, new Slot(r, e.chat(), Why.WINDOW, now + settings.windowMs()));
            }
        }
        noticed.put(Bounded.key(r.username, e.chat(), r.id), true, now);
        note(r.username, e, now);
        publish(r, message(r, e, verdict, count), true);
    }

    private JSONObject message(Registration r, Event e, Verdict verdict, int count) {
        JSONObject s = summary("message", r).put("chat", e.chat()).put("count", count).put("t", server.wall());
        if (verdict == Verdict.MENTION) {
            s.put("mention", true);
        }
        if (verdict == Verdict.QUIET) {
            s.put("quiet", true);
        }
        if (verdict == Verdict.QUIET || e.silent()) {
            s.put("silent", true);
        }
        if (e.group() || e.privateChat()) {
            s.putOpt("nick", Event.capped(e.nick(), Event.NAME_MAX));
            s.putOpt("name", Event.capped(server.bookmarkName(r.username, e.bare()), Event.NAME_MAX));
        } else {
            named(s, r.username, e.bare(), e.name());
        }
        return s.putOpt("id", e.id()).putOpt("archive_id", e.archiveId());
    }

    /**
     * The name is the contact list's, or the bare address, which loses the end of a long local part but never the
     * domain: apps show it as it is. With no name in the list, the one the sender gives themselves is `claimed`.
     */
    private JSONObject named(JSONObject s, String username, String contact, String nick) {
        String name = Event.capped(server.rosterName(username, contact), Event.NAME_MAX);
        if (name != null) {
            return s.put("name", name);
        }
        contact = Event.shown(contact);
        int at = contact.indexOf('@');
        if (at > 0 && contact.codePointCount(0, contact.length()) > Event.NAME_MAX) {
            String local = contact.substring(0, at);
            String domain = contact.substring(at + 1);
            int keep = Math.max(0, Event.NAME_MAX - 2 - domain.codePointCount(0, domain.length()));
            if (local.codePointCount(0, at) > keep) {
                local = local.substring(0, local.offsetByCodePoints(0, keep));
            }
            contact = local + "…@" + domain;
        }
        return s.put("name", contact).putOpt("claimed", nick);
    }

    /** Holds the message: in place of what is held for the chat, at that one's time. */
    private void park(String key, Registration r, Event e, boolean mention, Why why, long due) {
        Slot slot = parked.get(key);
        if (slot == null) {
            if (parked.size() >= PARKED_MAX) {
                Log.warn("Too many pushes are held: one to {} is lost", r);
                return;
            }
            slot = new Slot(r, e.kind() == Event.Kind.CALL ? null : e.chat(), why, due);
            parked.put(key, slot);
        }
        slot.hold(e, mention);
    }

    /** Whether the registration may be pushed now: one sender, or many, make no flood of it. */
    private boolean allowed(Registration r, boolean call) {
        boolean goes = call ? allowed("c" + r.id, BURST_CALLS, EVERY_CALLS) : allowed("m" + r.id, BURST, EVERY);
        if (!goes) {
            Log.debug("No push to {}: over its rate", r);
        }
        return goes;
    }

    private boolean allowed(String key, double burst, double every) {
        long now = server.now();
        double[] bucket = rates.get(key, now);
        if (bucket == null) {
            bucket = new double[] {burst, now};
        }
        bucket[0] = Math.min(burst, bucket[0] + (now - bucket[1]) / every);
        bucket[1] = now;
        rates.put(key, bucket, now);
        if (bucket[0] < 1) {
            return false;
        }
        bucket[0]--;
        return true;
    }

    /** One that fails costs the account's other devices nothing. */
    private void send(Registration r, Element form, boolean told) {
        try {
            server.publish(r, form, told);
        } catch (RuntimeException e) {
            Log.error("A push to {} is not sent: {}", r, Lanes.where(e));
        }
    }

    JSONObject summary(String kind, Registration r) {
        return Summary.of(kind, account(r.username));
    }

    void publish(Registration r, JSONObject summary, boolean told) {
        if (isAnothers(r)) {
            return; // our own app's form is not for it
        }
        try {
            send(r, Summary.form(r, summary, server.collapseSecret()), told);
        } catch (GeneralSecurityException e) {
            Log.error("A summary for {} cannot be sealed: {}", r, e.toString());
        }
    }

    // ---- what waited -------------------------------------------------------

    /** What is due of the windows and of what is held. */
    void tick() {
        long now = server.now();
        boolean look = now - looked >= LOOK_EVERY;
        if (look) {
            looked = now;
        }
        int pace = PACE;
        Map<String, Slot> due = new LinkedHashMap<>();
        for (Map.Entry<String, Slot> e : parked.entrySet()) {
            Slot s = e.getValue();
            boolean isCall = s.held != null && s.held.kind() == Event.Kind.CALL;
            boolean goes;
            try {
                goes = switch (s.why) {
                    case WINDOW -> s.due <= now;
                    case GRACE -> s.due <= now
                        || look && busyMs(s.r, s.held.bare()) == 0;
                    case AWAY -> isStale(s, now)
                        || (isCall || pace > 0) && !server.isAway(s.r.serviceDomain());
                };
            } catch (RuntimeException failed) { // taken out, or it would end every tick here
                Log.error("A held push is not looked at: {}", Lanes.where(failed));
                goes = true;
            }
            if (goes) {
                if (s.why == Why.AWAY && !isCall) {
                    pace--;
                }
                due.put(e.getKey(), s);
            }
        }
        due.keySet().forEach(parked::remove);
        due.values().stream().filter(s -> s.held != null).forEach(s -> Lanes.guarded(() -> release(s, now)));
        sealed.tick(now, look, Math.max(0, pace));
    }

    private void release(Slot s, long now) {
        Registration r = now(s.r); // as it is now: its mutes, or gone
        if (r == null) {
            return;
        }
        if (s.held.kind() == Event.Kind.CALL) {
            if (!isStale(s, now) && server.device(r.username, r.resource) != Device.ACTIVE) {
                call(r, s.held);
            }
        } else if (s.why == Why.WINDOW || !isStale(s, now)) {
            message(r, s.held, s.mention, s.why == Why.WINDOW ? Mode.TRAILING : Mode.DEFERRED);
        }
    }

    private boolean isStale(Slot s, long now) {
        return now - s.held.at() > (s.held.kind() == Event.Kind.CALL ? CALL_HOLD
            : settings.deferredMaxMs() + LOOK_EVERY); // one that came right after the typing waits the whole grace period
    }

    /** How many windows and held pushes there are. */
    int parked() {
        return parked.size() + sealed.size();
    }

    // ---- counts, reads, the grace period -----------------------------------

    /** Messages of the chat the user was told of since they last read or wrote there; each counts once. */
    private int bump(String username, Event e) {
        long now = server.now();
        String key = Bounded.key(username, e.chat());
        Count c = counts.get(key, now);
        if (c == null) {
            c = new Count(1, e.key());
        } else if (!c.last.equals(e.key())) {
            c = new Count(c.n + 1, e.key());
        }
        counts.put(key, c, now);
        return c.n;
    }

    /** Notes the message as pushed for its chat, once for all devices. */
    private void note(String username, Event e, long now) {
        String key = Bounded.key(username, e.chat());
        List<Pushed> list = pushed.get(key, now);
        list = list == null ? new ArrayList<>() : list;
        if (list.stream().noneMatch(p -> e.archiveId() != null && e.archiveId().equals(p.archiveId)
            || e.archiveId() == null && e.id() != null && e.id().equals(p.id))) {
            if (e.archiveId() != null || e.id() != null) {
                list.add(new Pushed(e.archiveId(), e.id(), now));
            }
            if (list.size() > PUSHED_MAX) {
                list.remove(0);
            }
        }
        pushed.put(key, list, now);
    }

    /**
     * When the message a read names was pushed, if it is behind the newest one
     * pushed for the chat; null for a read of it all. Openfire's archive ids
     * have no order, so the order pushed says it; an id used again is its
     * newest message's.
     */
    private Long behind(String username, Activity.Read read, long now) {
        List<Pushed> list = read.upTo() == null ? null : pushed.get(Bounded.key(username, read.chat()), now);
        if (list == null) {
            return null;
        }
        for (int i = list.size() - 1; i >= 0; i--) {
            Pushed p = list.get(i);
            if (read.upTo().equals(p.archiveId) || read.upTo().equals(p.id)) {
                return i == list.size() - 1 ? null : (Long) p.at;
            }
        }
        return null;
    }

    boolean isReadSince(String username, String chat, long at) {
        Long read = readAt.get(Bounded.key(username, chat), server.now());
        return read != null && read > at;
    }

    /** How long the user being in the chat on another device, still there and answering, holds a push. */
    long busyMs(Registration r, String chat) {
        long now = server.now();
        Map<String, Long> at = present.get(Bounded.key(r.username, chat), now);
        long most = 0;
        if (at != null) {
            for (Map.Entry<String, Long> e : at.entrySet()) {
                long ms = e.getValue() + settings.graceMs() - now;
                if (ms > most && !e.getKey().equals(r.resource) && server.device(r.username, e.getKey()) == Device.ACTIVE) {
                    most = ms;
                }
            }
        }
        return most;
    }

    /** The user did something on the resource. */
    void active(String username, String resource, Activity a) {
        long now = server.now();
        if (a.call() != null) {
            ended.put(Bounded.key(username, a.call()), true, now);
            callEnd(username, a.call(), null, "elsewhere", resource);
        }
        for (Activity.Read read : a.reads()) {
            String key = Bounded.key(username, read.chat());
            Long behind = behind(username, read, now);
            if (behind != null) { // read up to that message, no further
                Long before = readAt.get(key, now);
                readAt.put(key, before == null ? behind : Math.max(before, behind), now);
                continue;
            }
            if (a.sent() != null) {
                sent.put(Bounded.key(username, read.chat(), a.sent()), true, now);
            }
            boolean counted = counts.remove(key, now) != null;
            readAt.put(key, now, now);
            parked.values().removeIf(s -> s.r.username.equals(username) && read.chat().equals(s.chat));
            sealed.read(username, read.chat());
            if (counted) {
                readPushes(username, resource, read.chat(), now);
            }
            busy(username, read.chat(), resource, now);
        }
        if (a.busy() != null) {
            busy(username, a.busy(), resource, now);
        }
    }

    private void busy(String username, String chat, String resource, long now) {
        if (settings.graceMs() == 0) {
            return;
        }
        String key = Bounded.key(username, chat);
        Map<String, Long> at = present.get(key, now);
        at = at == null ? new HashMap<>() : at;
        at.values().removeIf(t -> t + settings.graceMs() <= now);
        if (at.size() < 100) {
            at.put(resource, now);
        }
        present.put(key, at, now);
    }

    /** The chat's notice goes on the other devices that ask for it and were pushed one. */
    private void readPushes(String username, String resource, String chat, long now) {
        if (!settings.readPush()) {
            return;
        }
        for (Registration r : List.copyOf(store.of(username))) {
            String key = Bounded.key(username, chat, r.id);
            if (r.apush && r.read && r.key != null && !r.callsOnly() && !r.resource.equals(resource)
                && noticed.get(key, now) != null && server.device(username, r.resource) != Device.ACTIVE
                && !server.isAway(r.serviceDomain())) {
                noticed.remove(key, now);
                publish(r, summary("read", r).put("chat", chat).put("t", server.wall()), false);
            }
        }
    }

    // ---- calls ------------------------------------------------------------

    private void call(Registration r, Event e) {
        if (r.calls == null) {
            return;
        }
        long now = server.now();
        String id = e.callId();
        if (id != null && (ended.get(Bounded.key(r.username, id), now) != null
            || ended.get(Bounded.key(r.username, id, e.bare()), now) != null)) {
            return; // over before its push went
        }
        if (server.isAway(r.serviceDomain())) {
            if (id != null) { // the end of one without an id is not known here
                park(Bounded.key(r.id, "call", id), r, e, false, Why.AWAY, now);
            }
            return;
        }
        if (!allowed(r, true)) {
            return;
        }
        if (id != null) {
            String key = Bounded.key(r.username, id);
            Call c = calls.get(key, now);
            if (c == null || !c.caller.equals(e.bare())) {
                c = new Call(e.bare(), new LinkedHashSet<>());
            }
            c.registrations.add(r.id);
            calls.put(key, c, now);
        }
        JSONObject s = summary("call", r).put("chat", e.bare()).put("id", id == null ? "" : id)
            .put("media", e.media()).put("t", server.wall());
        publish(r, named(s, r.username, e.bare(), e.name()), true);
    }

    /** The caller gave the call up, or finished it. */
    void retracted(String username, String caller, String id, boolean finished) {
        ended.put(Bounded.key(username, id, caller), true, server.now());
        callEnd(username, id, caller, finished ? "elsewhere" : "retracted", null);
    }

    /** The devices the call rang are told once that it is over. */
    private void callEnd(String username, String id, String caller, String reason, String except) {
        long now = server.now();
        String key = Bounded.key(username, id);
        Call c = calls.get(key, now);
        if (c == null || caller != null && !caller.equals(c.caller)) {
            return;
        }
        calls.remove(key, now);
        for (Registration r : List.copyOf(store.of(username))) {
            // iOS wants every VoIP push reported as a call: an app that is up hears the end itself
            if (c.registrations.contains(r.id) && r.key != null && !r.resource.equals(except)
                && !(r.callsOnly() && server.device(username, r.resource) == Device.ACTIVE)
                && !server.isAway(r.serviceDomain())) {
                publish(r, summary("callend", r).put("chat", c.caller).put("id", id).put("reason", reason)
                    .put("t", server.wall()), false);
            }
        }
    }

    // ---- subscription requests --------------------------------------------

    /** Someone asks to see the user's presence, and the user did not ask first. */
    void asked(String username, String from, String nick, String status) {
        long now = server.now();
        String requester = Jids.key(from);
        if (requester == null || requester.equals(account(username)) || asked.get(Bounded.key(username, requester), now) != null
            || server.isBlocked(username, from, true)) {
            return;
        }
        for (Registration r : List.copyOf(store.of(username))) {
            if (r.apush && !r.callsOnly() && server.device(username, r.resource) != Device.ACTIVE
                && !r.isMuted(requester, server.wall() / 1000) && busyMs(r, requester) == 0
                && !server.isAway(r.serviceDomain()) && allowed(r, false)) {
                publish(r, named(summary("subscribe", r).put("chat", requester), username, requester, nick)
                    .putOpt("status", status), true);
                asked.put(Bounded.key(username, requester), true, now);
            }
        }
    }

    /** The user answered the request, or removed the contact: the next one is pushed again. */
    void answeredRequest(String username, String requester) {
        asked.remove(Bounded.key(username, requester), server.now());
    }

    // ---- sessions ----------------------------------------------------------

    /** The held session at the resource ends soon: its device is woken to come back. */
    void wake(String username, String resource) {
        for (Registration r : at(username, resource)) {
            if (!r.callsOnly() && !server.isAway(r.serviceDomain()) && allowed(r, false)) {
                if (r.apush) {
                    publish(r, summary("wake", r), false);
                } else {
                    send(r, null, false);
                }
            }
        }
    }

    /** The device's app came to the front (XEP-0352). */
    void inUse(String username, String resource) {
        sealed.inUse(username, resource);
    }

    // ---- registrations ----------------------------------------------------

    /** Keeps a client's enable; the reason when it is refused, BUSY for one to try again later. */
    String enable(String username, String resource, String service, String node, Element form) {
        if (!allowed("e" + username, BURST, EVERY)) {
            return BUSY;
        }
        JID jid = Jids.parse(service);
        if (jid == null || jid.getResource() != null) {
            return "the App Server is no JID";
        }
        String domain = Jids.key(jid.getDomain());
        String ours = server.domain();
        // published to in this server's name: of its own services only an App Server connected as a component
        if (domain.equals(ours) || domain.endsWith("." + ours)
            && (jid.getNode() != null || !domain.equals("push." + ours) && !server.isComponent(domain))) {
            return "an address of this server is no App Server";
        }
        if (domain.equals("push." + ours) && !Registration.isApush(form) && !settings.plain()) {
            return "this push service takes apush registrations only";
        }
        long now = server.wall();
        List<Registration> all = store.of(username);
        String id = Registration.id(username, jid.toString(), node);
        Registration old = all.stream().filter(o -> o.id.equals(id)).findFirst().orElse(null);
        Registration r;
        try {
            r = Registration.of(username, jid.toString(), node, resource, form, old == null ? now : old.created, now);
        } catch (Registration.Refused e) {
            return e.getMessage();
        }
        if (!store.put(r)) {
            return "the registration cannot be kept now";
        }
        if (old != null && !old.resource.equals(resource)) {
            left(username, old.resource);
        }
        // the same install's earlier token goes; without a module there is no telling its tokens apart
        for (Registration o : all) {
            if (!o.id.equals(id) && r.apush && o.apush && r.module != null && r.module.equals(o.module)
                && o.service.equals(r.service) && o.resource.equals(resource)) {
                Log.info("Replacing {}'s registration {}: a new token", username, o);
                drop(o);
            }
        }
        List<Registration> left = new ArrayList<>(store.of(username));
        left.sort(Comparator.comparingLong(o -> o.updated));
        for (int i = 0; i < left.size() - settings.maxRegistrations(); i++) {
            if (!left.get(i).id.equals(id)) {
                Log.info("{} has too many registrations: {} goes, enabled longest ago", username, left.get(i));
                drop(left.get(i));
            }
        }
        server.registered(username, resource, true);
        sealed.connected(username, resource);
        return null;
    }

    /** Removes the App Server's registration of the node, or all of its without one. */
    void disable(String username, String service, String node) {
        JID jid = Jids.parse(service);
        String s = jid == null ? service : jid.toString();
        for (Registration r : List.copyOf(store.of(username))) {
            if (r.service.equals(s) && (node == null || r.node.equals(node))) {
                drop(r);
            }
        }
    }

    void drop(Registration r) {
        store.delete(r);
        parked.values().removeIf(s -> s.r.id.equals(r.id));
        sealed.drop(r);
        left(r.username, r.resource);
    }

    private void left(String username, String resource) {
        if (at(username, resource).isEmpty()) {
            server.registered(username, resource, false);
        }
    }

    private List<Registration> at(String username, String resource) {
        return store.of(username).stream().filter(r -> r.resource.equals(resource)).toList();
    }

    Registration now(Registration r) {
        return store.of(r.username).stream().filter(o -> o.id.equals(r.id)).findFirst().orElse(null);
    }

    /** The App Server's answer to a push: a registration it refuses for good goes. */
    void answered(Registration r, String from, String type, String condition) {
        Registration kept = isRefusal(r, from, type, condition) && !isAnothers(r) ? now(r) : null;
        if (kept != null) {
            Log.info("{} refused a push of {}'s ({}), dropping the registration {}", r.service, r.username, condition, r);
            drop(kept);
        }
    }

    /** Its App Server is this server's own, whose name another has for now: that one knows nothing of ours. */
    private boolean isAnothers(Registration r) {
        return settings.plain() && Jids.key(r.serviceDomain()).equals("push." + server.domain());
    }

    /**
     * What Prosody's mod_apush drops for, and apushd means by it: no valid
     * secret, a dead token. Not a wait, not what a server on the way (this
     * one too) says when the App Server is not reached.
     */
    static boolean isRefusal(Registration r, String from, String type, String condition) {
        return r.service.equals(from) && !"wait".equals(type)
            && Set.of("forbidden", "item-not-found", "not-acceptable", "policy-violation").contains(String.valueOf(condition));
    }

    /** An account is gone: whoever has its name next begins without its unread messages. */
    void forget(String user) {
        counts.forget(user);
        pushed.forget(user);
        readAt.forget(user);
    }
}
