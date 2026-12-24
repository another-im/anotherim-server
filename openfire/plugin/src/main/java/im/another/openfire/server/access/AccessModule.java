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
package im.another.openfire.server.access;

import im.another.openfire.server.Module;
import im.another.openfire.server.common.Sessions;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.common.Worker;
import org.dom4j.Element;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.disco.UserFeaturesProvider;
import org.jivesoftware.openfire.event.SessionEventDispatcher;
import org.jivesoftware.openfire.event.SessionEventListener;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.sasl.MechanismName;
import org.jivesoftware.openfire.net.UserAgentInfo;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.Session;
import org.jivesoftware.openfire.user.UserNotFoundException;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.StreamError;

import java.net.UnknownHostException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;

/**
 * XEP-0494 Client Access Management for one's own account: what has access to it, and ending that. What a session's
 * login said of its client is kept with the session (in memory) and, for a user agent, in anotherim_clients.
 */
public class AccessModule implements Module, SessionEventListener {
    private static final Logger Log = LoggerFactory.getLogger(AccessModule.class);
    /** Session data: the session's Clients.Agent, and the address it logged in from. */
    private static final String AGENT = "anotherim.access.agent";
    private static final String ADDRESS = "anotherim.access.address";
    private static final int MAX_TEXT = 128;

    private final PushRegistrations push;
    private final ClientStore store = new ClientStore();
    /** Whether the disco#info this thread is answering is an account's own session's, asking its own account. */
    private final ThreadLocal<Boolean> own = new ThreadLocal<>();
    /** Openfire asks a provider without saying for whom: OWN says it. */
    private final UserFeaturesProvider features =
        () -> (Boolean.TRUE.equals(own.get()) ? List.of(Clients.NAMESPACE) : List.<String>of()).iterator();
    private final PacketInterceptor asker = (packet, session, incoming, processed) -> {
        if (incoming && packet instanceof IQ iq) {
            if (!processed && session instanceof ClientSession && asksItself(iq)) {
                own.set(true);
            } else {
                own.remove();
            }
        }
    };
    private Worker worker;
    private AccessHandler handler;

    public AccessModule(PushRegistrations push) {
        this.push = push;
    }

    @Override
    public String name() {
        return "access";
    }

    @Override
    public void start() throws Exception {
        if (!Sql.available(Log, "The list of an account's clients (XEP-0494) is off.")) {
            return;
        }
        ClientStore.define();
        worker = new Worker("access", 1000);
        handler = new AccessHandler(store, push);
        XMPPServer.getInstance().getIQRouter().addHandler(handler);
        InterceptorManager.getInstance().addInterceptor(asker);
        XMPPServer.getInstance().getIQDiscoInfoHandler().addUserFeaturesProvider(features);
        SessionEventDispatcher.addListener(this);
    }

    @Override
    public void stop() {
        SessionEventDispatcher.removeListener(this);
        XMPPServer.getInstance().getIQDiscoInfoHandler().removeUserFeaturesProvider(features);
        InterceptorManager.getInstance().removeInterceptor(asker);
        if (handler != null) { // the start may have failed at the table
            XMPPServer.getInstance().getIQRouter().removeHandler(handler);
            handler.stopWorker();
            worker.stop();
        }
    }

    static boolean asksItself(IQ iq) {
        return iq.getType() == IQ.Type.get && iq.getChildElement() != null
            && "http://jabber.org/protocol/disco#info".equals(iq.getChildElement().getNamespaceURI())
            && iq.getFrom() != null && iq.getTo() != null && iq.getTo().getNode() != null
            && iq.getTo().asBareJID().equals(iq.getFrom().asBareJID());
    }

    /** What the login said, from Openfire's session data; none kept by us when the session is older than the module. */
    static Clients.Agent agent(Session session) {
        if (!(session instanceof LocalClientSession local)) {
            return new Clients.Agent(null, null, null, false);
        }
        if (local.getSessionData(AGENT) instanceof Clients.Agent agent) {
            return agent;
        }
        String mechanism = String.valueOf(local.getSessionData("SaslMechanism"));
        boolean password = mechanism.startsWith("SCRAM-") || mechanism.equals("PLAIN");
        return local.getSessionData("user-agent-info") instanceof UserAgentInfo ua
            ? new Clients.Agent(ua.getId(), text(ua.getSoftware()), text(ua.getDevice()), password)
            : new Clients.Agent(null, null, null, password);
    }

    static boolean byToken(ClientSession session) {
        return session instanceof LocalClientSession local && local.getSessionData("SaslMechanism") instanceof String mechanism
            && MechanismName.isFast(mechanism);
    }

    private static String text(String s) {
        return s == null || s.isBlank() ? null : s.length() <= MAX_TEXT ? s : s.substring(0, MAX_TEXT);
    }

    static List<Clients.SessionInfo> sessions(String username) {
        List<Clients.SessionInfo> infos = new ArrayList<>();
        for (ClientSession session : Sessions.of(username)) {
            infos.add(info(session));
        }
        return infos;
    }

    private static Clients.SessionInfo info(ClientSession session) {
        long detached = 0;
        if (session.isDetached()) {
            detached = session instanceof LocalClientSession local && local.getLastDetachedDate() != null
                ? local.getLastDetachedDate().getEpochSecond() : session.getLastActiveDate().getTime() / 1000;
        }
        String caps = null;
        Element c = session.getPresence() == null ? null
            : session.getPresence().getChildElement("c", "http://jabber.org/protocol/caps");
        if (c != null) {
            caps = text(c.attributeValue("node"));
        }
        return new Clients.SessionInfo(session.getStreamID().getID(), session.getAddress().getResource(), address(session),
            session.getCreationDate().getTime() / 1000, detached, session.isEncrypted() ? "c2s_tls" : "c2s", caps, agent(session));
    }

    /** Where it is connected from now; where it logged in from while it waits to be resumed. */
    private static String address(ClientSession session) {
        try {
            if (!session.isDetached()) {
                return session.getHostAddress();
            }
        } catch (UnknownHostException | RuntimeException e) {
            // its connection went meanwhile
        }
        return session instanceof LocalClientSession local && local.getSessionData(ADDRESS) instanceof String a ? a : null;
    }

    static void end(ClientSession session) {
        Sessions.end(session, StreamError.Condition.policy_violation, "Access revoked by the account's owner", Duration.ofMillis(100));
    }

    @Override
    public void sessionCreated(Session session) {
        if (!(session instanceof LocalClientSession local)) {
            return;
        }
        Clients.Agent agent = agent(local);
        local.setSessionData(AGENT, agent);
        String address = address(local);
        if (address != null) {
            local.setSessionData(ADDRESS, address);
        }
        if (agent.agent() != null) {
            String resource = local.getAddress().getResource();
            remember(local, username -> store.signedIn(username, agent, resource, ClientStore.now()));
        }
    }

    /** Not for the short session of a stream that resumed another: it never had a resource, nor AGENT. */
    @Override
    public void sessionDestroyed(Session session) {
        if (session instanceof LocalClientSession local && local.getSessionData(AGENT) instanceof Clients.Agent agent
                && agent.agent() != null) {
            remember(local, username -> store.seen(username, agent.agent(), ClientStore.now()));
        }
    }

    private interface Change {
        void of(String username) throws Exception;
    }

    private void remember(LocalClientSession session, Change change) {
        try {
            String username = session.getUsername();
            worker.submit(() -> change.of(username));
        } catch (UserNotFoundException e) {
            Log.debug("A session of no account", e);
        }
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
}
