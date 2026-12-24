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

import im.another.openfire.server.common.Sql;

import java.sql.SQLException;
import java.util.List;

/**
 * What the server keeps for one account, in bytes of serialised XML, and the oldest of its archive let go: the SQL.
 *
 * Openfire's archive (the Monitoring plugin's) has one row for a message, whoever of its two ends has an account here. So
 * an account's archive begins after its floor (anotherim_archive_floor), and a row goes once it is below the floor of
 * every account it belongs to: each row there is counted, within its limit, by one account at least. A room's messages
 * are the room's.
 */
final class Quota {
    record Usage(long pep, long vcard, long offline, long mam) {
        /** What nothing trims. */
        long kept() {
            return pep + vcard;
        }

        long total() {
            return pep + vcard + offline + mam;
        }
    }

    record Trimmed(int messages, long bytes) {
        static final Trimmed NOTHING = new Trimmed(0, 0);
    }

    /** The messages of an account above its floor: its address, four times. */
    private static final String ARCHIVE = """
        SELECT m.messageID, octet_length(coalesce(m.stanza, m.body, '')) AS bytes
          FROM ofMessageArchive m JOIN ofConversation c ON c.conversationID = m.conversationID
         WHERE (m.fromJID = ? OR m.toJID = ?) AND c.room IS NULL
           AND m.messageID > coalesce((SELECT f.messageID FROM anotherim_archive_floor f WHERE f.jid = ?), -1)""";

    private Quota() {
    }

    static void define() throws SQLException {
        Sql.define("CREATE TABLE IF NOT EXISTS anotherim_archive_floor (jid text PRIMARY KEY, messageID bigint NOT NULL)");
    }

    /** The Monitoring plugin makes its tables when it is first loaded. */
    static boolean archived() throws SQLException {
        return Sql.query("SELECT to_regclass('ofmessagearchive') IS NOT NULL", rs -> rs.getBoolean(1)).get(0);
    }

    /** Personal nodes, private storage among them (Openfire keeps it in one), and the vCard. */
    static long kept(String username, String jid) throws SQLException {
        return Sql.query("SELECT (SELECT coalesce(sum(octet_length(payload)), 0) FROM ofPubsubItem WHERE serviceID = ?)"
            + " + (SELECT coalesce(sum(octet_length(vcard)), 0) FROM ofVCard WHERE username = ?)",
            rs -> rs.getLong(1), jid, username).get(0);
    }

    static Usage usage(String username, String jid) throws SQLException {
        long mam = archived() ? Sql.query("SELECT coalesce(sum(bytes), 0) FROM (" + ARCHIVE + ") a", rs -> rs.getLong(1),
            jid, jid, jid).get(0) : 0;
        return Sql.query("SELECT (SELECT coalesce(sum(octet_length(payload)), 0) FROM ofPubsubItem WHERE serviceID = ?),"
            + " (SELECT coalesce(sum(octet_length(vcard)), 0) FROM ofVCard WHERE username = ?),"
            + " (SELECT coalesce(sum(octet_length(stanza)), 0) FROM ofOffline WHERE username = ?)",
            rs -> new Usage(rs.getLong(1), rs.getLong(2), rs.getLong(3), mam), jid, username, username).get(0);
    }

    /**
     * What a publish of items IDS into NODE takes away: those there with the same ids, and the oldest that the node's
     * max_items then puts out.
     */
    static long replaced(String jid, String node, List<String> ids) throws SQLException {
        String[] given = ids.toArray(new String[0]);
        return Sql.query("""
            SELECT coalesce(sum(bytes), 0) FROM (
              SELECT octet_length(i.payload) AS bytes, i.id = ANY(string_to_array(?, E'\\x01')) AS same,
                     count(*) FILTER (WHERE NOT i.id = ANY(string_to_array(?, E'\\x01'))) OVER (ORDER BY i.creationDate DESC, i.id) AS newer,
                     (SELECT n.maxItems FROM ofPubsubNode n WHERE n.serviceID = i.serviceID AND n.nodeID = i.nodeID) AS most
                FROM ofPubsubItem i WHERE i.serviceID = ? AND i.nodeID = ?) t
             WHERE same OR (most >= 0 AND newer > most - ?)""", rs -> rs.getLong(1),
            String.join("\u0001", given), String.join("\u0001", given), jid, node, given.length).get(0);
    }

    /** The accounts with an archive whose total is past LIMIT. */
    static List<String> past(String domain, long limit) throws SQLException {
        if (!archived()) {
            return List.of();
        }
        return Sql.query("""
            WITH mine AS (
              SELECT m.messageID, m.fromJID, m.toJID, octet_length(coalesce(m.stanza, m.body, '')) AS bytes
                FROM ofMessageArchive m JOIN ofConversation c ON c.conversationID = m.conversationID WHERE c.room IS NULL),
            mam AS (
              SELECT e.jid, sum(e.bytes) AS bytes FROM (
                SELECT fromJID AS jid, messageID, bytes FROM mine
                UNION ALL SELECT toJID, messageID, bytes FROM mine WHERE toJID <> fromJID) e
                LEFT JOIN anotherim_archive_floor f ON f.jid = e.jid
               WHERE e.messageID > coalesce(f.messageID, -1) GROUP BY e.jid),
            pep AS (SELECT serviceID AS jid, sum(octet_length(payload)) AS bytes FROM ofPubsubItem GROUP BY serviceID),
            offline AS (SELECT username, sum(octet_length(stanza)) AS bytes FROM ofOffline GROUP BY username)
            SELECT u.username FROM ofUser u JOIN mam ON mam.jid = u.username || '@' || ?
              LEFT JOIN pep ON pep.jid = mam.jid LEFT JOIN offline o ON o.username = u.username
              LEFT JOIN ofVCard v ON v.username = u.username
             WHERE mam.bytes + coalesce(pep.bytes, 0) + coalesce(o.bytes, 0) + coalesce(octet_length(v.vcard), 0) > ?
             ORDER BY u.username""", rs -> rs.getString(1), domain, limit);
    }

    /** Lets the oldest messages of an account go until it is within LIMIT, or has no archive. */
    static Trimmed trim(String username, String domain, long limit) throws SQLException {
        String jid = username + "@" + domain;
        long over = usage(username, jid).total() - limit;
        if (over <= 0 || !archived()) {
            return Trimmed.NOTHING;
        }
        record Floor(long id, int messages, long bytes) {
        }
        List<Floor> floor = Sql.query("SELECT messageID, n, run FROM (SELECT messageID, bytes, sum(bytes) OVER w AS run,"
            + " count(*) OVER w AS n FROM (" + ARCHIVE + ") a WINDOW w AS (ORDER BY messageID)) t"
            + " WHERE run - bytes < ? ORDER BY messageID DESC LIMIT 1",
            rs -> new Floor(rs.getLong(1), rs.getInt(2), rs.getLong(3)), jid, jid, jid, over);
        if (floor.isEmpty()) {
            return Trimmed.NOTHING;
        }
        Floor f = floor.get(0);
        Sql.update("INSERT INTO anotherim_archive_floor (jid, messageID) VALUES (?, ?)"
            + " ON CONFLICT (jid) DO UPDATE SET messageID = greatest(anotherim_archive_floor.messageID, EXCLUDED.messageID)", jid, f.id());
        Sql.update("""
            DELETE FROM ofMessageArchive m USING ofConversation c
             WHERE c.conversationID = m.conversationID AND c.room IS NULL AND m.messageID <= ? AND (m.fromJID = ? OR m.toJID = ?)
               AND NOT EXISTS (
                 SELECT 1 FROM ofUser u LEFT JOIN anotherim_archive_floor f ON f.jid = u.username || '@' || ?
                  WHERE u.username || '@' || ? = CASE WHEN m.fromJID = ? THEN m.toJID ELSE m.fromJID END
                    AND coalesce(f.messageID, -1) < m.messageID)""", f.id(), jid, jid, domain, domain, jid);
        return new Trimmed(f.messages(), f.bytes());
    }

    /** The floors of accounts that are gone. */
    static void forget(String domain) throws SQLException {
        Sql.update("DELETE FROM anotherim_archive_floor f WHERE NOT EXISTS"
            + " (SELECT 1 FROM ofUser u WHERE f.jid = u.username || '@' || ?)", domain);
    }
}
