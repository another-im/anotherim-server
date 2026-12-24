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

import im.another.openfire.server.common.Sql;
import im.another.openfire.server.tombstones.Tombstones;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.admin.AdminManager;
import org.jivesoftware.openfire.auth.AuthFactory;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.sasl.AnonymousSaslServer;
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

    /** As User.setPassword, which only logs a failure. */
    void setPassword(User user, String password) throws Exception {
        AuthFactory.setPassword(user.getUsername(), password);
        UserEventDispatcher.dispatchEvent(user, UserEventDispatcher.EventType.user_modified,
            Map.of("type", "passwordModified"));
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

    boolean mayRegister() {
        return XMPPServer.getInstance().getIQRegisterHandler().isInbandRegEnabled();
    }

    boolean mayChangePassword() {
        return XMPPServer.getInstance().getIQRegisterHandler().canChangePassword();
    }

    JID domain() {
        return new JID(XMPPServer.getInstance().getServerInfo().getXMPPDomain());
    }
}
