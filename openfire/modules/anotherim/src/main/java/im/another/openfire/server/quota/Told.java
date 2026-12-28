/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import im.another.openfire.server.common.Sql;

import java.sql.SQLException;

/**
 * The mark, 80 or 95 per cent of its limit on messages, that an account's person was told of last (the table
 * anotherim_quota_told; none is 0). It is given up when the use is five points below it, not before: an account that moves
 * around a mark, or is trimmed to its limit every hour, is told once.
 */
final class Told {
    private Told() {
    }

    static void define() throws SQLException {
        Sql.define("CREATE TABLE IF NOT EXISTS anotherim_quota_told (username text PRIMARY KEY, mark integer NOT NULL)");
    }

    /** The mark after OLD. */
    static int mark(int old, long use, long limit) {
        if (limit == Limits.NONE) {
            return 0;
        }
        long p = use * 100;
        if (p >= limit * 95 || old == 95 && p >= limit * 90) {
            return 95;
        }
        return p >= limit * 80 || old > 0 && p >= limit * 75 ? 80 : 0;
    }

    /** Changes it from OLD; false when it is another by now. */
    static boolean change(String username, int old, int mark) throws SQLException {
        if (old == 0) {
            return Sql.update("INSERT INTO anotherim_quota_told (username, mark) VALUES (?, ?) ON CONFLICT DO NOTHING", username, mark) == 1;
        }
        return (mark == 0 ? Sql.update("DELETE FROM anotherim_quota_told WHERE username = ? AND mark = ?", username, old)
            : Sql.update("UPDATE anotherim_quota_told SET mark = ? WHERE username = ? AND mark = ?", mark, username, old)) == 1;
    }

    /** What to tell an account that uses USE bytes, or null; it is written down first, so nobody is told twice. */
    static String news(Quota.Use a, String domain) throws SQLException {
        int mark = mark(a.told(), a.bytes(), a.limit());
        return mark != a.told() && change(a.username(), a.told(), mark) && mark > a.told() ? text(domain, a.bytes(), a.limit()) : null;
    }

    /** Not that they are deleted: a message of two people here stays, for both, until both are past their limits. */
    static String text(String domain, long use, long limit) {
        String space = "our space for messages and personal data on " + domain + " is ";
        return (use > limit ? "Y" + space + "full (" + Limits.human(limit) + "). Your"
            : use * 100 / limit + " % of y" + space + "used (" + Limits.human(use) + " of " + Limits.human(limit) + "). When it is full, your")
            + " oldest messages may be deleted from the server; new ones still arrive.";
    }

    /** The marks of accounts that are gone. */
    static void forget() throws SQLException {
        Sql.update("DELETE FROM anotherim_quota_told t WHERE NOT EXISTS (SELECT 1 FROM ofUser u WHERE u.username = t.username)");
    }
}
