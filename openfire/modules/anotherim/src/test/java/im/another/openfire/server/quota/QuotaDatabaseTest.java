/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import im.another.openfire.server.DatabaseTest;
import im.another.openfire.server.common.Sql;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;

import java.sql.SQLException;
import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

/** The quota's SQL, on the archive's two tables as the Monitoring plugin makes them. */
@EnabledIfEnvironmentVariable(named = DatabaseTest.URL, matches = ".+")
class QuotaDatabaseTest extends DatabaseTest {
    private static final String D = "example.com";
    private long id;

    @BeforeEach
    void tables() throws Exception {
        Sql.define("DROP TABLE IF EXISTS anotherim_account_limit, anotherim_quota_told, anotherim_archive_floor, ofMessageArchive, ofConversation",
            "CREATE TABLE ofConversation (conversationID INTEGER PRIMARY KEY, room VARCHAR(1024) NULL)",
            "CREATE TABLE ofMessageArchive (messageID BIGINT NULL, conversationID INTEGER NOT NULL, fromJID VARCHAR(1024) NOT NULL,"
                + " toJID VARCHAR(1024) NOT NULL, stanza TEXT NULL, body TEXT NULL)",
            "INSERT INTO ofConversation VALUES (1, NULL), (2, 'room@conference.example.com')",
            "DELETE FROM ofPubsubItem", "DELETE FROM ofPubsubNode", "DELETE FROM ofVCard", "DELETE FROM ofOffline");
        Quota.define();
        for (String user : List.of("ann", "bob", "carol")) {
            account(user);
        }
    }

    private void message(int conversation, String from, String to, int bytes) throws SQLException {
        Sql.update("INSERT INTO ofMessageArchive VALUES (?, ?, ?, ?, ?, 'the body')", ++id, conversation, from, to, "x".repeat(bytes));
    }

    private static void item(String user, String node, String id, int bytes, long at) throws SQLException {
        Sql.update("INSERT INTO ofPubsubItem VALUES (?, ?, ?, ?, ?, ?)", user + "@" + D, node, id, user + "@" + D,
            String.format("%015d", at), "x".repeat(bytes));
    }

    private static long mam(String user) throws SQLException {
        return Quota.usage(user, user + "@" + D).mam();
    }

    private static int rows() throws SQLException {
        return count("SELECT count(*) FROM ofMessageArchive");
    }

    @Test
    void whatIsCounted() throws Exception {
        item("ann", "n", "1", 100, 1);
        Sql.update("INSERT INTO ofVCard VALUES ('ann', ?)", "x".repeat(20));
        Sql.update("INSERT INTO ofOffline VALUES ('ann', 1, '0', 7, ?)", "x".repeat(7));
        message(1, "ann@example.com", "bob@example.com", 1000);
        message(1, "eve@elsewhere.example", "ann@example.com", 500);
        message(1, "ann@example.com", "ann@example.com", 10); // a note to oneself, once
        message(2, "ann@example.com", "room@conference.example.com", 5000); // the room's
        assertEquals(new Quota.Usage(100, 20, 7, 1510), Quota.usage("ann", "ann@example.com"));
        assertEquals(120, Quota.kept("ann", "ann@example.com"));
        assertEquals(1000, mam("bob"));
    }

    @Test
    void theOldestGoAndNoMoreThanItTakes() throws Exception {
        for (int i = 0; i < 10; i++) {
            message(1, "eve@elsewhere.example", "ann@example.com", 100);
        }
        message(2, "ann@example.com", "room@conference.example.com", 5000);
        assertEquals(List.of("ann"), Quota.past(D, 750));
        assertEquals(new Quota.Trimmed(3, 300), Quota.trim("ann", D, 750));
        assertEquals(700, mam("ann"));
        assertEquals(8, rows());
        assertEquals(Quota.Trimmed.NOTHING, Quota.trim("ann", D, 750));
        assertEquals(List.of(), Quota.past(D, 750));
    }

    @Test
    void aMessageOfTwoAccountsStaysForTheOneWithinItsQuota() throws Exception {
        for (int i = 0; i < 4; i++) {
            message(1, "ann@example.com", "bob@example.com", 100);
        }
        item("ann", "n", "1", 300, 1);
        assertEquals(List.of("ann"), Quota.past(D, 500));
        assertEquals(new Quota.Trimmed(2, 200), Quota.trim("ann", D, 500));
        assertEquals(200, mam("ann"));
        assertEquals(400, mam("bob"));
        assertEquals(4, rows());
        assertEquals(new Quota.Trimmed(3, 300), Quota.trim("bob", D, 100));
        assertEquals(2, rows(), "the two below both floors went");
        remove("bob");
        Quota.forget(D);
        assertEquals(1, count("SELECT count(*) FROM anotherim_archive_floor"));
        assertEquals(new Quota.Trimmed(2, 200), Quota.trim("ann", D, 0));
        assertEquals(0, rows(), "a deleted account holds nothing");
        assertEquals(300, Quota.usage("ann", "ann@example.com").total(), "a personal node is never touched");
    }

    /** What the hourly run tells ann, who has an archive of BYTES, where everybody has LIMIT. */
    private String told(int bytes, long limit) throws SQLException {
        Sql.update("DELETE FROM ofMessageArchive WHERE fromJID LIKE 'eve@%'");
        if (bytes > 0) {
            message(1, "eve@elsewhere.example", "ann@example.com", bytes);
        }
        String news = null;
        for (Quota.Use a : Quota.near(D, limit)) {
            String text = Told.news(a, D);
            if (text != null) {
                assertEquals("ann", a.username());
                assertNull(news);
                news = text;
            }
        }
        return news;
    }

    private void quiet(long limit, int... bytes) throws SQLException {
        for (int n : bytes) {
            assertNull(told(n, limit), "at " + n);
        }
    }

    @Test
    void onceAtEachMark() throws Exception {
        String full = " When it is full, your oldest messages may be deleted from the server; new ones still arrive.";
        quiet(1000, 0, 790);
        assertEquals("80 % of your space for messages and personal data on example.com is used (800 bytes of 1000 bytes)." + full, told(800, 1000));
        quiet(1000, 800, 790, 810, 750, 800, 940, 740);
        assertTrue(told(810, 1000).startsWith("81 %"));
        assertTrue(told(950, 1000).startsWith("95 %"));
        quiet(1000, 940, 960, 900, 1000, 1200, 1100, 1300, 890);
        assertTrue(told(950, 1000).startsWith("95 %"));
        quiet(1000, 0);
        assertEquals(0, count("SELECT count(*) FROM anotherim_quota_told"), "given up without an archive too");
        assertEquals("Your space for messages and personal data on example.com is full (1000 bytes)."
            + " Your oldest messages may be deleted from the server; new ones still arrive.", told(1500, 1000));
    }

    @Test
    void byItsOwnLimitAndWithPersonalData() throws Exception {
        quiet(Limits.NONE, 5000);
        Limits.set(Limits.MESSAGES, "ann", 10_000);
        quiet(1000, 5000);
        assertTrue(told(8000, 1000).startsWith("80 %"));
        Limits.set(Limits.MESSAGES, "ann", Limits.NONE);
        quiet(1000, 90_000);
        assertEquals(0, count("SELECT count(*) FROM anotherim_quota_told"));
        Limits.set(Limits.MESSAGES, "ann", 500);
        assertTrue(told(400, Limits.NONE).startsWith("80 %"));
        Limits.reset(Limits.MESSAGES, "ann");
        quiet(Limits.NONE, 400);
        item("ann", "n", "1", 300, 1);
        assertTrue(told(500, 1000).startsWith("80 %"));
        remove("ann");
        Told.forget();
        assertEquals(0, count("SELECT count(*) FROM anotherim_quota_told"));
    }

    @Test
    void ofTwoWhoChangeAMarkOneDoes() throws Exception {
        for (int[] change : new int[][] {{0, 80}, {80, 95}, {95, 0}}) {
            assertTrue(Told.change("ann", change[0], change[1]));
            assertFalse(Told.change("ann", change[0], change[1]));
        }
    }

    @Test
    void whatAPublishReplaces() throws Exception {
        String ann = "ann@example.com";
        Sql.update("INSERT INTO ofPubsubNode (serviceID, nodeID, leaf, creationDate, modificationDate, deliverPayloads, persistItems, maxItems,"
            + " notifyConfigChanges, notifyDelete, notifyRetract, presenceBased, sendItemSubscribe, publisherModel, subscriptionEnabled, configSubscription,"
            + " accessModel, creator) VALUES (?, 'n', 1, '0', '0', 1, 1, 3, 0, 0, 0, 0, 0, 'open', 1, 0, 'open', ?)", ann, ann);
        item("ann", "n", "a", 1, 1);
        item("ann", "n", "b", 10, 2);
        item("ann", "n", "c", 100, 3);
        assertEquals(10, Quota.replaced(ann, "n", List.of("b")), "the same id");
        assertEquals(1, Quota.replaced(ann, "n", List.of("d")), "the oldest makes room");
        assertEquals(11, Quota.replaced(ann, "n", List.of("d", "e")));
        assertEquals(0, Quota.replaced(ann, "other", List.of("a")));
        Sql.update("UPDATE ofPubsubNode SET maxItems = -1");
        assertEquals(0, Quota.replaced(ann, "n", List.of("d")), "no limit of items");
    }
}
