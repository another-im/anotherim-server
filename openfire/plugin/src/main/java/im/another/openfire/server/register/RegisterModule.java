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

import im.another.openfire.server.Module;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.common.StreamFeatures;
import org.dom4j.DocumentHelper;
import org.dom4j.QName;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.commands.AdHocCommandHandler;
import org.jivesoftware.openfire.event.SessionEventDispatcher;
import org.jivesoftware.openfire.event.SessionEventListener;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.event.UserEventListener;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.Session;
import org.jivesoftware.openfire.user.User;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.lang.ref.WeakReference;
import java.util.List;
import java.util.Map;

/**
 * Registration and invitations. Properties, all plugin.anotherim.*: register.pow (hex digits, 6; 0 none),
 * register.timeout (seconds between two accounts of an address, 600; 0 or infinity no limit), invites.users (accounts
 * may invite accounts, true), invites.max (10), invites.expire (seconds, 432000).
 */
public class RegisterModule implements Module, SessionEventListener, UserEventListener {
    private static final Logger Log = LoggerFactory.getLogger(RegisterModule.class);

    private final Accounts accounts = new Accounts();
    private final Invites invites = new Invites();
    private final PreLogin preLogin = new PreLogin();
    private final List<InviteCommand> commands = List.of(
        new InviteCommand(InviteCommand.INVITE, invites, accounts),
        new InviteCommand(InviteCommand.CREATE_ACCOUNT, invites, accounts));
    private Contacts contacts;
    private RegisterHandler handler;
    private StreamFeatures features;

    @Override
    public String name() {
        return "register";
    }

    /** The handler first: were the tables to fail, registrations are refused, not made by Openfire's own handler. */
    @Override
    public void start() {
        if (!Sql.available(Log, "Registration is Openfire's own: no proof of work, no limit per address, no invitations.")) {
            return;
        }
        XMPPServer server = XMPPServer.getInstance();
        contacts = new Contacts(invites);
        handler = new RegisterHandler(server.getSessionManager()::getSession, accounts, invites, contacts);
        server.getIQRouter().addHandler(handler);
        InterceptorManager.getInstance().addInterceptor(preLogin);
        InterceptorManager.getInstance().addInterceptor(contacts);
        SessionEventDispatcher.addListener(this);
        UserEventDispatcher.addListener(this);
        try {
            Invites.define();
        } catch (Exception e) {
            Log.error("No table for the invitations: nobody can register until the plugin starts with its database", e);
            return;
        }
        AdHocCommandHandler adHoc = server.getAdHocCommandHandler();
        commands.forEach(adHoc::addCommand);
        features = StreamFeatures.register(session -> accounts.mayRegister()
            ? List.of(DocumentHelper.createElement(QName.get("register", "urn:xmpp:ibr-token:0"))) : List.of());
        if (features == null) {
            Log.warn("Invitations are not announced to clients (urn:xmpp:ibr-token:0): this Openfire has no stream feature providers");
        }
    }

    @Override
    public void stop() {
        if (handler == null) { // off, see start
            return;
        }
        XMPPServer server = XMPPServer.getInstance();
        if (features != null) {
            features.unregister();
        }
        commands.forEach(server.getAdHocCommandHandler()::removeCommand);
        UserEventDispatcher.removeListener(this);
        SessionEventDispatcher.removeListener(this);
        InterceptorManager.getInstance().removeInterceptor(contacts);
        InterceptorManager.getInstance().removeInterceptor(preLogin);
        server.getIQRouter().removeHandler(handler);
        contacts.stop();
    }

    @Override
    public void sessionCreated(Session session) {
        if (session instanceof LocalClientSession local && local.getConnection() != null) {
            local.setSessionData(RegisterHandler.CONNECTION, new WeakReference<>(local.getConnection()));
        }
    }

    @Override
    public void sessionDestroyed(Session session) {
    }

    @Override
    public void anonymousSessionCreated(Session session) {
    }

    @Override
    public void anonymousSessionDestroyed(Session session) {
    }

    @Override
    public void resourceBound(Session session) {
    }

    @Override
    public void userDeleting(User user, Map<String, Object> params) {
        contacts.forget(user.getUsername());
    }

    @Override
    public void userCreated(User user, Map<String, Object> params) {
    }

    @Override
    public void userModified(User user, Map<String, Object> params) {
    }
}
