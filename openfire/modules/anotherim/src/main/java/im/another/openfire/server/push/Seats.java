/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import im.another.openfire.server.common.Sql;
import org.dom4j.Element;
import org.jivesoftware.openfire.muc.MUCEventListener;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import java.sql.SQLException;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.BiConsumer;
import java.util.function.BiPredicate;
import java.util.function.Predicate;

/**
 * Which devices with a registration of another.im's were in which of Openfire's own rooms.
 * Such a room writes to those who sit in it alone, and a phone's session
 * ends minutes after it falls silent: from then on the room's messages are
 * looked at here for it. A seat is kept when the session ends, over a
 * restart too, until its registration goes, the room is destroyed or the
 * decision, which asks each time, finds the user of the room no more. Read on Openfire's threads, for a room under
 * its lock: the work itself is the lanes'.
 */
final class Seats implements MUCEventListener {
    private static final Logger Log = LoggerFactory.getLogger(Seats.class);
    static final int ROOMS_MAX = 1000;

    record Seat(String username, String resource) {
    }

    /** Where the seats are kept over a restart. */
    interface Table {
        default void read(BiConsumer<Seat, String> found) throws SQLException {
        }

        void add(Seat seat, String room) throws SQLException;

        void remove(Seat seat) throws SQLException;

        /** The account's in the room, whichever the device. */
        void remove(String username, String room) throws SQLException;

        void remove(String room) throws SQLException;
    }

    /** What a message in a room is given to; the seats are the live set, not to be gone through on Openfire's threads. */
    interface Sink {
        void inRoom(Set<Seat> seats, Element message);
    }

    /** Runs what may ask the database for the account, in order and not on this thread. */
    interface Later {
        void run(String username, Runnable task);
    }

    static final Table NOWHERE = new Table() {
        @Override
        public void add(Seat seat, String room) {
        }

        @Override
        public void remove(Seat seat) {
        }

        @Override
        public void remove(String username, String room) {
        }

        @Override
        public void remove(String room) {
        }
    };

    private final Map<String, Set<Seat>> rooms = new ConcurrentHashMap<>();
    private final Map<Seat, Set<String>> seats = new ConcurrentHashMap<>();
    private final Table table;
    private final Predicate<String> known;
    private final BiPredicate<String, String> registered;
    private final Later later;
    private final Sink sink;
    private final Lost full = new Lost(Log, "A device was in more than " + ROOMS_MAX + " rooms: {} do not ring it once its session has ended");

    /**
     * @param known      whether an account has a registration, any client's
     * @param registered whether the account has one of another.im's at the resource; asked later alone
     */
    Seats(Table table, Predicate<String> known, BiPredicate<String, String> registered, Later later, Sink sink) {
        this.table = table;
        this.known = known;
        this.registered = registered;
        this.later = later;
        this.sink = sink;
    }

    /** The table in PostgreSQL; on another database the seats last until a restart. */
    static Table table() throws SQLException {
        if (!Sql.available(Log, "The rooms a phone was in are forgotten at a restart: it hears of them again once its app was opened.")) {
            return NOWHERE;
        }
        Sql.define("CREATE TABLE IF NOT EXISTS anotherim_seats (username text NOT NULL, resource text NOT NULL, room text NOT NULL,"
                + " PRIMARY KEY (username, resource, room))",
            "CREATE INDEX IF NOT EXISTS anotherim_seats_room ON anotherim_seats (room)");
        return new Table() {
            @Override
            public void read(BiConsumer<Seat, String> found) throws SQLException {
                Sql.query("SELECT username, resource, room FROM anotherim_seats", rs -> {
                    found.accept(new Seat(rs.getString(1), rs.getString(2)), rs.getString(3));
                    return null;
                });
            }

            @Override
            public void add(Seat s, String room) throws SQLException {
                Sql.update("INSERT INTO anotherim_seats (username, resource, room) VALUES (?, ?, ?) ON CONFLICT DO NOTHING",
                    s.username, s.resource, room);
            }

            @Override
            public void remove(Seat s) throws SQLException {
                Sql.update("DELETE FROM anotherim_seats WHERE username = ? AND resource = ?", s.username, s.resource);
            }

            @Override
            public void remove(String username, String room) throws SQLException {
                Sql.update("DELETE FROM anotherim_seats WHERE username = ? AND room = ?", username, room);
            }

            @Override
            public void remove(String room) throws SQLException {
                Sql.update("DELETE FROM anotherim_seats WHERE room = ?", room);
            }
        };
    }

    void open() throws SQLException {
        table.read(this::found);
    }

    private void found(Seat seat, String room) {
        seats.computeIfAbsent(seat, s -> ConcurrentHashMap.newKeySet()).add(room);
        rooms.computeIfAbsent(room, r -> ConcurrentHashMap.newKeySet()).add(seat);
    }

    /** A device with a registration is in the room. */
    void take(Seat seat, String room) {
        Set<String> of = seats.computeIfAbsent(seat, s -> ConcurrentHashMap.newKeySet());
        if (of.contains(room)) {
            return;
        }
        if (of.size() >= ROOMS_MAX) {
            full.one();
            return;
        }
        found(seat, room);
        kept(() -> table.add(seat, room));
    }

    /** The device has no registration any more. */
    void leave(Seat seat) {
        Set<String> of = seats.remove(seat);
        if (of != null) {
            of.forEach(room -> without(room, seat));
            kept(() -> table.remove(seat));
        }
    }

    /**
     * The user is of the room no more. The table comes first: Openfire tells a bookmark that is gone and a database that
     * does not answer alike, and with the second the seats stay.
     */
    void leave(String username, String room) {
        try {
            table.remove(username, room);
        } catch (SQLException e) {
            Log.error("The rooms a phone was in cannot be written down: {}", e.getSQLState());
            return;
        }
        for (Seat seat : List.copyOf(rooms.getOrDefault(room, Set.of()))) {
            if (seat.username.equals(username)) {
                without(room, seat);
                seats.computeIfPresent(seat, (s, of) -> {
                    of.remove(room);
                    return of.isEmpty() ? null : of;
                });
            }
        }
    }

    /** The account is gone. */
    void leave(String username) {
        List.copyOf(seats.keySet()).stream().filter(s -> s.username.equals(username)).forEach(this::leave);
    }

    private void without(String room, Seat seat) {
        rooms.computeIfPresent(room, (r, of) -> {
            of.remove(seat);
            return of.isEmpty() ? null : of;
        });
    }

    private interface Change {
        void run() throws SQLException;
    }

    private static void kept(Change change) {
        try {
            change.run();
        } catch (SQLException e) {
            Log.error("The rooms a phone was in cannot be written down: {}", e.getSQLState());
        }
    }

    // ---- the rooms' events --------------------------------------------------

    @Override
    public void messageReceived(JID roomJID, JID user, String nickname, Message message) {
        Set<Seat> of = rooms.get(roomJID.toBareJID());
        if (of != null && message != null) {
            sink.inRoom(of, message.getElement().createCopy());
        }
    }

    @Override
    public void occupantJoined(JID roomJID, JID user, String nickname) {
        if (user != null && user.getResource() != null && known.test(user.getNode())) {
            Seat seat = new Seat(user.getNode(), user.getResource());
            Set<String> of = seats.get(seat);
            if (of == null || !of.contains(roomJID.toBareJID())) {
                later.run(seat.username, () -> {
                    if (registered.test(seat.username, seat.resource)) {
                        take(seat, roomJID.toBareJID());
                    }
                });
            }
        }
    }

    @Override
    public void roomDestroyed(long roomID, JID roomJID) {
        String room = roomJID.toBareJID();
        Set<Seat> of = rooms.remove(room);
        if (of != null) {
            of.forEach(s -> seats.computeIfPresent(s, (k, r) -> {
                r.remove(room);
                return r.isEmpty() ? null : r;
            }));
            later.run(room, () -> kept(() -> table.remove(room)));
        }
    }

    @Override
    public void roomCreated(long roomID, JID roomJID) {
    }

    @Override
    public void roomClearChatHistory(long roomID, JID roomJID) {
    }

    @Override
    public void occupantLeft(JID roomJID, JID user, String nickname) {
    }

    @Override
    public void occupantNickKicked(JID roomJID, String nickname) {
    }

    @Override
    public void nicknameChanged(JID roomJID, JID user, String oldNickname, String newNickname) {
    }

    @Override
    public void privateMessageRecieved(JID toJID, JID fromJID, Message message) {
    }

    @Override
    public void roomSubjectChanged(JID roomJID, JID user, String newSubject) {
    }
}
