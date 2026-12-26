/*
 * Copyright (C) 2026 Another Foundation MTÜ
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
package im.another.openfire.privilege;

import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.component.ComponentEventListener;
import org.jivesoftware.openfire.component.InternalComponentManager;
import org.jivesoftware.openfire.container.Plugin;
import org.jivesoftware.openfire.container.PluginManager;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.roster.RosterEventDispatcher;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.spi.ConnectionAcceptor;
import org.jivesoftware.openfire.spi.ConnectionListener;
import org.jivesoftware.openfire.spi.ConnectionType;
import org.jivesoftware.openfire.spi.NettyConnectionAcceptor;
import org.jivesoftware.openfire.user.PresenceEventDispatcher;
import org.jivesoftware.openfire.user.PresenceEventListener;
import org.jivesoftware.util.JiveGlobals;
import org.jivesoftware.util.PropertyEventDispatcher;
import org.jivesoftware.util.PropertyEventListener;
import org.jivesoftware.util.TaskEngine;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Presence;

import java.io.File;
import java.time.Duration;
import java.util.Map;
import java.util.TimerTask;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/** The plugin: it hangs the parts on Openfire's events and takes them off again. */
public class PrivilegePlugin implements Plugin, ComponentEventListener, PropertyEventListener, PresenceEventListener,
        ConnectionListener.SocketAcceptorEventListener {

    private static final int WAITING_PRESENCES = 1000;
    private static final Duration EXPIRY = Duration.ofSeconds(5);

    private final Origin origin = new Origin();
    private ThreadPoolExecutor worker;
    private Grants grants;
    private Presences presences;
    private Privileges privileges;
    private RosterPushes pushes;
    private TimerTask expiry;

    @Override
    public void initializePlugin(final PluginManager manager, final File directory) {
        final Server server = new OpenfireServer();
        worker = new ThreadPoolExecutor(1, 1, 60, TimeUnit.SECONDS, new ArrayBlockingQueue<>(WAITING_PRESENCES), work -> {
            final Thread thread = new Thread(work, "privilege-presences");
            thread.setDaemon(true);
            return thread;
        });
        worker.allowCoreThreadTimeOut(true);
        grants = new Grants(server, JiveGlobals::getProperty, domain -> presences.arrived(domain));
        presences = new Presences(server, grants, worker);
        privileges = new Privileges(server, grants, presences);
        pushes = new RosterPushes(server, grants);
        expiry = new TimerTask() {
            @Override
            public void run() {
                privileges.requests().expire(System.currentTimeMillis());
            }
        };

        for (final String property : JiveGlobals.getPropertyNames()) {
            if (property.startsWith(Grants.PREFIX)) {
                grants.read(property.substring(Grants.PREFIX.length())); // a mistake is in the log from the start
            }
        }
        for (final ConnectionListener port : XMPPServer.getInstance().getConnectionManager().getListeners(ConnectionType.COMPONENT)) {
            port.add(this);
            if (port.getConnectionAcceptor() != null) {
                acceptorStarting(port.getConnectionAcceptor());
            }
        }
        InterceptorManager.getInstance().addInterceptor(privileges);
        RosterEventDispatcher.addListener(pushes);
        PresenceEventDispatcher.addListener(this);
        PropertyEventDispatcher.addListener(this);
        TaskEngine.getInstance().scheduleAtFixedRate(expiry, EXPIRY, EXPIRY);
        InternalComponentManager.getInstance().addListener(this); // tells of those connected already
    }

    @Override
    public void destroyPlugin() {
        InternalComponentManager.getInstance().removeListener(this);
        PropertyEventDispatcher.removeListener(this);
        PresenceEventDispatcher.removeListener(this);
        RosterEventDispatcher.removeListener(pushes);
        TaskEngine.getInstance().cancelScheduledTask(expiry);
        grants.clear();
        InterceptorManager.getInstance().removeInterceptor(privileges);
        for (final ConnectionListener port : XMPPServer.getInstance().getConnectionManager().getListeners(ConnectionType.COMPONENT)) {
            port.remove(this);
            if (port.getConnectionAcceptor() instanceof NettyConnectionAcceptor acceptor) {
                acceptor.removeChannelHandler(origin);
            }
        }
        worker.shutdownNow();
    }

    // --- the component ports: Openfire makes a new acceptor when one's settings change

    @Override
    public void acceptorStarting(final ConnectionAcceptor acceptor) {
        if (acceptor instanceof NettyConnectionAcceptor netty) {
            netty.addChannelHandler(origin);
        }
    }

    @Override
    public void acceptorStopping(final ConnectionAcceptor acceptor) { }

    // --- the components

    @Override
    public void componentRegistered(final JID component) {
        grants.connected(component.getDomain());
    }

    @Override
    public void componentUnregistered(final JID component) {
        grants.disconnected(component.getDomain());
    }

    @Override
    public void componentInfoReceived(final IQ info) { }

    // --- the properties

    @Override
    public void propertySet(final String property, final Map<String, Object> params) {
        if (property.startsWith(Grants.PREFIX)) {
            grants.changed(property.substring(Grants.PREFIX.length()));
        }
    }

    @Override
    public void propertyDeleted(final String property, final Map<String, Object> params) {
        propertySet(property, params);
    }

    @Override
    public void xmlPropertySet(final String property, final Map<String, Object> params) { }

    @Override
    public void xmlPropertyDeleted(final String property, final Map<String, Object> params) { }

    // --- the accounts' presence

    @Override
    public void availableSession(final ClientSession session, final Presence presence) {
        presenceChanged(session, presence);
    }

    @Override
    public void unavailableSession(final ClientSession session, final Presence presence) {
        presenceChanged(session, presence);
    }

    @Override
    public void presenceChanged(final ClientSession session, final Presence presence) {
        final Presence copy = presence.createCopy();
        copy.setFrom(session.getAddress());
        presences.own(copy);
    }

    @Override
    public void subscribedToPresence(final JID subscriber, final JID authorizer) { }

    @Override
    public void unsubscribedToPresence(final JID unsubscriber, final JID recipient) { }
}
