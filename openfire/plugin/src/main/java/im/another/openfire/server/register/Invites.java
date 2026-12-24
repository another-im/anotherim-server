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
package im.another.openfire.server.register;

import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.common.Sql;
import org.jivesoftware.openfire.admin.AdminManager;

import java.nio.charset.StandardCharsets;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.HexFormat;
import java.util.List;

/**
 * Invitations (XEP-0401, XEP-0445, XEP-0379), in the table anotherim_invites. A token is 192 random bits, used once,
 * good for plugin.anotherim.invites.expire seconds (5 days); the table holds its SHA-256 only. The rules are ejabberd's
 * mod_invites': an account's invitations make at most plugin.anotherim.invites.max accounts (10), an administrator's any
 * number; a token stands for the proof of work only when its inviter did not come by an invitation himself, so that
 * one solved proof brings at most that many accounts without one, not a tree of them.
 */
class Invites {
    /** CONTACT: a contact's (?roster), who may register with it when IBR; the other two an account's (?register). */
    enum Kind { CONTACT, ACCOUNT, ACCOUNT_AND_CONTACT }

    /** A row; inviter null: the server's own (made by SQL), accountName null: any. */
    record Invite(String hash, Kind kind, String inviter, String accountName, long expiresAt, String invitee) {
        boolean live(long now) {
            return invitee == null && now < expiresAt;
        }

        /** Whether the new account and the inviter become contacts. */
        boolean contact() {
            return inviter != null && kind != Kind.ACCOUNT;
        }
    }

    /** Refused, with the text for the user. */
    static class RefusedException extends Exception {
        RefusedException(String text) {
            super(text);
        }
    }

    /** Unused live invitations an account may hold, contact invitations included. */
    static final int MAX_LIVE = 100;
    private static final int MAX_TOKEN = 128;
    private static final String COLUMNS = "token_hash, kind, inviter, account_name, expires_at, invitee";

    static void define() throws SQLException {
        Sql.define(
            """
            CREATE TABLE IF NOT EXISTS anotherim_invites (
              token_hash text PRIMARY KEY,
              kind text NOT NULL,
              inviter text,
              account_name text,
              created_at bigint NOT NULL,
              expires_at bigint NOT NULL,
              invitee text,
              made_account boolean NOT NULL DEFAULT false)""",
            "CREATE INDEX IF NOT EXISTS anotherim_invites_inviter ON anotherim_invites (inviter)",
            "CREATE INDEX IF NOT EXISTS anotherim_invites_invitee ON anotherim_invites (invitee)",
            "CREATE INDEX IF NOT EXISTS anotherim_invites_account ON anotherim_invites (account_name)");
    }

    static String hash(String token) {
        return HexFormat.of().formatHex(Hashcash.sha256(token.getBytes(StandardCharsets.UTF_8)));
    }

    static long now() {
        return System.currentTimeMillis() / 1000;
    }

    static long lifetime() {
        return Math.max(60, Settings.number("invites.expire", 5 * 86400));
    }

    static int max() {
        return Settings.number("invites.max", 10);
    }

    boolean isAdmin(String username) {
        return AdminManager.getInstance().isUserAdmin(username, false);
    }

    /** Whether USERNAME's invitations may make accounts. */
    boolean mayInviteAccounts(String username) {
        return isAdmin(username) || Settings.on("invites.users", true);
    }

    /** A new invitation of INVITER's; its token, told here only. */
    synchronized String create(Kind kind, String inviter, String accountName) throws SQLException, RefusedException {
        long now = now();
        Sql.update("DELETE FROM anotherim_invites WHERE invitee IS NULL AND expires_at <= ?", now);
        if (!isAdmin(inviter)) {
            if (count("inviter = ? AND invitee IS NULL", inviter) >= MAX_LIVE
                    || kind != Kind.CONTACT && accounts(inviter, true) >= max()) {
                throw new RefusedException("Maximum number of invites reached");
            }
        }
        if (accountName != null && reserved(accountName, null)) {
            throw new RefusedException("Username is reserved");
        }
        String token = Hashcash.randomHex(24);
        Sql.update("INSERT INTO anotherim_invites (token_hash, kind, inviter, account_name, created_at, expires_at)"
            + " VALUES (?, ?, ?, ?, ?, ?)", hash(token), kind.name(), inviter, accountName, now, now + lifetime());
        return token;
    }

    /** The invitation of TOKEN that can still make an account, or null. */
    Invite forAccount(String token) throws SQLException {
        return token == null || token.isEmpty() || token.length() > MAX_TOKEN ? null : byHash(hash(token));
    }

    Invite byHash(String hash) throws SQLException {
        List<Invite> found = Sql.query("SELECT " + COLUMNS + " FROM anotherim_invites WHERE token_hash = ?", Invites::row, hash);
        return found.isEmpty() || !mayRegister(found.get(0)) ? null : found.get(0);
    }

    private boolean mayRegister(Invite invite) throws SQLException {
        boolean admins = invite.inviter() == null || isAdmin(invite.inviter());
        return mayRegister(invite, now(), admins, admins || mayInviteAccounts(invite.inviter()),
            admins ? 0 : accounts(invite.inviter(), false), max());
    }

    /** The rule of it: live, its inviter allowed, and below the accounts his invitations made. */
    static boolean mayRegister(Invite invite, long now, boolean byAdmin, boolean allowed, int made, int max) {
        return invite.live(now) && (byAdmin || allowed && made < max);
    }

    /** Whether INVITE stands for the proof of work: its inviter registered without an invitation. */
    boolean standsForProof(Invite invite) throws SQLException {
        return invite.inviter() == null || count("invitee = ? AND made_account", invite.inviter()) == 0;
    }

    /** Whether a live invitation other than HASH's keeps USERNAME for its invitee. */
    boolean reserved(String username, String hash) throws SQLException {
        return !Sql.query("SELECT 1 FROM anotherim_invites WHERE account_name = ? AND invitee IS NULL AND expires_at > ?"
            + " AND token_hash <> ?", rs -> 1, username, now(), hash == null ? "" : hash).isEmpty();
    }

    /** Uses INVITE up for the account USERNAME; false when it is used, expired or past its inviter's number. */
    synchronized boolean redeem(Invite invite, String username) throws SQLException {
        return byHash(invite.hash()) != null
            && Sql.update("UPDATE anotherim_invites SET invitee = ?, made_account = true"
                + " WHERE token_hash = ? AND invitee IS NULL AND expires_at > ?", username, invite.hash(), now()) == 1;
    }

    /** Gives INVITE back: the account was not made. */
    void unredeem(Invite invite, String username) throws SQLException {
        Sql.update("UPDATE anotherim_invites SET invitee = NULL, made_account = false WHERE token_hash = ? AND invitee = ?",
            invite.hash(), username);
    }

    /** Uses up OWNER's contact invitation TOKEN for the contact BAREJID (XEP-0379); false when it is no such token. */
    boolean redeemContact(String token, String owner, String bareJid) throws SQLException {
        return token != null && !token.isEmpty() && token.length() <= MAX_TOKEN
            && Sql.update("UPDATE anotherim_invites SET invitee = ? WHERE token_hash = ? AND inviter = ? AND kind = 'CONTACT'"
                + " AND invitee IS NULL AND expires_at > ?", bareJid, hash(token), owner, now()) == 1;
    }

    /** The invitations of a deleted account that nobody used. */
    void forget(String username) throws SQLException {
        Sql.update("DELETE FROM anotherim_invites WHERE inviter = ? AND invitee IS NULL", username);
    }

    /** The accounts INVITER's invitations made, and with PROMISED those the unused account invitations may make. */
    private int accounts(String inviter, boolean promised) throws SQLException {
        return promised
            ? count("inviter = ? AND (made_account OR kind <> 'CONTACT' AND invitee IS NULL)", inviter)
            : count("inviter = ? AND made_account", inviter);
    }

    private static int count(String where, String arg) throws SQLException {
        return Sql.query("SELECT count(*) FROM anotherim_invites WHERE " + where, rs -> rs.getInt(1), arg).get(0);
    }

    private static Invite row(ResultSet rs) throws SQLException {
        return new Invite(rs.getString(1), Kind.valueOf(rs.getString(2)), rs.getString(3), rs.getString(4),
            rs.getLong(5), rs.getString(6));
    }

    // The invitation's URI

    static String uri(Kind kind, String token, String domain, String inviter, String accountName, boolean ibr) {
        if (kind == Kind.CONTACT) {
            return "xmpp:" + escape(inviter) + "@" + domain + "?roster;preauth=" + token + (ibr ? ";ibr=y" : "");
        }
        return "xmpp:" + (accountName == null ? "" : escape(accountName) + "@") + domain + "?register;preauth=" + token;
    }

    /** A localpart in an XMPP URI (RFC 5122): all but the unreserved characters percent-encoded. */
    static String escape(String localpart) {
        StringBuilder out = new StringBuilder();
        for (byte b : localpart.getBytes(StandardCharsets.UTF_8)) {
            char c = (char) (b & 0xff);
            if (c < 0x80 && (Character.isLetterOrDigit(c) || "-._~".indexOf(c) >= 0)) {
                out.append(c);
            } else {
                out.append('%').append(HexFormat.of().withUpperCase().toHexDigits(b));
            }
        }
        return out.toString();
    }
}
