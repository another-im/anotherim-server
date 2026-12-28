/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.tombstones;

import im.another.openfire.server.DatabaseTest;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.quota.QuotaTables;
import im.another.openfire.server.quota.Uploads;
import org.jivesoftware.openfire.user.DefaultUserProvider;
import org.jivesoftware.openfire.user.UserManager;
import org.jivesoftware.openfire.user.UserProvider;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.mockito.MockedStatic;
import org.mockito.Mockito;

import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

@EnabledIfEnvironmentVariable(named = DatabaseTest.URL, matches = "jdbc:postgresql:.*")
class LeftoversDatabaseTest extends DatabaseTest {
    private static final String DOMAIN = "example.com";

    private final List<Long> sent = new ArrayList<>();

    @BeforeEach
    void setUp() throws Exception {
        // the Monitoring plugin's, as far as they are asked
        Sql.define("DROP TABLE IF EXISTS anotherim_account_limit, anotherim_quota_told, anotherim_archive_floor, anotherim_archive_start, ofMessageArchive, ofConversation",
            "CREATE TABLE ofConversation (conversationID INTEGER PRIMARY KEY, room VARCHAR(1024) NULL)",
            "CREATE TABLE ofMessageArchive (messageID BIGINT NULL, conversationID INTEGER NOT NULL, fromJID VARCHAR(1024) NOT NULL,"
                + " toJID VARCHAR(1024) NOT NULL, sentDate BIGINT NOT NULL, stanza TEXT NULL, body TEXT NULL, isPMforJID VARCHAR(1024) NULL)",
            "INSERT INTO ofConversation VALUES (1, NULL), (2, 'r@conference.example.com')");
        QuotaTables.define();
        Sql.define("DELETE FROM ofPubsubItem", "DELETE FROM ofPubsubAffiliation", "DELETE FROM ofPrivacyList", "DELETE FROM ofUserScram",
            "DELETE FROM ofOffline", "DELETE FROM ofRoster", "DELETE FROM ofVCard", "DELETE FROM ofMucAffiliation", "DELETE FROM ofProperty");
        Tombstones.define();
        for (String name : List.of("zoe", "bob")) {
            account(name);
            String jid = name + "@" + DOMAIN;
            Sql.update("INSERT INTO ofPubsubItem (serviceID, nodeID, id, jid, creationDate, payload) VALUES (?, 'keys', 'i', ?, '0', '<x/>')", jid, jid);
            Sql.update("INSERT INTO ofPubsubAffiliation (serviceID, nodeID, jid, affiliation) VALUES (?, 'keys', ?, 'owner')", jid, jid);
            Sql.update("INSERT INTO ofPrivacyList (username, name, isDefault, list) VALUES (?, 'l', 1, '<x/>')", name);
            Sql.update("INSERT INTO ofOffline (username, messageID, creationDate, messageSize, stanza) VALUES (?, 1, '0', 1, 'x')", name);
            Sql.update("INSERT INTO ofRoster (rosterID, username, jid, sub, ask, recv) VALUES (?, ?, 'x@example.org', 3, -1, -1)", name.hashCode(), name);
            Sql.update("INSERT INTO ofVCard (username, vcard) VALUES (?, '<v/>')", name);
            Sql.update("INSERT INTO anotherim_quota_told (username, mark) VALUES (?, 80)", name);
        }
        Sql.update("INSERT INTO ofPubsubAffiliation (serviceID, nodeID, jid, affiliation) VALUES ('bob@example.com', 'keys', 'zoe@example.com', 'member')");
        message(1, 1, "bob", "zoe@example.com", null);
        message(2, 1, "zoe", "far@example.org", null);
        message(3, 2, "zoe", "r@conference.example.com", null);
        message(4, 2, "zoe", "r@conference.example.com", "bob@example.com");
        message(5, 2, "zoe", "r@conference.example.com", "far@example.org");
    }

    private static void message(int id, int conversation, String from, String to, String pm) throws SQLException {
        Sql.update("INSERT INTO ofMessageArchive (messageID, conversationID, fromJID, toJID, sentDate, body, isPMforJID) VALUES (?, ?, ?, ?, 1, 'x', ?)",
            id, conversation, from + "@" + DOMAIN, to, pm);
    }

    private static List<Integer> archive() throws SQLException {
        return Sql.query("SELECT messageID FROM ofMessageArchive ORDER BY 1", rs -> rs.getInt(1));
    }

    @Test
    void whatWasTheAccountsAloneGoesAndTheOthersStays() throws Exception {
        remove("zoe");
        assertEquals(List.of("zoe"), Leftovers.waiting(0));
        assertEquals(List.of(), Leftovers.waiting(60), "its last sessions still write");
        assertEquals(Set.of("personal nodes", "rights in others' nodes", "block lists", "messages that waited", "the vCard", "contacts",
            "what it was told of its quota",
            "archived messages nobody else can see"), Leftovers.left("zoe", DOMAIN).keySet());

        Leftovers.rows("zoe", DOMAIN);
        assertEquals(Map.of(), Leftovers.done("zoe", DOMAIN));
        assertEquals(List.of(), Leftovers.waiting(0));
        assertEquals(List.of(1, 3, 4), archive(), "bob's, the room's, and the private one bob had there");
        assertEquals(1, count("SELECT count(*) FROM ofPubsubItem"));
        assertEquals(1, count("SELECT count(*) FROM ofPrivacyList WHERE username = 'bob'"));
        assertEquals(1, count("SELECT count(*) FROM ofRoster WHERE username = 'bob'"));
        assertEquals(1, count("SELECT count(*) FROM ofPubsubAffiliation"));
        assertEquals(1, count("SELECT count(*) FROM anotherim_quota_told"));

        Leftovers.rows("zoe", DOMAIN);
        assertEquals(List.of(1, 3, 4), archive(), "again");
        remove("bob");
        Leftovers.rows("bob", DOMAIN);
        assertEquals(List.of(3), archive(), "with bob the last who could see them");
    }

    @Test
    void aNameIsFreeOnlyWhenItIsCleared() throws Exception {
        assertTrue(FreeCommand.free("zoe", DOMAIN, 0, false, sent::add).contains("no deleted account"));
        remove("zoe");
        String refusal = FreeCommand.free("zoe", DOMAIN, 0, false, sent::add);
        assertTrue(refusal.contains("not free yet") && refusal.contains("personal nodes: 2") && refusal.contains("block lists: 1"), refusal);
        assertTrue(Tombstones.contains("zoe"));
        Leftovers.rows("zoe", DOMAIN);
        assertTrue(FreeCommand.free("zoe", DOMAIN, 0, false, sent::add).contains("not free yet"), "the server has not said that it is done, and has it in memory maybe");
        Leftovers.done("zoe", DOMAIN);
        assertNull(FreeCommand.free("zoe", DOMAIN, 0, false, sent::add));
        assertFalse(Tombstones.contains("zoe"));
        account("zoe");
        remove("zoe");
        assertEquals(List.of("zoe"), Leftovers.waiting(0), "deleted again, cleared again");
    }

    @Test
    void somethingLeftIsNotCleared() throws Exception {
        remove("zoe");
        Leftovers.rows("zoe", DOMAIN);
        Sql.update("INSERT INTO ofPrivacyList (username, name, isDefault, list) VALUES ('zoe', 'l', 1, '<x/>')");
        assertEquals(Map.of("block lists", 1L), Leftovers.done("zoe", DOMAIN));
        assertEquals(List.of("zoe"), Leftovers.waiting(0));
    }

    /** Monitoring keeps no id unique: another two people's message with the id of one that goes. */
    @Test
    void anIdThatIsThereTwiceTakesNobodyElsesMessage() throws Exception {
        account("ann");
        message(2, 1, "ann", "bob@example.com", null);
        message(5, 2, "ann", "r@conference.example.com", "bob@example.com");
        remove("zoe");
        Leftovers.rows("zoe", DOMAIN);
        assertEquals(List.of(1, 2, 3, 4, 5), archive());
        assertEquals(2, count("SELECT count(*) FROM ofMessageArchive WHERE fromJID = 'ann@example.com'"));
    }

    @Test
    void aNameSomebodyHasIsNotCleared() throws Exception {
        remove("zoe");
        // past the trigger, as a restored table comes
        Sql.define("ALTER TABLE ofUser DISABLE TRIGGER anotherim_tombstone_check");
        account("zoe");
        Leftovers.rows("zoe", DOMAIN);
        Leftovers.done("zoe", DOMAIN);
        assertEquals(1, count("SELECT count(*) FROM ofPrivacyList WHERE username = 'zoe'"));
        assertEquals(List.of(1, 2, 3, 4, 5), archive());
        assertFalse(new Leftovers(List.of()).clear("zoe", DOMAIN));
        assertEquals(List.of("zoe"), Leftovers.waiting(0));
    }

    @Test
    void oneThatFailsHoldsUpNoOtherAndNothingIsClearedWithAccountsKeptElsewhere() throws Exception {
        remove("bob");
        remove("zoe");
        Sql.update("UPDATE anotherim_tombstones SET deleted_at = 1 WHERE username = 'bob'");
        List<String> tried = new ArrayList<>();
        Leftovers leftovers = new Leftovers(List.of()) {
            @Override
            boolean clear(String username, String domain) throws SQLException {
                tried.add(username);
                if (username.equals("bob")) {
                    throw new SQLException("made up");
                }
                rows(username, domain);
                return done(username, domain).isEmpty();
            }
        };
        try (MockedStatic<UserManager> users = Mockito.mockStatic(UserManager.class)) {
            users.when(UserManager::getUserProvider).thenReturn(Mockito.mock(UserProvider.class));
            leftovers.pass(DOMAIN, 0);
            assertEquals(List.of(), tried);
            users.when(UserManager::getUserProvider).thenReturn(Mockito.mock(DefaultUserProvider.class));
            leftovers.pass(DOMAIN, 0);
            leftovers.pass(DOMAIN, 0);
        }
        assertEquals(List.of("bob", "zoe"), tried, "bob again only a minute later");
        assertEquals(List.of("bob"), Leftovers.waiting(0));
        Sql.update("INSERT INTO ofProperty (name, propValue) VALUES ('provider.user.className', 'org.jivesoftware.openfire.ldap.LdapUserProvider')");
        assertTrue(FreeCommand.free("zoe", DOMAIN, 0, false, sent::add).contains("not kept in its own database"));
    }

    @Test
    void rightsThatStayAreNamedAndFreedOnlyWithAYes() throws Exception {
        Sql.update("INSERT INTO ofMucAffiliation (roomID, jid, affiliation) VALUES (1, 'zoe@example.com', 10)");
        Sql.update("INSERT INTO ofProperty (name, propValue) VALUES ('admin.authorizedJIDs', 'admin@example.com, zoe@example.com')");
        remove("zoe");
        Leftovers.rows("zoe", DOMAIN);
        Leftovers.done("zoe", DOMAIN);
        String refusal = FreeCommand.free("zoe", DOMAIN, 0, false, sent::add);
        assertTrue(refusal.contains("rights in rooms: 1, administration of the server: 1"), refusal);
        assertTrue(Tombstones.contains("zoe"));
        assertNull(FreeCommand.free("zoe", DOMAIN, 0, true, sent::add));
    }

    /** From then on: the archive of whoever has the name next, and what the quota counts for them. */
    @Test
    void aFreedNamesArchiveBeginsAnew() throws Exception {
        long before = System.currentTimeMillis();
        remove("zoe");
        Leftovers.rows("zoe", DOMAIN);
        Leftovers.done("zoe", DOMAIN);
        assertNull(FreeCommand.free("zoe", DOMAIN, 0, false, sent::add));
        assertEquals(1, count("SELECT count(*) FROM anotherim_archive_start WHERE jid = 'zoe@example.com' AND starts_at >= " + (before - 60_000)));
        QuotaTables.forget(DOMAIN);
        assertEquals(1, count("SELECT count(*) FROM anotherim_archive_floor WHERE jid = 'zoe@example.com'"), "kept while nobody has the name");
        assertEquals(0, count("SELECT count(*) FROM anotherim_archive_start WHERE jid = 'bob@example.com'"));
    }

    /** The files stay the deleted account's while its name is shut, in nobody's way, and are not whoever's has it next. */
    @Test
    void theFilesAreItsOwnUntilTheNameIsFree(@TempDir Path dir) throws Exception {
        Uploads.define();
        Sql.define("DELETE FROM anotherim_upload");
        Sql.update("INSERT INTO ofProperty (name, propValue, encrypted) VALUES ('plugin.httpfileupload.fileRepo', ?, 0)", dir.toString());
        for (String id : List.of("one", "two", "bobs", "slot")) {
            Sql.update("INSERT INTO anotherim_upload (id, owner, size, created) VALUES (?, ?, 1, 1)", id, (id.equals("bobs") ? "bob@" : "zoe@") + DOMAIN);
            if (!id.equals("slot")) {
                Files.write(dir.resolve(id), new byte[1]);
            }
        }
        remove("zoe");
        assertFalse(Leftovers.left("zoe", DOMAIN).keySet().stream().anyMatch(what -> what.contains("files")), "they keep no name from being cleared");
        Leftovers.rows("zoe", DOMAIN);
        assertEquals(Map.of(), Leftovers.done("zoe", DOMAIN));
        assertEquals(3, count("SELECT count(*) FROM anotherim_upload WHERE owner = 'zoe@example.com'"));

        assertNull(FreeCommand.free("zoe", DOMAIN, 0, false, sent::add));
        assertEquals(List.of(2L), sent, "the files it had sent");
        assertEquals(0, count("SELECT count(*) FROM anotherim_upload WHERE owner = 'zoe@example.com'"));
        assertEquals(1, count("SELECT count(*) FROM anotherim_upload"), "bob's");
        assertTrue(Files.exists(dir.resolve("one")) && Files.exists(dir.resolve("two")));
    }

    /** Without a word to the files' table the name stays shut. */
    @Test
    void aNameWhoseFilesCannotBeLetGoStaysShut() throws Exception {
        Uploads.define();
        Sql.define("DELETE FROM anotherim_upload");
        remove("zoe");
        Leftovers.rows("zoe", DOMAIN);
        Leftovers.done("zoe", DOMAIN);
        Sql.update("INSERT INTO anotherim_upload (id, owner, size, created) VALUES ('kept', 'zoe@example.com', 1, 1)");
        Sql.define("CREATE TABLE made_up (id text REFERENCES anotherim_upload (id))", "INSERT INTO made_up VALUES ('kept')");
        try {
            assertThrows(SQLException.class, () -> FreeCommand.free("zoe", DOMAIN, 0, false, sent::add));
            assertTrue(Tombstones.contains("zoe"));
        } finally {
            Sql.define("DROP TABLE made_up", "DELETE FROM anotherim_upload");
        }
    }

    @Test
    void whatAModuleHasNotForgottenIsNotCleared() throws Exception {
        remove("zoe");
        Leftovers leftovers = new Leftovers(List.of(username -> {
            throw new IllegalStateException("made up");
        }));
        assertThrows(IllegalStateException.class, () -> leftovers.clear("zoe", DOMAIN));
        assertEquals(List.of("zoe"), Leftovers.waiting(0));
        assertEquals(1, count("SELECT count(*) FROM ofPrivacyList WHERE username = 'zoe'"));
    }

    @Test
    void noQuotaTakesMessagesWhereTheAccountsAreKeptElsewhere() throws Exception {
        Sql.update("INSERT INTO ofProperty (name, propValue) VALUES ('provider.user.className', 'org.jivesoftware.openfire.ldap.LdapUserProvider')");
        assertEquals(0, QuotaTables.trim("zoe", DOMAIN));
        assertEquals(List.of(1, 2, 3, 4, 5), archive());
        Sql.update("DELETE FROM ofProperty WHERE name = 'provider.user.className'");
        assertTrue(QuotaTables.trim("zoe", DOMAIN) > 0);
    }
}
