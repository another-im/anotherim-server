/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import im.another.openfire.server.common.Sql;

import java.sql.SQLException;
import java.util.List;
import java.util.Map;
import java.util.SortedMap;
import java.util.TreeMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * An account's limits in bytes: its own (the table anotherim_account_limit; -1 is unlimited), else the property's. Two
 * things have one: uploads, the files it sent, and messages, the archive and all that Quota counts with it.
 */
final class Limits {
    static final String UPLOADS = "uploads";
    static final String MESSAGES = "messages";
    static final long NONE = Long.MAX_VALUE;

    private static final long LARGEST = 1L << 53;
    private static final long LEAST_MESSAGES = 1L << 20;
    private static final Pattern SIZE = Pattern.compile("(0|[1-9][0-9]{0,15})([KMGT]?)");

    private Limits() {
    }

    static void define() throws SQLException {
        Sql.define("CREATE TABLE IF NOT EXISTS anotherim_account_limit (username text NOT NULL, what text NOT NULL,"
            + " bytes bigint NOT NULL, PRIMARY KEY (username, what))");
    }

    /** The property's for WHAT. One for messages that is absent or 0 is none, since it deletes; 0 for uploads is no uploads. */
    static long option(String what, String value) {
        try {
            long bytes = Long.parseLong(value == null ? "" : value.trim());
            return bytes < 0 || bytes == 0 && what.equals(MESSAGES) ? NONE : bytes;
        } catch (NumberFormatException e) {
            return NONE;
        }
    }

    /** The account's own, or null. */
    static Long own(String what, String username) throws SQLException {
        List<Long> found = Sql.query("SELECT bytes FROM anotherim_account_limit WHERE username = ? AND what = ?",
            rs -> rs.getLong(1), username, what);
        return found.isEmpty() ? null : limit(found.get(0));
    }

    /** Every account with one of its own. */
    static SortedMap<String, Map<String, Long>> all() throws SQLException {
        SortedMap<String, Map<String, Long>> all = new TreeMap<>();
        Sql.query("SELECT username, what, bytes FROM anotherim_account_limit", rs ->
            all.computeIfAbsent(rs.getString(1), u -> new TreeMap<>()).put(rs.getString(2), limit(rs.getLong(3))));
        return all;
    }

    private static long limit(long bytes) {
        return bytes < 0 ? NONE : bytes;
    }

    static void set(String what, String username, long limit) throws SQLException {
        Sql.update("INSERT INTO anotherim_account_limit (username, what, bytes) VALUES (?, ?, ?)"
            + " ON CONFLICT (username, what) DO UPDATE SET bytes = EXCLUDED.bytes", username, what, limit == NONE ? -1 : limit);
    }

    static void reset(String what, String username) throws SQLException {
        Sql.update("DELETE FROM anotherim_account_limit WHERE username = ? AND what = ?", username, what);
    }

    /** The limits of accounts that are gone. */
    static void forget() throws SQLException {
        Sql.update("DELETE FROM anotherim_account_limit l WHERE NOT EXISTS (SELECT 1 FROM ofUser u WHERE u.username = l.username)");
    }

    /**
     * `5G`, `500M`, `64K`, `1T`, a number of bytes, `unlimited`; 0 for uploads alone. A limit on messages deletes what is
     * past it, so one under 1M is taken for a slip.
     */
    static long parse(String what, String text) {
        if (text.equals("unlimited")) {
            return NONE;
        }
        Matcher m = SIZE.matcher(text);
        if (!m.matches()) {
            throw new IllegalArgumentException("a limit is a size such as 500M or 5G, a number of bytes, or `unlimited`, not `" + text + "`");
        }
        int shift = m.group(2).isEmpty() ? 0 : ("KMGT".indexOf(m.group(2)) + 1) * 10;
        long number = Long.parseLong(m.group(1));
        if (number >= LARGEST >> shift) {
            throw new IllegalArgumentException("a limit this large is `unlimited`");
        }
        long bytes = number << shift;
        if (what.equals(MESSAGES) && bytes < LEAST_MESSAGES) {
            throw new IllegalArgumentException("a limit on messages is 1M or more: the oldest messages past it are deleted");
        }
        return bytes;
    }

    /** A number of bytes for people: `1 GiB`, `1.5 GiB`, `300 bytes`. */
    static String human(long bytes) {
        String[] units = {"TiB", "GiB", "MiB", "KiB"};
        for (int i = 0; i < units.length; i++) {
            long unit = 1L << 10 * (units.length - i);
            if (bytes >= unit) {
                long tenths = bytes / unit * 10 + bytes % unit * 10 / unit;
                return tenths / 10 + (tenths % 10 > 0 ? "." + tenths % 10 : "") + " " + units[i];
            }
        }
        return bytes + " bytes";
    }
}
