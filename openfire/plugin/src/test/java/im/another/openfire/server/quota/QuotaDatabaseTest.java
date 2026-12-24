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
        Sql.define("DROP TABLE IF EXISTS anotherim_archive_floor, ofMessageArchive, ofConversation",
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
