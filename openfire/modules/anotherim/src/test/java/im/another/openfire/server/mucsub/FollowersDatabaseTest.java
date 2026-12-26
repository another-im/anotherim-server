/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import im.another.openfire.server.DatabaseTest;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.mucsub.Followers.Follower;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;

import java.sql.SQLException;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;

@EnabledIfEnvironmentVariable(named = DatabaseTest.URL, matches = ".+")
class FollowersDatabaseTest extends DatabaseTest {
    private static final String HALL = "hall@conference.example.com";
    private static final String POND = "pond@conference.example.com";
    private static final String ANN = "ann@example.com";
    private static final String BOB = "bob@example.com";

    /** What happens as it is asked whether one may follow: "username room". */
    private final Map<String, Runnable> meanwhile = new HashMap<>();
    private Followers followers;

    @BeforeEach
    void tables() throws Exception {
        Sql.define("DROP TABLE IF EXISTS anotherim_followers, anotherim_seats",
            "DELETE FROM ofPubsubItem",
            "CREATE TABLE anotherim_seats (username text NOT NULL, resource text NOT NULL, room text NOT NULL, PRIMARY KEY (username, resource, room))");
        followers = again();
    }

    private static Followers again() throws SQLException {
        Followers f = new Followers();
        f.open();
        return f;
    }

    private static void seat(String username, String resource, String room) throws SQLException {
        Sql.update("INSERT INTO anotherim_seats VALUES (?, ?, ?)", username, resource, room);
    }

    /** A bookmark to be entered by itself, or not. */
    private static void bookmark(String username, String room, String nick, boolean entered) throws SQLException {
        Sql.update("INSERT INTO ofPubsubItem VALUES (?, 'urn:xmpp:bookmarks:1', ?, ?, '000000000000001', ?)", username + "@example.com", room,
            username + "@example.com", "<conference xmlns='urn:xmpp:bookmarks:1' autojoin='" + (entered ? "true" : "false") + "'>"
                + (nick == null ? "" : "<nick>" + nick + "</nick>") + "</conference>");
    }

    private void takeOver() throws SQLException {
        followers.seatsAreThere("example.com");
        new FormerSeats(followers, "example.com", (username, room) -> {
            meanwhile.getOrDefault(username + " " + room, () -> { }).run();
            return !username.equals("banned");
        }).takeOver();
    }

    @Test
    void theyAreThereAfterARestart() throws Exception {
        followers.put(HALL, ANN, new Follower("ann", null));
        followers.put(HALL, ANN, new Follower("anna", "mark"));
        followers.put(HALL, BOB, new Follower("bob", null));
        followers.put(POND, ANN, new Follower("ann", null));
        assertEquals(new Follower("anna", "mark"), again().get(HALL, ANN));
        followers.remove(HALL, BOB);
        assertEquals(Map.of(ANN, new Follower("anna", "mark")), again().of(HALL));
        followers.removePerson(ANN);
        assertEquals(Map.of(), again().of(HALL));
        followers.put(POND, BOB, new Follower("bob", null));
        followers.removeRoom(POND);
        assertEquals(0, count("SELECT count(*) FROM anotherim_followers"));
    }

    @Test
    void aSeatWhoseRoomIsToBeEnteredBecomesASubscriptionOnce() throws Exception {
        seat("ann", "phone", HALL);
        seat("ann", "tablet", HALL);
        seat("ann", "phone", POND);
        seat("bob", "phone", HALL);
        seat("banned", "phone", HALL);
        bookmark("ann", HALL, "annie", true);
        bookmark("ann", POND, "annie", false);
        bookmark("bob", HALL, null, true);
        bookmark("banned", HALL, null, true);
        assertTrue(FormerSeats.any());
        takeOver();
        for (Followers f : List.of(followers, again())) {
            assertEquals(Map.of(ANN, new Follower("annie", null), BOB, new Follower("bob", null)), f.of(HALL));
            assertEquals(Map.of(), f.of(POND));
        }
        assertFalse(FormerSeats.any());
        followers.remove(HALL, ANN);
        assertNull(followers.get(HALL, ANN));
    }

    @Test
    void whoIsNoLongerOfTheRoomMeanwhileIsNotPutBack() throws Exception {
        for (String user : List.of("ann", "bob", "carol", "dave")) {
            seat(user, "phone", HALL);
            bookmark(user, HALL, null, true);
        }
        followers.put(HALL, BOB, new Follower("robert", null)); // the app was quicker
        meanwhile.put("ann " + HALL, () -> assertDoesNotThrow(() -> followers.remove(HALL, ANN)));
        meanwhile.put("carol " + HALL, () -> assertDoesNotThrow(() -> followers.removePerson("carol@example.com")));
        meanwhile.put("dave " + HALL, () -> assertDoesNotThrow(() -> followers.remove(HALL, "dave@elsewhere.example"))); // another dave
        takeOver();
        assertEquals(Map.of(BOB, new Follower("robert", null), "dave@example.com", new Follower("dave", null)), again().of(HALL));
    }

    @Test
    void brokenOffItGoesOnAtTheNextStart() throws Exception {
        seat("ann", "phone", HALL);
        seat("bob", "phone", HALL);
        bookmark("ann", HALL, null, true);
        bookmark("bob", HALL, null, true);
        meanwhile.put("ann " + HALL, () -> Thread.currentThread().interrupt());
        takeOver();
        assertTrue(FormerSeats.any());
        meanwhile.clear();
        followers = again();
        assertEquals(java.util.Set.of(ANN), followers.of(HALL).keySet());
        followers.remove(HALL, ANN); // she leaves before it goes on
        takeOver();
        assertEquals(java.util.Set.of(BOB), again().of(HALL).keySet());
        assertFalse(FormerSeats.any());
    }

    @Test
    void oneThatFailsHoldsUpNoOther() throws Exception {
        for (String user : List.of("ann", "bob")) {
            seat(user, "phone", HALL);
            bookmark(user, HALL, null, true);
        }
        seat("ann", "phone", "@@no address");
        meanwhile.put("ann " + HALL, () -> {
            throw new IllegalStateException("a test's");
        });
        takeOver();
        assertEquals(java.util.Set.of(BOB), again().of(HALL).keySet());
        assertEquals(1, count("SELECT count(*) FROM anotherim_seats"));
        meanwhile.clear();
        takeOver();
        assertEquals(java.util.Set.of(ANN, BOB), again().of(HALL).keySet());
        assertFalse(FormerSeats.any());
    }

    @Test
    void bookmarksThatCannotBeReadCostNoSeat() throws Exception {
        seat("ann", "phone", HALL);
        bookmark("ann", HALL, null, true);
        Sql.define("ALTER TABLE ofPubsubItem RENAME TO away");
        try {
            takeOver();
        } finally {
            Sql.define("ALTER TABLE away RENAME TO ofPubsubItem");
        }
        assertEquals(1, count("SELECT count(*) FROM anotherim_seats"));
        takeOver();
        assertEquals(java.util.Set.of(ANN), again().of(HALL).keySet());
    }

    @Test
    void readingWaitsForNoWrite() throws Exception {
        followers.put(HALL, ANN, new Follower("ann", null));
        Thread slow;
        synchronized (followers) { // as a write to a slow database
            java.util.List<Object> read = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
            slow = new Thread(() -> read.addAll(List.of(followers.any(HALL), followers.of(HALL).size(), followers.by(ANN).size(), followers.get(HALL, ANN))));
            slow.start();
            slow.join(5000);
            assertEquals(4, read.size());
        }
        slow.join();
    }
}
