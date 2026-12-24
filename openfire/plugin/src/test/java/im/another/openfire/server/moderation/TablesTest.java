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
package im.another.openfire.server.moderation;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;

import static im.another.openfire.server.moderation.Samples.*;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The two tables, on HSQLDB, with the columns of Openfire's and the Monitoring plugin's scripts that matter here. */
class TablesTest {
    private static final String URL = "jdbc:hsqldb:mem:moderation";
    private Connection c;
    private boolean monitoring = true;
    private final Tables tables = new Tables(() -> DriverManager.getConnection(URL, "sa", ""), () -> monitoring);

    @BeforeEach
    void make() throws Exception {
        c = DriverManager.getConnection(URL, "sa", "");
        try (Statement s = c.createStatement()) {
            s.execute("CREATE TABLE ofMucConversationLog (roomID BIGINT NOT NULL, messageID BIGINT NOT NULL, subject VARCHAR(255), body LONGVARCHAR, stanza LONGVARCHAR)");
            s.execute("CREATE TABLE ofMessageArchive (messageID BIGINT, toJID VARCHAR(1024) NOT NULL, body LONGVARCHAR, stanza LONGVARCHAR, isPMforJID VARCHAR(1024))");
        }
    }

    @AfterEach
    void drop() throws Exception {
        try (Statement s = c.createStatement()) {
            s.execute("SHUTDOWN");
        }
    }

    private void log(long room, long row, String stanza) throws Exception {
        try (PreparedStatement s = c.prepareStatement("INSERT INTO ofMucConversationLog VALUES (?, ?, NULL, 'secret', ?)")) {
            s.setLong(1, room);
            s.setLong(2, row);
            s.setString(3, stanza);
            s.executeUpdate();
        }
    }

    private void archive(long row, String to, String stanza, String pm) throws Exception {
        try (PreparedStatement s = c.prepareStatement("INSERT INTO ofMessageArchive VALUES (?, ?, 'secret', ?, ?)")) {
            s.setLong(1, row);
            s.setString(2, to);
            s.setString(3, stanza);
            s.setString(4, pm);
            s.executeUpdate();
        }
    }

    private String row(String table, long id) throws Exception {
        try (Statement s = c.createStatement(); ResultSet rs = s.executeQuery("SELECT body, stanza FROM " + table + " WHERE messageID=" + id)) {
            assertTrue(rs.next());
            return rs.getString(1) + "|" + rs.getString(2);
        }
    }

    @Test
    void theRowBecomesATombstoneInBoth() throws Exception {
        log(7, 1, MESSAGE);
        archive(11, ROOM.toString(), MESSAGE, null);
        assertTrue(tables.bury(JOB));
        for (String left : new String[] {row("ofMucConversationLog", 1), row("ofMessageArchive", 11)}) {
            assertTrue(left.startsWith("null|") && left.contains("retracted") && left.contains(ID) && !left.contains("secret"), left);
        }
        String once = row("ofMessageArchive", 11);
        assertTrue(tables.bury(JOB), "done already");
        assertEquals(once, row("ofMessageArchive", 11));
    }

    @Test
    void otherRowsStay() throws Exception {
        String quote = "<message type='groupchat'><body>secret " + ID + "</body><stanza-id xmlns='urn:xmpp:sid:0' id='x' by='" + ROOM + "'/></message>";
        log(7, 2, quote);
        log(8, 3, MESSAGE);
        archive(12, ROOM.toString(), quote, null);
        archive(13, "other@conference.example.com", MESSAGE, null);
        archive(14, ROOM.toString(), MESSAGE, "bob@example.com");
        assertFalse(tables.bury(JOB));
        for (int i = 2; i <= 3; i++) {
            assertTrue(row("ofMucConversationLog", i).startsWith("secret|"));
        }
        for (int i = 12; i <= 14; i++) {
            assertTrue(row("ofMessageArchive", i).startsWith("secret|"));
        }
    }

    @Test
    void manyThatQuoteTheIdDoNotHideIt() throws Exception {
        log(7, 1, MESSAGE);
        archive(1, ROOM.toString(), MESSAGE, null);
        for (int i = 2; i < 50; i++) {
            archive(i, ROOM.toString(), "<message><body>" + ID + "</body></message>", null);
        }
        assertTrue(tables.bury(JOB));
        assertTrue(row("ofMessageArchive", 1).startsWith("null|"));
    }

    @Test
    void oneNotWrittenYetIsNotDone() throws Exception {
        log(7, 1, MESSAGE);
        assertFalse(tables.bury(JOB));
        archive(11, ROOM.toString(), MESSAGE, null);
        assertTrue(tables.bury(JOB));
    }

    @Test
    void withoutMonitoringItsTableIsNotAskedFor() throws Exception {
        try (Statement s = c.createStatement()) {
            s.execute("DROP TABLE ofMessageArchive");
        }
        log(7, 1, MESSAGE);
        assertThrows(SQLException.class, () -> tables.bury(JOB));
        monitoring = false;
        assertTrue(tables.bury(JOB));
    }
}
