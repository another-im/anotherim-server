/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import im.another.openfire.server.common.Sql;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.attribute.BasicFileAttributes;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.Iterator;
import java.util.List;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;

/**
 * Whose the files of the HTTP File Upload plugin are, which keeps them by a random name alone: a row for each slot it gave
 * (anotherim_upload), and what of them is stored, read from its directory. Files from before this table have no owner.
 *
 * A slot counts at the size asked for while it can be used, and while its file is being written, however long that takes;
 * a stored file counts as it is; a deleted one no longer.
 */
public final class Uploads {
    /** Seconds a slot can be used: the plugin's five minutes, and a little. */
    static final long SLOT = 310;
    /** Seconds since the last byte of a file that is still being written: the plugin's web server gives up on a sender sooner. */
    static final long WRITING = 300;
    private static final long DAY = 86400;
    /** Names asked of the database at once: there may be more than fit in memory. */
    private static final int PORTION = 1000;

    /** Files and their bytes. */
    record Sum(long files, long bytes) {
        Sum and(long more) {
            return new Sum(files + 1, bytes + more);
        }
    }

    record Older(int days, Sum sum) {
    }

    /** A slot given: its file's name, the size asked for, when. */
    private record Slot(String id, long size, long created) {
    }

    /** Its file, when there is one. */
    private record Stored(long bytes, long modified) {
    }

    private interface Each {
        void file(Slot slot, Stored stored) throws IOException, SQLException;
    }

    private Uploads() {
    }

    public static void define() throws SQLException {
        // stored: a file was seen; a slot never used is forgotten, a file's owner is not, also while its disk is away
        Sql.define("CREATE TABLE IF NOT EXISTS anotherim_upload (id text PRIMARY KEY, owner text NOT NULL, size bigint NOT NULL,"
                + " created bigint NOT NULL, stored boolean NOT NULL DEFAULT false)",
            "CREATE INDEX IF NOT EXISTS anotherim_upload_owner ON anotherim_upload (owner)",
            "CREATE INDEX IF NOT EXISTS anotherim_upload_open ON anotherim_upload (created) WHERE NOT stored");
    }

    /** Whether there is an account USERNAME; an exception when the database does not say. */
    static boolean exists(String username) throws SQLException {
        return !Sql.query("SELECT 1 FROM ofUser WHERE username = ?", rs -> 1, username).isEmpty();
    }

    static long now() {
        return System.currentTimeMillis() / 1000;
    }

    /** A slot given to OWNER, a bare address. */
    static void given(String id, String owner, long size) throws SQLException {
        Sql.update("INSERT INTO anotherim_upload (id, owner, size, created) VALUES (?, ?, ?, ?) ON CONFLICT (id) DO NOTHING",
            id, owner, size, now());
    }

    private static Stored stored(Path directory, String id) throws IOException {
        try {
            BasicFileAttributes a = Files.readAttributes(directory.resolve(id), BasicFileAttributes.class);
            return new Stored(a.size(), a.lastModifiedTime().toMillis() / 1000);
        } catch (NoSuchFileException e) {
            return null;
        }
    }

    /** OWNER's slots and files; null: the files that have no owner. */
    private static void each(Path directory, String owner, Each each) throws SQLException, IOException {
        if (owner == null) {
            nobodys(directory, each);
            return;
        }
        for (Slot slot : Sql.query("SELECT id, size, created FROM anotherim_upload WHERE owner = ?",
                rs -> new Slot(rs.getString(1), rs.getLong(2), rs.getLong(3)), owner)) {
            each.file(slot, stored(directory, slot.id()));
        }
    }

    /** The bytes of files and of the slots that can still become one, and how many of those there are. */
    record Counted(long bytes, int open) {
    }

    /** What OWNER's files take. */
    static Counted counted(Path directory, String owner) throws SQLException, IOException {
        long now = now();
        long[] bytes = {0};
        int[] open = {0};
        each(directory, owner, (slot, file) -> {
            if (file == null ? now - slot.created() <= SLOT : file.bytes() < slot.size() && now - file.modified() <= WRITING) {
                bytes[0] += slot.size();
                open[0]++;
            } else {
                bytes[0] += file == null ? 0 : file.bytes();
            }
        });
        return new Counted(bytes[0], open[0]);
    }

    /** What is stored. */
    static Sum used(Path directory, String owner) throws SQLException, IOException {
        Sum[] sum = {new Sum(0, 0)};
        each(directory, owner, (slot, file) -> sum[0] = file == null ? sum[0] : sum[0].and(file.bytes()));
        return sum[0];
    }

    private static boolean older(Stored file, int days, long now) {
        return file != null && (days == 0 || file.modified() < now - days * DAY);
    }

    /** All, and what is older than 30, 90 and 365 days. */
    static List<Older> ages(Path directory, String owner) throws SQLException, IOException {
        long now = now();
        int[] days = {0, 30, 90, 365};
        Sum[] sums = {new Sum(0, 0), new Sum(0, 0), new Sum(0, 0), new Sum(0, 0)};
        each(directory, owner, (slot, file) -> {
            for (int i = 0; i < days.length; i++) {
                sums[i] = older(file, days[i], now) ? sums[i].and(file.bytes()) : sums[i];
            }
        });
        List<Older> ages = new ArrayList<>();
        for (int i = 0; i < days.length; i++) {
            ages.add(new Older(days[i], sums[i]));
        }
        return ages;
    }

    /** What is older than DAYS; with DELETE it is gone. */
    static Sum older(Path directory, String owner, int days, boolean delete) throws SQLException, IOException {
        long now = now();
        Sum[] sum = {new Sum(0, 0)};
        each(directory, owner, (slot, file) -> {
            if (!older(file, days, now)) {
                return;
            }
            if (delete) {
                remove(directory, slot.id());
            }
            sum[0] = sum[0].and(file.bytes());
        });
        return sum[0];
    }

    private static void remove(Path directory, String id) throws SQLException, IOException {
        Files.deleteIfExists(directory.resolve(id));
        Sql.update("DELETE FROM anotherim_upload WHERE id = ?", id);
    }

    enum Deleted { DONE, NONE, NOT_YOURS }

    record Deletion(Deleted what, long bytes) {
    }

    /** Deletes the file ID when it is OWNER's; one that nobody is written down for is nobody's. */
    static Deletion delete(Path directory, String owner, String id) throws SQLException, IOException {
        Stored file = stored(directory, id);
        if (file == null) {
            return new Deletion(Deleted.NONE, 0);
        }
        if (Sql.query("SELECT 1 FROM anotherim_upload WHERE id = ? AND owner = ?", rs -> 1, id, owner).isEmpty()) {
            return new Deletion(Deleted.NOT_YOURS, 0);
        }
        remove(directory, id);
        return new Deletion(Deleted.DONE, file.bytes());
    }

    record Others(String address, Sum sum) {
    }

    /** How many files OWNER sent, for a program that has the database alone. */
    public static long sent(String owner) throws SQLException, IOException {
        List<String> directory = Sql.query("SELECT propValue FROM ofProperty WHERE name = ?", rs -> rs.getString(1), UploadsModule.DIRECTORY);
        return directory.isEmpty() ? 0 : used(Path.of(directory.get(0)), owner).files();
    }

    /**
     * A deleted account's files stay, in other people's chats, under its address, for the operator to count and delete; its
     * name is shut. When the name is given away they are nobody's (others()), and never its next owner's.
     */
    public static void disown(Sql.Tx tx, String owner) throws SQLException {
        tx.update("DELETE FROM anotherim_upload WHERE owner = ?", owner);
    }

    /** What others than DOMAIN's accounts stored (the gateways), by their domain; null: the files that have no owner. */
    static List<Others> others(Path directory, String domain) throws SQLException, IOException {
        List<Others> list = new ArrayList<>();
        for (String address : Sql.query("SELECT DISTINCT split_part(owner, '@', CASE WHEN strpos(owner, '@') > 0 THEN 2 ELSE 1 END) AS d"
                + " FROM anotherim_upload ORDER BY d", rs -> rs.getString(1))) {
            if (address.equals(domain)) {
                continue;
            }
            Sum sum = new Sum(0, 0);
            String last = "";
            for (List<String> ids; !(ids = Sql.query("SELECT id FROM anotherim_upload WHERE (owner = ? OR owner LIKE '%@' || ?) AND id > ?"
                    + " ORDER BY id LIMIT " + PORTION, rs -> rs.getString(1), address, address, last)).isEmpty(); last = ids.get(ids.size() - 1)) {
                for (String id : ids) {
                    Stored file = stored(directory, id);
                    sum = file == null ? sum : sum.and(file.bytes());
                }
            }
            if (sum.files() > 0) {
                list.add(new Others(address, sum));
            }
        }
        Sum sum = used(directory, null);
        if (sum.files() > 0) {
            list.add(0, new Others(null, sum));
        }
        return list;
    }

    private static void nobodys(Path directory, Each each) throws SQLException, IOException {
        List<Path> some = new ArrayList<>();
        try (Stream<Path> files = Files.list(directory)) {
            for (Iterator<Path> all = files.iterator(); all.hasNext(); ) {
                some.add(all.next());
                if (some.size() == PORTION || !all.hasNext()) {
                    nobodys(directory, some, each);
                    some.clear();
                }
            }
        }
    }

    private static void nobodys(Path directory, List<Path> files, Each each) throws SQLException, IOException {
        Set<String> known = new HashSet<>(Sql.query("SELECT id FROM anotherim_upload WHERE id = ANY(string_to_array(?, '/'))",
            rs -> rs.getString(1), files.stream().map(f -> f.getFileName().toString()).collect(Collectors.joining("/"))));
        for (Path file : files) {
            String id = file.getFileName().toString();
            Stored stored = known.contains(id) || !Files.isRegularFile(file) ? null : stored(directory, id);
            if (stored != null) {
                each.file(new Slot(id, stored.bytes(), stored.modified()), stored);
            }
        }
    }

    /**
     * The slots of more than an hour ago: those used are marked so, the others forgotten. Not while the directory is not
     * there or is empty: its disk may be away, and the files' owners would be lost.
     */
    static void settle(Path directory) throws SQLException, IOException {
        if (!Files.isDirectory(directory)) {
            return;
        }
        try (Stream<Path> files = Files.list(directory)) {
            if (files.findAny().isEmpty()) {
                return;
            }
        }
        for (String id : Sql.query("SELECT id FROM anotherim_upload WHERE NOT stored AND created < ?", rs -> rs.getString(1), now() - 3600)) {
            Sql.update(stored(directory, id) != null ? "UPDATE anotherim_upload SET stored = true WHERE id = ?"
                : "DELETE FROM anotherim_upload WHERE id = ?", id);
        }
    }
}
