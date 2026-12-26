/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.register;

import im.another.openfire.server.access.PasswordChange;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.tombstones.Tombstones;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.admin.AdminManager;
import org.jivesoftware.openfire.auth.AuthFactory;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.sasl.AnonymousSaslServer;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.user.User;
import org.jivesoftware.openfire.user.UserAlreadyExistsException;
import org.jivesoftware.openfire.user.UserManager;
import org.jivesoftware.openfire.user.UserNotFoundException;
import org.xmpp.packet.JID;

import java.sql.SQLException;
import java.util.Map;

/** What the registration does with Openfire's accounts. */
class Accounts {
    User get(String username) throws UserNotFoundException {
        return UserManager.getInstance().getUser(username);
    }

    boolean exists(String username) {
        try {
            get(username);
            return true;
        } catch (UserNotFoundException e) {
            return false;
        }
    }

    void create(String username, String password) throws UserAlreadyExistsException {
        UserManager.getInstance().createUser(username, password, null, null);
    }

    /** As User.setPassword, which only logs a failure. BY, the session that asked, stays; the account's others end (PasswordChange). */
    void setPassword(User user, String password, ClientSession by) throws Exception {
        AuthFactory.setPassword(user.getUsername(), password);
        UserEventDispatcher.dispatchEvent(user, UserEventDispatcher.EventType.user_modified,
            Map.of("type", "passwordModified", PasswordChange.BY, by));
    }

    /** The account with its roster; its sessions are ended by the module tombstones. */
    void delete(User user) {
        UserManager.getInstance().deleteUser(user);
        XMPPServer.getInstance().getRosterManager().deleteRoster(
            XMPPServer.getInstance().createJID(user.getUsername(), null));
    }

    boolean isAdmin(String username) {
        return AdminManager.getInstance().isUserAdmin(username, false);
    }

    boolean tombstoned(String username) throws SQLException {
        return Tombstones.contains(username);
    }

    /** A name no account may have: a guest's, while the domain takes guests. */
    boolean guestName(String username) {
        return AnonymousSaslServer.ENABLED.getValue() && Tombstones.guestShaped(username);
    }

    /** Whether some client of USERNAME holds a FAST token (XEP-0484). */
    boolean hasTokens(String username) throws SQLException {
        return !Sql.query("SELECT 1 FROM ofFastToken WHERE username = ? LIMIT 1", rs -> 1, username).isEmpty();
    }

    /** Openfire's own registration: false in our image, where the plugin alone registers. */
    boolean inband() {
        return XMPPServer.getInstance().getIQRegisterHandler().isInbandRegEnabled();
    }

    Ways ways() {
        return Ways.now(inband());
    }

    /** By the property register.password, or without it as Openfire's own of that name says; never with accounts it only reads. */
    boolean mayChangePassword() {
        String own = Settings.text("register.password").trim();
        return own.isEmpty() ? XMPPServer.getInstance().getIQRegisterHandler().canChangePassword()
            : Boolean.parseBoolean(own) && !UserManager.getUserProvider().isReadOnly();
    }

    JID domain() {
        return new JID(XMPPServer.getInstance().getServerInfo().getXMPPDomain());
    }
}
