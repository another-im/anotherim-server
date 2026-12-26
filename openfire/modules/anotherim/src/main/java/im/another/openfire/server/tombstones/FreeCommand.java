/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.tombstones;

import im.another.openfire.server.common.Command;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.quota.Quota;
import im.another.openfire.server.quota.Uploads;

import java.sql.SQLException;
import java.util.List;
import java.util.Map;
import java.util.function.LongConsumer;
import java.util.stream.Collectors;

/**
 * openfirectl free NAME: a deleted account's name may be registered again, once the server has cleared what the account
 * left. A program of its own on the server's database: DOMAIN NAME [yes]; yes: also one that still has rights in rooms,
 * groups or the administration, which whoever takes the name then has.
 */
public final class FreeCommand {
    private FreeCommand() {
    }

    public static void main(String[] args) throws Exception {
        Command.connect();
        long[] files = new long[1];
        String refusal = free(args[1], args[0], 60, args.length > 2 && args[2].equals("yes"), sent -> files[0] = sent);
        if (refusal != null) {
            System.err.println("Error: " + refusal);
            System.exit(1);
        }
        System.out.println(args[1] + " may be registered again"
            + (files[0] == 0 ? "" : ". The " + files[0] + " files it sent stay, and count for nobody"));
    }

    /** Null when the name is free now, and SENT is told how many files the account had sent; else why not, and nothing is changed. */
    static String free(String username, String domain, int seconds, boolean yes, LongConsumer sent) throws Exception {
        if (!Tombstones.contains(username)) {
            return "no deleted account was named " + username;
        }
        if (!Quota.ownAccounts()) {
            return "nothing is changed: this server's accounts are not kept in its own database, so what " + username + " left is not cleared";
        }
        for (long end = System.nanoTime() + seconds * 1_000_000_000L; !cleared(username) && System.nanoTime() < end;) {
            Thread.sleep(1000);
        }
        Map<String, Long> left = Leftovers.left(username, domain);
        if (left.isEmpty() && cleared(username)) {
            Map<String, Long> rights = Leftovers.rights(username, domain);
            if (!rights.isEmpty() && !yes) {
                return username + " still has " + words(rights) + ", and whoever took the name would have them. Take them away, or free it all the same:"
                    + " openfirectl free " + username + " yes";
            }
            String jid = username + "@" + domain;
            Uploads.define();
            long files = Uploads.sent(jid);
            boolean[] done = new boolean[1];
            Sql.transaction(tx -> {
                // asked again: it may have been freed, taken and deleted anew meanwhile
                done[0] = tx.update("DELETE FROM anotherim_tombstones WHERE username = ? AND cleared_at IS NOT NULL", username) == 1;
                if (done[0]) {
                    Uploads.disown(tx, jid);
                    tx.update("INSERT INTO anotherim_archive_start (jid, starts_at) VALUES (?, (extract(epoch FROM clock_timestamp()) * 1000)::bigint)"
                        + " ON CONFLICT (jid) DO UPDATE SET starts_at = EXCLUDED.starts_at", jid);
                    Quota.begin(tx, jid);
                }
            });
            if (!done[0] || Tombstones.contains(username)) {
                return username + " is not free: it was changed just now, or the database did not take it. Try again";
            }
            sent.accept(files);
            return null;
        }
        return username + " is not free yet: whoever took it would find what the deleted account left"
            + (left.isEmpty() ? "" : " (" + words(left) + ")")
            + ". The server clears it by itself within some seconds of a deletion or of its start; is it running, and what does its log say?";
    }

    private static String words(Map<String, Long> what) {
        return what.entrySet().stream().map(e -> e.getKey() + ": " + e.getValue()).collect(Collectors.joining(", "));
    }

    private static boolean cleared(String username) throws SQLException {
        List<Boolean> cleared = Sql.query("SELECT cleared_at IS NOT NULL FROM anotherim_tombstones WHERE username = ?", rs -> rs.getBoolean(1), username);
        return !cleared.isEmpty() && cleared.get(0);
    }
}
