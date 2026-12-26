/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import im.another.openfire.server.common.Sql;

import java.sql.SQLException;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Who follows which room: in memory, and in the table anotherim_followers. Rooms and people by their bare addresses. Every
 * line in every room asks, so what asks takes no lock; what changes is one at a time, the database first.
 */
class Followers {
    /** PASSWORD: the mark of the room's password he came with, or null. */
    record Follower(String nick, String password) {
    }

    private final Map<String, Map<String, Follower>> rooms = new ConcurrentHashMap<>();
    private final Map<String, Set<String>> people = new ConcurrentHashMap<>();

    static final String TABLE = "CREATE TABLE IF NOT EXISTS anotherim_followers (room text NOT NULL, jid text NOT NULL,"
        + " nick text NOT NULL, password text, PRIMARY KEY (room, jid))";

    void open() throws SQLException {
        Sql.define(TABLE, "CREATE INDEX IF NOT EXISTS anotherim_followers_jid ON anotherim_followers (jid)");
        Sql.query("SELECT room, jid, nick, password FROM anotherim_followers", rs -> {
            found(rs.getString(1), rs.getString(2), new Follower(rs.getString(3), rs.getString(4)));
            return null;
        });
    }

    synchronized void found(String room, String person, Follower f) {
        rooms.computeIfAbsent(room, r -> new ConcurrentHashMap<>()).put(person, f);
        people.computeIfAbsent(person, p -> ConcurrentHashMap.newKeySet()).add(room);
    }

    Map<String, Follower> of(String room) {
        return Map.copyOf(rooms.getOrDefault(room, Map.of()));
    }

    boolean any(String room) {
        return rooms.containsKey(room);
    }

    Follower get(String room, String person) {
        return rooms.getOrDefault(room, Map.of()).get(person);
    }

    /** The rooms PERSON follows, with the nicks. */
    Map<String, String> by(String person) {
        Map<String, String> nicks = new TreeMap<>();
        for (String room : people.getOrDefault(person, Set.of())) {
            Follower f = get(room, person);
            if (f != null) { // it may end just now
                nicks.put(room, f.nick);
            }
        }
        return nicks;
    }

    synchronized void put(String room, String person, Follower f) throws SQLException {
        store(room, person, f);
        found(room, person, f);
    }

    void remove(String room, String person) throws SQLException {
        if (seats != null || get(room, person) != null) {
            removeNow(room, person);
        }
    }

    private synchronized void removeNow(String room, String person) throws SQLException {
        leaveSeat(name(person), room);
        if (get(room, person) != null) {
            erase("room = ? AND jid = ?", room, person);
            gone(room, person);
        }
    }

    synchronized void removeRoom(String room) throws SQLException {
        if (seats != null) {
            unseat("room = ?", room);
        }
        if (any(room)) {
            erase("room = ?", room);
            List.copyOf(rooms.get(room).keySet()).forEach(person -> gone(room, person));
        }
    }

    synchronized void removePerson(String person) throws SQLException {
        if (seats != null) {
            unseat("username = ?", name(person));
        }
        if (people.containsKey(person)) {
            erase("jid = ?", person);
            List.copyOf(people.get(person)).forEach(room -> gone(room, person));
        }
    }

    private void gone(String room, String person) {
        rooms.computeIfPresent(room, (r, of) -> of.remove(person) != null && of.isEmpty() ? null : of);
        people.computeIfPresent(person, (p, of) -> of.remove(room) && of.isEmpty() ? null : of);
    }

    // ---- once, after 202612.2 (FormerSeats) -------------------------------------

    /** This server's domain while there are seats, else null. */
    private volatile String seats;

    synchronized void seatsAreThere(String domain) {
        seats = domain;
    }

    /** The username of an account here; of anybody else "", which has no seat. */
    private String name(String person) {
        return seats != null && person.endsWith("@" + seats) ? person.substring(0, person.indexOf('@')) : "";
    }

    synchronized void leaveSeat(String username, String room) throws SQLException {
        if (seats != null) {
            unseat("username = ? AND room = ?", username, room);
        }
    }

    /** The seat becomes a subscription, both in one; false when it is gone meanwhile, or the room is followed already. */
    synchronized boolean take(FormerSeats.Seat seat, String person, Follower f) throws SQLException {
        boolean taken = change(seat, person, f);
        if (taken) {
            found(seat.room(), person, f);
        }
        return taken;
    }

    synchronized void seatsAreGone() throws SQLException {
        seats = null;
        Sql.define("DROP TABLE anotherim_seats");
    }

    boolean change(FormerSeats.Seat seat, String person, Follower f) throws SQLException {
        return Sql.update("WITH gone AS (DELETE FROM anotherim_seats WHERE username = ? AND room = ? RETURNING room)"
            + " INSERT INTO anotherim_followers (room, jid, nick) SELECT DISTINCT room, ?::text, ?::text FROM gone ON CONFLICT DO NOTHING",
            seat.username(), seat.room(), person, f.nick) == 1;
    }

    void unseat(String which, Object... args) throws SQLException {
        Sql.update("DELETE FROM anotherim_seats WHERE " + which, args);
    }

    void store(String room, String person, Follower f) throws SQLException {
        Sql.update("INSERT INTO anotherim_followers (room, jid, nick, password) VALUES (?, ?, ?, ?)"
            + " ON CONFLICT (room, jid) DO UPDATE SET nick = excluded.nick, password = excluded.password", room, person, f.nick, f.password);
    }

    void erase(String which, Object... args) throws SQLException {
        Sql.update("DELETE FROM anotherim_followers WHERE " + which, args);
    }
}
