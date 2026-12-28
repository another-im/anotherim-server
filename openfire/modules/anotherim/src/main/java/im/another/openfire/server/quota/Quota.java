/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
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
public final class Quota {
    record Usage(long pep, long vcard, long offline, long mam) {
        /** What nothing trims. */
        long kept() {
            return pep + vcard;
        }

        long total() {
            return pep + vcard + offline + mam;
        }
    }

    /** What an account uses of its limit, and the mark it was told of (Told). */
    record Use(String username, long bytes, long limit, int told) {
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
        Limits.define();
        Told.define();
        Sql.define("CREATE TABLE IF NOT EXISTS anotherim_archive_floor (jid text PRIMARY KEY, messageID bigint NOT NULL)");
    }

    /** Whether the accounts are in ofUser. Where another provider has them (LDAP) the other end of a message would count as gone. */
    public static boolean ownAccounts() throws SQLException {
        return Sql.query("SELECT 1 FROM ofProperty WHERE name = 'provider.user.className' AND propValue NOT LIKE '%.DefaultUserProvider'", rs -> 1).isEmpty();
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

    /** The accounts with an archive whose total is past their own limit, or without one past LIMIT. */
    static List<String> past(String domain, long limit) throws SQLException {
        return near(domain, limit).stream().filter(a -> a.bytes() > a.limit()).map(Use::username).toList();
    }

    /** The accounts with an archive that use 80 per cent of that or more, and all that were told of a mark. */
    static List<Use> near(String domain, long limit) throws SQLException {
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
            offline AS (SELECT username, sum(octet_length(stanza)) AS bytes FROM ofOffline GROUP BY username),
            account AS (
              SELECT u.username, mam.jid IS NOT NULL AS archive, coalesce(l.bytes, ?) AS most, coalesce(t.mark, 0) AS mark,
                     coalesce(mam.bytes, 0) + coalesce(pep.bytes, 0) + coalesce(o.bytes, 0) + coalesce(octet_length(v.vcard), 0) AS bytes
                FROM ofUser u LEFT JOIN mam ON mam.jid = u.username || '@' || ?
                LEFT JOIN pep ON pep.jid = u.username || '@' || ? LEFT JOIN offline o ON o.username = u.username
                LEFT JOIN ofVCard v ON v.username = u.username
                LEFT JOIN anotherim_quota_told t ON t.username = u.username
                LEFT JOIN anotherim_account_limit l ON l.username = u.username AND l.what = 'messages')
            SELECT username, bytes, most, mark FROM account
             WHERE archive AND most >= 0 AND bytes >= most * 0.8 OR mark > 0
             ORDER BY username""", rs -> new Use(rs.getString(1), rs.getLong(2), rs.getLong(3) < 0 ? Limits.NONE : rs.getLong(3), rs.getInt(4)),
            limit, domain, domain);
    }

    /** Lets the oldest messages of an account go until it is within LIMIT, or has no archive. */
    static Trimmed trim(String username, String domain, long limit) throws SQLException {
        if (!ownAccounts()) {
            return Trimmed.NOTHING;
        }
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
        Sql.update(delete(ALONE), f.id(), jid, jid, domain, domain, jid);
        return new Trimmed(f.messages(), f.bytes());
    }

    /** An account's messages up to an id that its other end does not see: the id, its address twice, the domain twice, its address. */
    private static final String ALONE = """
        SELECT m.ctid FROM ofMessageArchive m JOIN ofConversation c ON c.conversationID = m.conversationID
         WHERE c.room IS NULL AND m.messageID <= ? AND (m.fromJID = ? OR m.toJID = ?)
           AND NOT EXISTS (
             SELECT 1 FROM ofUser u LEFT JOIN anotherim_archive_floor f ON f.jid = u.username || '@' || ?
              WHERE u.username || '@' || ? = CASE WHEN m.fromJID = ? THEN m.toJID ELSE m.fromJID END
                AND coalesce(f.messageID, -1) < m.messageID)""";

    /** Private messages of a room between an account, its address twice, and somebody who has none here: the address, the domain. */
    private static final String PRIVATE_ALONE = """
        SELECT m.ctid FROM ofMessageArchive m
         WHERE m.isPMforJID IS NOT NULL AND (m.fromJID = ? OR m.isPMforJID = ?)
           AND NOT EXISTS (
             SELECT 1 FROM ofUser u WHERE u.username || '@' || ? = CASE WHEN m.fromJID = ? THEN m.isPMforJID ELSE m.fromJID END)""";

    /** How many messages of a deleted account nobody can see any more. */
    public static long unseen(String jid, String domain) throws SQLException {
        return !readable() ? 0 : Sql.query("SELECT (SELECT count(*) FROM (" + ALONE + ") a) + (SELECT count(*) FROM (" + PRIVATE_ALONE + ") p)",
            rs -> rs.getLong(1), Long.MAX_VALUE, jid, jid, domain, domain, jid, jid, jid, domain, jid).get(0);
    }

    /** The rows a query names, by the row itself: Monitoring keeps no messageID unique, nor an index on it. */
    private static String delete(String rows) {
        return "DELETE FROM ofMessageArchive WHERE ctid = ANY(ARRAY(" + rows + "))";
    }

    /** They go. */
    public static void letGo(Sql.Tx tx, String jid, String domain) throws SQLException {
        if (readable()) {
            tx.update(delete(ALONE), Long.MAX_VALUE, jid, jid, domain, domain, jid);
            tx.update(delete(PRIVATE_ALONE), jid, jid, domain, jid);
        }
    }

    private static boolean readable() throws SQLException {
        return archived() && Sql.query("SELECT to_regclass('anotherim_archive_floor') IS NOT NULL", rs -> rs.getBoolean(1)).get(0);
    }

    /** A name is given to somebody else: what is archived under its address was another's, and does not count for them. */
    public static void begin(Sql.Tx tx, String jid) throws SQLException {
        if (readable()) {
            tx.update("INSERT INTO anotherim_archive_floor (jid, messageID) SELECT ?, max(messageID) FROM ofMessageArchive"
                + " WHERE fromJID = ? OR toJID = ? HAVING max(messageID) IS NOT NULL"
                + " ON CONFLICT (jid) DO UPDATE SET messageID = greatest(anotherim_archive_floor.messageID, EXCLUDED.messageID)", jid, jid, jid);
        }
    }

    /** The floors of accounts that are gone. */
    static void forget(String domain) throws SQLException {
        Sql.update("DELETE FROM anotherim_archive_floor f WHERE NOT EXISTS"
            + " (SELECT 1 FROM ofUser u WHERE f.jid = u.username || '@' || ?)"
            + (Sql.query("SELECT to_regclass('anotherim_archive_start') IS NOT NULL", rs -> rs.getBoolean(1)).get(0)
                ? " AND NOT EXISTS (SELECT 1 FROM anotherim_archive_start s WHERE s.jid = f.jid)" : ""), domain); // a freed name nobody has yet
    }
}
