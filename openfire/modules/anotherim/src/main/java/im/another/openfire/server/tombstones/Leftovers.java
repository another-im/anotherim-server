/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.tombstones;

import im.another.openfire.server.common.Sql;
import im.another.openfire.server.quota.Quota;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.pep.PEPService;
import org.jivesoftware.openfire.pep.PEPServiceManager;
import org.jivesoftware.openfire.privacy.PrivacyList;
import org.jivesoftware.openfire.privacy.PrivacyListManager;
import org.jivesoftware.openfire.pubsub.CachingPubsubPersistenceProvider;
import org.jivesoftware.openfire.pubsub.Node;
import org.jivesoftware.openfire.pubsub.NodeAffiliate;
import org.jivesoftware.openfire.pubsub.PubSubService;
import org.jivesoftware.openfire.user.DefaultUserProvider;
import org.jivesoftware.openfire.user.UserManager;
import org.jivesoftware.util.cache.Cache;
import org.jivesoftware.util.cache.CacheFactory;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;

import java.io.Serializable;
import java.sql.SQLException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.function.Consumer;

/**
 * What a deleted account leaves behind, and clearing it. Openfire removes some of it at a deletion and leaves the rest:
 * personal nodes with private storage, block lists, hashes of the password. Each name in anotherim_tombstones without
 * cleared_at is cleared, whoever deleted it and whether this plugin ran then. A message of two people is one row of the
 * archive and stays while the other can see it. The files it sent stay its own until the name is given away (FreeCommand).
 */
class Leftovers {
    private static final Logger Log = LoggerFactory.getLogger(Leftovers.class);

    /** Tables with a row or more of the account alone: what it is called, table and column; JID: the column has the address. */
    private record Kept(String name, String table, String column, boolean jid) {
    }

    private static final List<Kept> KEPT = List.of(
        new Kept("personal nodes", "ofPubsubItem", "serviceID", true),
        new Kept("personal nodes", "ofPubsubSubscription", "serviceID", true),
        new Kept("personal nodes", "ofPubsubAffiliation", "serviceID", true),
        new Kept("personal nodes", "ofPubsubNodeJIDs", "serviceID", true),
        new Kept("personal nodes", "ofPubsubNodeGroups", "serviceID", true),
        new Kept("personal nodes", "ofPubsubDefaultConf", "serviceID", true),
        new Kept("personal nodes", "ofPubsubNode", "serviceID", true),
        new Kept("rights in others' nodes", "ofPubsubAffiliation", "jid", true),
        new Kept("rights in others' nodes", "ofPubsubSubscription", "owner", true),
        new Kept("block lists", "ofPrivacyList", "username", false),
        new Kept("messages that waited", "ofOffline", "username", false),
        new Kept("the vCard", "ofVCard", "username", false),
        new Kept("the last presence", "ofPresence", "username", false),
        new Kept("password hashes", "ofUserScram", "username", false),
        new Kept("device tokens", "ofFastToken", "username", false),
        new Kept("properties", "ofUserProp", "username", false),
        new Kept("properties", "ofUserFlag", "username", false),
        new Kept("limits of its own", "anotherim_account_limit", "username", false),
        new Kept("what it was told of its quota", "anotherim_quota_told", "username", false),
        new Kept("push registrations", "ofAnotherimPush", "username", false),
        new Kept("rooms it follows", "anotherim_followers", "jid", true));

    /** Openfire's caches by a username or an address. It empties them itself at a deletion, but not when one goes past it, by SQL. */
    private static final List<String> CACHES = List.of("User", "Roster", "RosterItems", "VCard", "Offline Message Size",
        "Offline Presence Cache", "Last Activity Cache");

    private final List<Consumer<String>> modules;
    /** Told of in the log once: the next try comes within seconds. */
    private final Set<String> told = new HashSet<>();
    /** Names not to be tried before a time. */
    private final Map<String, Long> later = new HashMap<>();
    private boolean elsewhere;

    /**
     * MODULES: those that keep something of an account in memory too; each has forgotten the username it is given when it
     * returns.
     */
    Leftovers(List<Consumer<String>> modules) {
        this.modules = modules;
    }

    /** Clears those that wait. One that fails, or is not clear, is tried again a minute later, and holds up no other. */
    void pass(String domain, int after) throws SQLException {
        if (!(UserManager.getUserProvider() instanceof DefaultUserProvider)) {
            if (!elsewhere) {
                elsewhere = true;
                Log.warn("What deleted accounts left is not cleared: this server's accounts are not kept in its own database");
            }
            return;
        }
        long now = System.nanoTime();
        later.values().removeIf(at -> at - now <= 0);
        for (String username : waiting(after)) {
            if (later.containsKey(username)) {
                continue;
            }
            try {
                if (clear(username, domain)) {
                    Log.info("What the deleted account {} left is cleared", username);
                    continue;
                }
            } catch (SQLException | RuntimeException e) {
                Log.warn("What the deleted account {} left could not be cleared", username, e);
            }
            later.put(username, now + Duration.ofMinutes(1).toNanos());
        }
    }

    /** What is left of an account by name, with the number of rows; empty when it is all gone. */
    static Map<String, Long> left(String username, String domain) throws SQLException {
        String jid = username + "@" + domain;
        Map<String, Long> left = new LinkedHashMap<>();
        for (Kept kept : KEPT) {
            if (there(kept.table())) {
                long rows = Sql.query("SELECT count(*) FROM " + kept.table() + " WHERE " + kept.column() + " = ?",
                    rs -> rs.getLong(1), kept.jid() ? jid : username).get(0);
                if (rows > 0) {
                    left.merge(kept.name(), rows, Long::sum);
                }
            }
        }
        if (there("ofRoster")) {
            long rows = Sql.query("SELECT count(*) FROM ofRoster WHERE username = ?", rs -> rs.getLong(1), username).get(0);
            if (rows > 0) {
                left.put("contacts", rows);
            }
        }
        long rows = Quota.unseen(jid, domain);
        if (rows > 0) {
            left.put("archived messages nobody else can see", rows);
        }
        return left;
    }

    private static boolean there(String table) throws SQLException {
        return Sql.query("SELECT to_regclass(?) IS NOT NULL", rs -> rs.getBoolean(1), table.toLowerCase(Locale.ROOT)).get(0);
    }

    /** The deleted accounts that wait to be cleared: after a moment, for what their last sessions still write. */
    static List<String> waiting(int seconds) throws SQLException {
        return Sql.query("SELECT username FROM anotherim_tombstones WHERE cleared_at IS NULL"
            + " AND deleted_at <= extract(epoch FROM now())::bigint - ? ORDER BY deleted_at", rs -> rs.getString(1), seconds);
    }

    /** What keeps one from being cleared: it is no deleted account's name (any more), or it is somebody's. */
    private static boolean gone(Sql.Tx tx, String username) throws SQLException {
        return tx.any("SELECT 1 FROM anotherim_tombstones WHERE username = ? AND cleared_at IS NULL FOR UPDATE", username)
            && !tx.any("SELECT 1 FROM ofUser WHERE username = ?", username);
    }

    /**
     * Clears one, in the server's memory and in the database; can be run again. False when something is left. A step that
     * fails throws, and the name is not cleared: the database alone does not show what is still in memory.
     */
    boolean clear(String username, String domain) throws SQLException {
        boolean[] gone = new boolean[1];
        Sql.transaction(tx -> gone[0] = gone(tx, username));
        if (!gone[0]) {
            return false;
        }
        modules.forEach(module -> module.accept(username)); // one that has not done it yet throws: not cleared, and tried again
        blockLists(username);
        JID jid = new JID(username, domain, null, true);
        flush(); // what is given to it or taken from it is in the database some seconds late
        leaveNodes(jid);
        nodes(jid);
        rows(username, domain);
        nodes(jid); // a contact may have asked for them, and so had them read, just before
        for (String name : CACHES) {
            Cache<Serializable, Serializable> cache = CacheFactory.createCache(name); // the one there is
            cache.remove(username);
            cache.remove(jid.toString());
        }
        Map<String, Long> left = done(username, domain);
        if (!left.isEmpty() && told.add(username)) {
            Log.warn("Of the deleted account {} there is still: {}. It is tried again every minute", username, left);
        }
        return left.isEmpty();
    }

    /** The database's part, in one transaction that asks once more whose the name is, and keeps it from being freed meanwhile. */
    static void rows(String username, String domain) throws SQLException {
        String jid = username + "@" + domain;
        Sql.transaction(tx -> {
            if (!gone(tx, username)) {
                return;
            }
            if (there("ofRosterGroups")) {
                tx.update("DELETE FROM ofRosterGroups WHERE rosterID IN (SELECT rosterID FROM ofRoster WHERE username = ?)", username);
                tx.update("DELETE FROM ofRoster WHERE username = ?", username);
            }
            for (Kept kept : KEPT) {
                if (there(kept.table())) {
                    tx.update("DELETE FROM " + kept.table() + " WHERE " + kept.column() + " = ?", kept.jid() ? jid : username);
                }
            }
            Quota.letGo(tx, jid, domain);
        });
    }

    /** Openfire takes these away itself at a deletion; one that went past it, by SQL, leaves them, and rooms have them in memory. */
    static Map<String, Long> rights(String username, String domain) throws SQLException {
        String jid = username + "@" + domain;
        Map<String, Long> rights = new LinkedHashMap<>();
        for (Kept kept : List.of(new Kept("rights in rooms", "ofMucAffiliation", "jid", true), new Kept("rights in rooms", "ofMucMember", "jid", true),
                new Kept("groups", "ofGroupUser", "username", false))) {
            long rows = Sql.query("SELECT count(*) FROM " + kept.table() + " WHERE " + kept.column() + " = ?", rs -> rs.getLong(1),
                kept.jid() ? jid : username).get(0);
            if (rows > 0) {
                rights.merge(kept.name(), rows, Long::sum);
            }
        }
        if (!Sql.query("SELECT 1 FROM ofProperty WHERE name = 'admin.authorizedJIDs' AND ? = ANY(regexp_split_to_array(propValue, '[, ]+'))", rs -> 1, jid).isEmpty()) {
            rights.put("administration of the server", 1L);
        }
        return rights;
    }

    /** Notes that it is cleared, if it is; else what is left. */
    static Map<String, Long> done(String username, String domain) throws SQLException {
        Map<String, Long> left = left(username, domain);
        if (left.isEmpty()) {
            Sql.update("UPDATE anotherim_tombstones t SET cleared_at = extract(epoch FROM now())::bigint WHERE username = ?"
                + " AND NOT EXISTS (SELECT 1 FROM ofUser u WHERE u.username = t.username)", username);
        }
        return left;
    }

    /** Its own nodes: out of memory, and what waits to be written is written before the rows go. */
    private static void nodes(JID jid) {
        PEPServiceManager services = XMPPServer.getInstance().getIQPEPHandler().getServiceManager();
        services.remove(jid);
        flush();
    }

    private static void flush() {
        if (XMPPServer.getInstance().getPubSubModule().getPersistenceProvider() instanceof CachingPubsubPersistenceProvider pending) {
            pending.flushPendingChanges(false);
        }
    }

    /** One by one: Openfire's deletePrivacyLists leaves the default one, which is the block list, in its cache. */
    private static void blockLists(String username) {
        PrivacyListManager lists = PrivacyListManager.getInstance();
        PrivacyList first = lists.getDefaultPrivacyList(username);
        if (first != null) {
            lists.deletePrivacyList(username, first.getName());
        }
        lists.deletePrivacyLists(username);
    }

    /** What others gave it: a place on a list of who may read, a subscription. */
    private static void leaveNodes(JID jid) throws SQLException {
        record At(String service, String node) {
        }
        List<At> nodes = new ArrayList<>(Sql.query("SELECT serviceID, nodeID FROM ofPubsubAffiliation WHERE jid = ? AND serviceID <> ?"
            + " UNION SELECT serviceID, nodeID FROM ofPubsubSubscription WHERE owner = ? AND serviceID <> ?",
            rs -> new At(rs.getString(1), rs.getString(2)), jid.toString(), jid.toString(), jid.toString(), jid.toString()));
        for (At at : nodes) {
            PubSubService service = service(at.service());
            Node node = service == null ? null : service.getNode(at.node());
            if (node == null) {
                continue;
            }
            node.getSubscriptions(jid).forEach(node::cancelSubscription);
            NodeAffiliate affiliate = node.getAffiliate(jid);
            if (affiliate == null) {
                continue;
            }
            switch (affiliate.getAffiliation().name()) {
                case "owner" -> node.removeOwner(jid);
                case "publisher" -> node.removePublisher(jid);
                case "outcast" -> node.removeOutcast(jid);
                default -> node.addNoneAffiliation(jid); // a member, which Openfire knows by our patch alone
            }
        }
        flush();
    }

    private static PubSubService service(String id) {
        if (!id.contains("@")) {
            return XMPPServer.getInstance().getPubSubModule();
        }
        PEPService service = XMPPServer.getInstance().getIQPEPHandler().getServiceManager().getPEPService(new JID(id), false);
        return service;
    }
}
