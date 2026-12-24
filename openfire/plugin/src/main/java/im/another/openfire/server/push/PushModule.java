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
package im.another.openfire.server.push;

import im.another.openfire.server.Module;
import org.jivesoftware.database.DbConnectionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.event.UserEventListener;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.user.User;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.List;
import java.util.Map;

/**
 * Push (XEP-0357): what mod_apush does on anotherim-server's ejabberd, for
 * every client's registration. The official pushnotification plugin is not
 * loaded beside it: a namespace has one handler. For one node: in a cluster
 * each would count, hold and decide for itself.
 */
public final class PushModule implements Module {
    private static final Logger Log = LoggerFactory.getLogger(PushModule.class);
    private static final int SWEEP_MOST = 1000;

    /** A registration as the account's owner may see it. */
    public record Shown(String id, String service, String resource, String module, long created, long updated) {
    }

    private OpenfireServer server;
    private RegistrationStore store;
    private Lanes lanes;
    private Taps taps;
    private PushIqHandler handler;
    private final UserEventListener users = new UserEventListener() {
        @Override
        public void userCreated(User user, Map<String, Object> params) {
        }

        @Override
        public void userDeleting(User user, Map<String, Object> params) {
            String name = user.getUsername();
            if (store.knows(name) && !lanes.submit(name, d -> store.deleteAll(name))) {
                store.deleteAll(name);
            }
        }

        @Override
        public void userModified(User user, Map<String, Object> params) {
        }
    };

    @Override
    public String name() {
        return "push";
    }

    @Override
    public void start() throws Exception {
        XMPPServer xmpp = XMPPServer.getInstance();
        if (xmpp.getPluginManager().isInstalled("pushnotification")) {
            Log.error("Push is off: the pushnotification plugin is installed. One of the two can answer XEP-0357; remove it.");
            return;
        }
        store = new RegistrationStore(DbConnectionManager::getConnection);
        store.open();
        server = new OpenfireServer(unacked());
        lanes = new Lanes(() -> new Decider(server, store), Settings::current);
        server.lanes(lanes);
        taps = new Taps(server, store, lanes);
        handler = new PushIqHandler(server, lanes);

        // the sessions there already: a plugin may be loaded at any time
        for (String user : store.known()) {
            xmpp.getSessionManager().getSessions(user).forEach(s -> lanes.submit(user, d -> store.of(user).stream()
                .filter(r -> r.resource.equals(s.getAddress().getResource()))
                .forEach(r -> server.registered(user, r.resource, true))));
        }
        server.look();
        lanes.start();
        lanes.every(server::look, 1, 1);
        lanes.every(this::sweep, 60, 60);
        UserEventDispatcher.addListener(users);
        InterceptorManager.getInstance().addInterceptor(taps);
        xmpp.getIQRouter().addHandler(handler);
        xmpp.getIQDiscoInfoHandler().addUserFeaturesProvider(handler);
        Xml.SEALED_SIGNALS.forEach(xmpp.getIQDiscoInfoHandler()::addServerFeature);
        if (server.seesUnacked() && !Settings.asksEachTime()) {
            Log.warn("Push goes without its check for messages not acknowledged: stream.management.requestFrequency is not 1. "
                + "A frozen device is pushed once its connection ends.");
        }
        Log.info("Push is on: {}, {} accounts registered", Settings.current(), store.known().size());
    }

    private static UnackedQueue unacked() {
        try {
            return UnackedQueue.open();
        } catch (ReflectiveOperationException | LinkageError e) {
            Log.warn("Push goes without its check for messages not acknowledged: this Openfire does not show them ({}). "
                + "A frozen device is pushed once its connection ends.", e.toString());
            return null;
        }
    }

    @Override
    public void stop() {
        XMPPServer xmpp = XMPPServer.getInstance();
        if (handler != null) {
            Xml.SEALED_SIGNALS.forEach(xmpp.getIQDiscoInfoHandler()::removeServerFeature);
            xmpp.getIQDiscoInfoHandler().removeUserFeaturesProvider(handler);
            xmpp.getIQRouter().removeHandler(handler);
        }
        if (taps != null) {
            InterceptorManager.getInstance().removeInterceptor(taps);
        }
        UserEventDispatcher.removeListener(users);
        if (lanes != null) {
            lanes.stop();
        }
        if (server != null) {
            server.forgetSessions();
        }
        handler = null;
        taps = null;
        lanes = null;
        server = null;
    }

    /** Every client's registrations that no session enabled for long go: clients enable on every connect. */
    private void sweep() {
        int days = Settings.staleAfterDays();
        if (days == 0) {
            return;
        }
        long before = System.currentTimeMillis() - days * 86_400_000L;
        for (RegistrationStore.Stale s : store.stale(before, SWEEP_MOST)) {
            String id = Registration.id(s.username(), s.service(), s.node());
            lanes.submit(s.username(), d -> store.of(s.username()).stream()
                .filter(r -> r.id.equals(id) && r.updated < before).toList().forEach(d::drop));
        }
    }

    /** An account's registrations, for XEP-0494. Not for Openfire's I/O threads: it may read the database. */
    public List<Shown> list(String username) {
        return store == null ? List.of() : store.of(username).stream()
            .map(r -> new Shown(r.id, r.service, r.resource, r.module, r.created, r.updated)).toList();
    }

    /** Revokes one of them, by its id, soon. False when there is too much to do. */
    public boolean revoke(String username, String id) {
        return lanes != null && lanes.submit(username,
            d -> store.of(username).stream().filter(r -> r.id.equals(id)).toList().forEach(d::drop));
    }
}
