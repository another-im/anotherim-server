/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import im.another.openfire.server.DatabaseTest;
import im.another.openfire.server.common.Sql;
import org.dom4j.Element;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.junit.jupiter.api.io.TempDir;
import org.xmpp.packet.IQ;
import org.xmpp.packet.PacketError;

import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;

/** The files' owners, what of them counts, the accounts' own limits and openfirectl's commands, on PostgreSQL and a directory. */
@EnabledIfEnvironmentVariable(named = DatabaseTest.URL, matches = ".+")
class UploadsDatabaseTest extends DatabaseTest {
    private static final String D = "example.com";
    private static final String ANN = "ann@example.com";

    @TempDir
    Path dir;

    @BeforeEach
    void tables() throws Exception {
        Sql.define("DROP TABLE IF EXISTS anotherim_upload, anotherim_account_limit, anotherim_archive_floor, ofMessageArchive, ofConversation",
            "DELETE FROM ofPubsubItem", "DELETE FROM ofVCard", "DELETE FROM ofOffline",
            "DELETE FROM ofProperty WHERE name LIKE 'plugin.%'",
            "INSERT INTO ofProperty (name, propValue, encrypted) VALUES ('plugin.httpfileupload.fileRepo', '" + dir + "', 0),"
                + " ('plugin.anotherim.quota.uploads', '1000', 0), ('plugin.anotherim.quota.limit', '2000', 0)");
        Quota.define();
        Uploads.define();
        account("ann");
        account("bob");
    }

    private void file(String id, String owner, int size, int bytes, long secondsAgo) throws Exception {
        Uploads.given(id, owner, size);
        Sql.update("UPDATE anotherim_upload SET created = created - ? WHERE id = ?", secondsAgo, id);
        if (bytes >= 0) {
            Files.write(dir.resolve(id), new byte[bytes]);
            Files.setLastModifiedTime(dir.resolve(id), FileTime.fromMillis(System.currentTimeMillis() - secondsAgo * 1000));
        }
    }

    @Test
    void whatCounts() throws Exception {
        file("whole", ANN, 100, 100, 400);
        file("other", "bob@example.com", 7, 7, 5);
        assertEquals(100, Uploads.counted(dir, ANN).bytes());
        file("open", ANN, 40, -1, 200);
        assertEquals(140, Uploads.counted(dir, ANN).bytes(), "a slot still good");
        file("expired", ANN, 5000, -1, 400);
        assertEquals(140, Uploads.counted(dir, ANN).bytes(), "one no longer");
        file("begun", ANN, 60, 10, 200);
        assertEquals(200, Uploads.counted(dir, ANN).bytes(), "one being written, whole");
        Files.setLastModifiedTime(dir.resolve("begun"), FileTime.fromMillis(System.currentTimeMillis() - 400_000));
        assertEquals(150, Uploads.counted(dir, ANN).bytes(), "one given up: what is there");
        assertEquals(1, Uploads.counted(dir, ANN).open());
        assertEquals(new Uploads.Sum(2, 110), Uploads.used(dir, ANN));
        Files.delete(dir.resolve("whole"));
        assertEquals(50, Uploads.counted(dir, ANN).bytes(), "a deleted one no longer");
    }

    @Test
    void whatIsRemembered() throws Exception {
        file("used", ANN, 1, 1, 4000);
        file("unused", ANN, 1, -1, 4000);
        file("fresh", ANN, 1, -1, 0);
        Uploads.settle(dir);
        assertEquals(List.of("fresh", "used"), Sql.query("SELECT id FROM anotherim_upload ORDER BY id", rs -> rs.getString(1)));
        Files.delete(dir.resolve("used"));
        Uploads.settle(dir);
        assertEquals(2, count("SELECT count(*) FROM anotherim_upload"), "the owner of a file once seen stays");
        file("unseen", ANN, 1, -1, 4000);
        Uploads.settle(dir); // empty: its disk may be away
        Uploads.settle(dir.resolve("none"));
        assertEquals(3, count("SELECT count(*) FROM anotherim_upload"));
    }

    private static String run(String... args) throws Exception {
        List<String> lines = QuotaCommand.run(args);
        assertEquals(1, lines.size());
        return lines.get(0);
    }

    @Test
    void ownLimits() throws Exception {
        file("a", ANN, 300, 300, 5);
        assertEquals("{\"account\":\"ann@example.com\",\"files\":{\"limit\":1000,\"own\":false,\"used\":300},"
            + "\"messages\":{\"limit\":2000,\"own\":false,\"used\":0},"
            + "\"uploads\":{\"limit\":1000,\"own\":false,\"used\":300}}", run("get", D, "ann"));
        for (String word : List.of("uploads", "files")) { // the first: what files was called before, until 2027.02
            assertTrue(run("set", D, "ann", word, "5G").contains("\"files\":{\"limit\":5368709120,\"own\":true,\"used\":300}"));
        }
        assertEquals(5L << 30, Limits.own("uploads", "ann"));
        assertNull(Limits.own("messages", "ann"));
        assertTrue(run("set", D, "ann", "messages", "unlimited").contains("\"messages\":{\"limit\":null,\"own\":true"));
        run("set", D, "bob", "files", "0");
        file("g1", "1@telegram.example.com", 5, 5, 5);
        file("g2", "telegram.example.com", 6, 6, 5);
        Files.write(dir.resolve("nobodys"), new byte[9]);
        assertEquals("{\"accounts\":[{\"account\":\"ann@example.com\",\"files\":5368709120,\"messages\":null,\"uploads\":5368709120},"
            + "{\"account\":\"bob@example.com\",\"files\":0,\"uploads\":0}],\"gateways\":[{\"address\":null,\"files\":1,\"bytes\":9},"
            + "{\"address\":\"telegram.example.com\",\"files\":2,\"bytes\":11}]}", run("list", D));
        assertTrue(run("reset", D, "ann", "files").contains("\"files\":{\"limit\":1000,\"own\":false"));
        assertEquals(Map.of("messages", Limits.NONE), Limits.all().get("ann"));
        run("set", D, "ann", "files", "5G");
        run("reset", D, "ann", "all");
        assertNull(Limits.all().get("ann"));
        run("set", D, "ann", "files", "5G");
        remove("ann");
        Limits.forget();
        assertEquals(java.util.Set.of("bob"), Limits.all().keySet());
        assertThrows(QuotaCommand.Refused.class, () -> run("get", D, "ann"));
        assertThrows(IllegalArgumentException.class, () -> run("set", D, "bob", "total", "5G"));
        assertThrows(IllegalArgumentException.class, () -> run("set", D, "bob", "all", "5G"));
        assertThrows(IllegalArgumentException.class, () -> run("set", D, "bob", "messages", "5"));
    }

    @Test
    void theOthersAreToldOfALimit() throws Exception {
        Path board = dir.resolve("board");
        for (String d : List.of("limit", "used/chat", "used/cloud")) {
            Files.createDirectories(board.resolve(d));
        }
        QuotaCommand.board = board;
        try {
            String name = Board.name(ANN);
            file("a", ANN, 300, 300, 5);
            assertTrue(run("get", D, "ann").contains("\"files\":{\"limit\":1000,\"own\":false,\"used\":300},"));
            Files.createSymbolicLink(board.resolve("used/cloud").resolve(name), Path.of("70"));
            assertEquals("{\"account\":\"ann@example.com\",\"files\":{\"limit\":5000,\"own\":true,\"used\":370,\"chats\":300,\"cloud\":70},"
                + "\"messages\":{\"limit\":2000,\"own\":false,\"used\":0},\"uploads\":{\"limit\":5000,\"own\":true,\"used\":300}}",
                run("set", D, "ann", "files", "5000"));
            assertEquals("5000", Files.readSymbolicLink(board.resolve("limit").resolve(name)).toString());
            assertEquals("300", Files.readSymbolicLink(board.resolve("used/chat").resolve(name)).toString());
            run("set", D, "ann", "files", "unlimited");
            assertEquals("none", Files.readSymbolicLink(board.resolve("limit").resolve(name)).toString());
            run("reset", D, "ann", "all");
            assertFalse(Files.isSymbolicLink(board.resolve("limit").resolve(name)));
            Files.setLastModifiedTime(dir.resolve("a"), FileTime.fromMillis(System.currentTimeMillis() - 2 * 86_400_000L));
            run("files", D, "ann", "1", "yes");
            assertEquals("0", Files.readSymbolicLink(board.resolve("used/chat").resolve(name)).toString(), "deleted by the operator");
        } finally {
            QuotaCommand.board = Board.DIRECTORY;
        }
    }

    @Test
    void theListInPortions() throws Exception {
        for (int i = 0; i < 1500; i++) {
            Files.write(dir.resolve("g" + i), new byte[2]);
            Files.write(dir.resolve("n" + i), new byte[3]);
        }
        Sql.update("INSERT INTO anotherim_upload (id, owner, size, created) SELECT 'g' || g, 'telegram.example.com', 2, 1 FROM generate_series(0, 1499) g");
        assertEquals(List.of(new Uploads.Others(null, new Uploads.Sum(1500, 4500)), new Uploads.Others("telegram.example.com", new Uploads.Sum(1500, 3000))),
            Uploads.others(dir, D));
    }

    @Test
    void aLimitThatDeletesMessagesIsConfirmed() throws Exception {
        Sql.update("INSERT INTO ofVCard VALUES ('ann', ?)", "x".repeat(3 << 20));
        run("set", D, "ann", "messages", "4M");
        assertThrows(QuotaCommand.Refused.class, () -> run("set", D, "ann", "messages", "2M"));
        assertThrows(QuotaCommand.Refused.class, () -> run("set", D, "ann", "messages", "2M", "no"));
        assertThrows(QuotaCommand.Refused.class, () -> run("reset", D, "ann", "messages"));
        run("set", D, "ann", "files", "5G");
        assertThrows(QuotaCommand.Refused.class, () -> run("reset", D, "ann", "all")); // and then neither goes
        assertEquals(5L << 30, Limits.own("uploads", "ann"));
        assertEquals(4L << 20, Limits.own("messages", "ann"));
        run("set", D, "ann", "messages", "2M", "yes");
        run("reset", D, "ann", "messages", "yes");
        assertNull(Limits.own("messages", "ann"));
    }

    @Test
    void theArchiveToAnOwnLimit() throws Exception {
        Sql.define("CREATE TABLE ofConversation (conversationID INTEGER PRIMARY KEY, room VARCHAR(1024) NULL)",
            "CREATE TABLE ofMessageArchive (messageID BIGINT NULL, conversationID INTEGER NOT NULL, fromJID VARCHAR(1024) NOT NULL,"
                + " toJID VARCHAR(1024) NOT NULL, stanza TEXT NULL, body TEXT NULL)",
            "INSERT INTO ofConversation VALUES (1, NULL)");
        account("cat");
        int id = 0;
        for (String user : List.of("ann", "bob", "cat")) {
            for (int i = 0; i < 5; i++) {
                Sql.update("INSERT INTO ofMessageArchive VALUES (?, 1, 'eve@elsewhere.example', ?, ?, '')", ++id, user + "@" + D, "x".repeat(1000));
            }
        }
        Limits.set("messages", "ann", 4000);
        Limits.set("messages", "bob", Limits.NONE);
        assertEquals(List.of("ann", "cat"), Quota.past(D, 2000));
        assertEquals(List.of("ann"), Quota.past(D, Limits.NONE));
        assertEquals(List.of("ann@example.com: 1 archived messages (1000 bytes) gone", "cat@example.com: 3 archived messages (3000 bytes) gone"),
            QuotaCommand.run("cleanup", D));
        assertEquals(List.of("bob@example.com: 0 archived messages (0 bytes) gone"), QuotaCommand.run("cleanup", D, "bob"));
        assertEquals("limit\t0", QuotaCommand.run("usage", D, "bob").get(5));
        assertEquals("limit\t4000", QuotaCommand.run("usage", D, "ann").get(5));
    }

    private static IQ ask(DeleteHandler handler, String from, IQ.Type type, String url) {
        IQ iq = new IQ(type);
        iq.setFrom(from);
        iq.setTo(D);
        Element delete = iq.setChildElement("delete", DeleteHandler.NAMESPACE);
        if (url != null) {
            delete.addAttribute("url", url);
        }
        IQ answer = handler.handleIQ(iq);
        assertEquals("httpfileupload.example.com", answer.getFrom().toString());
        assertEquals(from, answer.getTo().toString());
        assertEquals(iq.getID(), answer.getID());
        return answer;
    }

    private static String outcome(IQ answer) {
        PacketError e = answer.getError();
        return answer.getType() == IQ.Type.result && answer.getChildElement() == null ? "result"
            : e.getCondition().toXMPP() + " " + e.getType().toXMPP();
    }

    @Test
    void deletedByItsUploader() throws Exception {
        file("mine", ANN, 10, 10, 5);
        file("bobs", "bob@example.com", 10, 10, 5);
        file("open", ANN, 10, -1, 5);
        file("gate", "7@telegram.example.com", 10, 10, 5);
        Files.write(dir.resolve("nobodys"), new byte[9]);
        boolean[] on = {false};
        DeleteHandler handler = new DeleteHandler((owner, id) -> Uploads.delete(dir, owner, id).what(), "httpfileupload.example.com", () -> on[0]);
        String url = "https://upload.example.com:443/httpfileupload/%s/a%%20b.jpg";
        assertEquals("service-unavailable cancel", outcome(ask(handler, ANN + "/phone", IQ.Type.set, url.formatted("mine"))), "off");
        on[0] = true;
        for (String notHers : List.of("bobs", "nobodys")) {
            assertEquals("forbidden auth", outcome(ask(handler, ANN + "/phone", IQ.Type.set, url.formatted(notHers))), notHers);
        }
        for (String none : List.of("open", "never", "..", "%2e%2e")) {
            assertEquals("item-not-found cancel", outcome(ask(handler, ANN + "/phone", IQ.Type.set, url.formatted(none))), none);
        }
        for (String bad : new String[] {null, "", "a.jpg", "ftp://x/mine/a", "https://x/%zz/a"}) {
            assertEquals("bad-request modify", outcome(ask(handler, ANN + "/phone", IQ.Type.set, bad)), bad);
        }
        assertEquals("service-unavailable cancel", outcome(ask(handler, ANN + "/phone", IQ.Type.get, url.formatted("mine"))));
        assertEquals("forbidden auth", outcome(ask(handler, "bob@example.com/x", IQ.Type.set, url.formatted("mine"))));
        assertTrue(Files.exists(dir.resolve("mine")));
        assertEquals("result", outcome(ask(handler, ANN + "/laptop", IQ.Type.set, url.formatted("mine"))));
        assertFalse(Files.exists(dir.resolve("mine")));
        assertEquals(10, Uploads.counted(dir, ANN).bytes(), "its slot does not count either; the open one does");
        assertEquals("item-not-found cancel", outcome(ask(handler, ANN + "/laptop", IQ.Type.set, url.formatted("mine"))));
        assertEquals("result", outcome(ask(handler, "7@telegram.example.com", IQ.Type.set, url.formatted("gate"))));
        assertTrue(Files.exists(dir.resolve("bobs")) && Files.exists(dir.resolve("nobodys")));
    }

    @Test
    void filesByAge() throws Exception {
        file("new", ANN, 10, 10, 5);
        file("old", ANN, 20, 20, 100 * 86400);
        file("oldest", ANN, 30, 30, 400 * 86400);
        assertEquals("{\"account\":\"ann@example.com\",\"files\":[{\"older_than_days\":0,\"files\":3,\"bytes\":60},"
            + "{\"older_than_days\":30,\"files\":2,\"bytes\":50},{\"older_than_days\":90,\"files\":2,\"bytes\":50},"
            + "{\"older_than_days\":365,\"files\":1,\"bytes\":30}]}", run("files", D, "ann"));
        String counted = "{\"account\":\"ann@example.com\",\"older_than_days\":90,\"files\":2,\"bytes\":50,\"deleted\":false}";
        assertEquals(counted, run("files", D, "ann", "90"));
        assertEquals(counted, run("files", D, "ann", "90", "YES"));
        assertTrue(Files.exists(dir.resolve("old")));
        assertEquals(counted.replace("false", "true"), run("files", D, "ann", "90", "yes"));
        assertEquals(new Uploads.Sum(1, 10), Uploads.used(dir, ANN));
        assertFalse(Files.exists(dir.resolve("old")));
        assertThrows(IllegalArgumentException.class, () -> run("files", D, "ann", "0", "yes"));
    }

    /** The files of an account that is gone are counted and deleted by its name, also those of today. */
    @Test
    void filesOfAnAccountThatIsGone() throws Exception {
        file("zoe1", "zoe@" + D, 10, 10, 400 * 86400);
        file("zoe2", "zoe@" + D, 20, 20, 5);
        assertTrue(run("files", D, "zoe").startsWith("{\"account\":\"zoe@example.com\",\"files\":[{\"older_than_days\":0,\"files\":2,\"bytes\":30},"));
        String of = "{\"account\":\"zoe@example.com\",\"older_than_days\":%s,\"files\":%s,\"bytes\":%s,\"deleted\":%s}";
        assertEquals(of.formatted(365, 1, 10, false), run("files", D, "zoe", "365"));
        assertEquals(of.formatted(365, 1, 10, true), run("files", D, "zoe", "365", "yes"));
        assertEquals(of.formatted(0, 1, 20, false), run("files", D, "zoe", "0"));
        assertEquals(of.formatted(0, 1, 20, true), run("files", D, "zoe", "0", "yes"));
        assertFalse(Files.exists(dir.resolve("zoe1")) || Files.exists(dir.resolve("zoe2")));
        assertThrows(IllegalArgumentException.class, () -> run("files", D, "zoe", "00", "yes"));
        Sql.update("INSERT INTO ofProperty (name, propValue) VALUES ('provider.user.className', 'org.jivesoftware.openfire.ldap.LdapUserProvider')");
        try {
            assertThrows(IllegalArgumentException.class, () -> run("files", D, "zoe", "0", "yes"), "kept elsewhere: who is gone cannot be told");
        } finally {
            Sql.update("DELETE FROM ofProperty WHERE name = 'provider.user.className'");
        }
    }

    @Test
    void anAccountThatIsGoneKeepsNothingOnTheBoard() throws Exception {
        Path board = dir.resolve("board");
        for (String d : List.of("limit", "used/chat", "used/cloud")) {
            Files.createDirectories(board.resolve(d));
        }
        QuotaCommand.board = board;
        try {
            String name = Board.name("zoe@" + D);
            Files.createSymbolicLink(board.resolve("used/cloud").resolve(name), Path.of("70"));
            Files.createSymbolicLink(board.resolve("limit").resolve(name), Path.of("0"));
            file("zoe1", "zoe@" + D, 10, 10, 400 * 86400);
            file("zoe2", "zoe@" + D, 20, 20, 5);
            run("files", D, "zoe", "365", "yes");
            assertEquals("0", Files.readSymbolicLink(board.resolve("limit").resolve(name)).toString());
            assertEquals("0", Files.readSymbolicLink(board.resolve("used/chat").resolve(name)).toString());
        } finally {
            QuotaCommand.board = Board.DIRECTORY;
        }
    }

    @Test
    void nobodysFiles() throws Exception {
        file("zoe1", "zoe@" + D, 10, 10, 400 * 86400);
        file("ann1", ANN, 5, 5, 400 * 86400);
        file("gate", "telegram.example.com", 7, 7, 400 * 86400);
        Files.createDirectory(dir.resolve("a directory"));
        for (int days : new int[] {0, 100}) {
            Files.write(dir.resolve("old" + days), new byte[3]);
            Files.setLastModifiedTime(dir.resolve("old" + days), FileTime.fromMillis(System.currentTimeMillis() - days * 86_400_000L - 5000));
        }
        Sql.transaction(tx -> Uploads.disown(tx, "zoe@" + D));
        assertEquals(new Uploads.Sum(0, 0), Uploads.used(dir, "zoe@" + D));
        assertEquals(Uploads.Deleted.NOT_YOURS, Uploads.delete(dir, "zoe@" + D, "zoe1").what());
        assertEquals("{\"account\":null,\"files\":[{\"older_than_days\":0,\"files\":3,\"bytes\":16},{\"older_than_days\":30,\"files\":2,\"bytes\":13},"
            + "{\"older_than_days\":90,\"files\":2,\"bytes\":13},{\"older_than_days\":365,\"files\":1,\"bytes\":10}]}", run("files", D, "--nobody"));
        assertEquals("{\"account\":null,\"older_than_days\":30,\"files\":2,\"bytes\":13,\"deleted\":false}", run("files", D, "--nobody", "30"));
        assertThrows(IllegalArgumentException.class, () -> run("files", D, "--nobody", "0", "yes"));
        assertEquals("{\"account\":null,\"older_than_days\":30,\"files\":2,\"bytes\":13,\"deleted\":true}", run("files", D, "--nobody", "30", "yes"));
        for (String gone : List.of("zoe1", "old100")) {
            assertFalse(Files.exists(dir.resolve(gone)), gone);
        }
        for (String stays : List.of("old0", "ann1", "gate", "a directory")) {
            assertTrue(Files.exists(dir.resolve(stays)), stays);
        }
    }
}
