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

import org.dom4j.Element;
import org.jivesoftware.util.SAXReaderUtil;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.function.BooleanSupplier;

/**
 * Where a room's messages are kept: the Monitoring plugin's archive, when it is installed, and Openfire's own log, which
 * fills the history after a restart. A tombstone takes the row's place, so that its id and order stay.
 */
final class Tables {
    interface Database {
        Connection connect() throws SQLException;
    }

    /** A message that is quoted by others came before them: the first rows that hold its id are enough. */
    private static final int ROWS = 5;
    private static final int SECONDS = 60;

    private final Database database;
    private final BooleanSupplier monitoring;

    Tables(Database database, BooleanSupplier monitoring) {
        this.database = database;
        this.monitoring = monitoring;
    }

    /** Whether the message is gone wherever it is kept; false when some place does not have it (yet). */
    boolean bury(Moderation.Job job) throws SQLException {
        try (Connection c = database.connect()) {
            boolean log = bury(c, job, "SELECT messageID, stanza FROM ofMucConversationLog WHERE roomID=? AND stanza LIKE ? ORDER BY messageID",
                "UPDATE ofMucConversationLog SET subject=NULL, body=NULL, stanza=? WHERE messageID=? AND roomID=?", job.number());
            boolean archive = !monitoring.getAsBoolean() || bury(c, job,
                "SELECT messageID, stanza FROM ofMessageArchive WHERE toJID=? AND stanza LIKE ? AND isPMforJID IS NULL ORDER BY messageID",
                "UPDATE ofMessageArchive SET body=NULL, stanza=? WHERE messageID=? AND toJID=?", job.room().toString());
            return log && archive;
        }
    }

    private static boolean bury(Connection c, Moderation.Job job, String select, String update, Object room) throws SQLException {
        try (PreparedStatement s = c.prepareStatement(select)) {
            s.setQueryTimeout(SECONDS);
            s.setMaxRows(ROWS);
            s.setObject(1, room);
            s.setString(2, "%" + job.request().id() + "%");
            try (ResultSet rs = s.executeQuery()) {
                while (rs.next()) {
                    long row = rs.getLong(1);
                    Element message = parse(rs.getString(2));
                    if (message == null || !Stanzas.has(message, job.room(), job.request().id())) {
                        continue;
                    }
                    Element left = job.tombstone(message);
                    if (left != null) {
                        try (PreparedStatement u = c.prepareStatement(update)) {
                            u.setString(1, left.asXML());
                            u.setLong(2, row);
                            u.setObject(3, room);
                            u.executeUpdate();
                        }
                    }
                    return true;
                }
            }
        }
        return false;
    }

    private static Element parse(String stanza) throws SQLException {
        try {
            return SAXReaderUtil.readRootElement(stanza);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new SQLException("interrupted");
        } catch (Exception e) {
            return null;
        }
    }
}
