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

import im.another.openfire.server.common.Sessions;
import im.another.openfire.server.common.Worker;
import org.dom4j.Element;
import org.jivesoftware.openfire.IQHandlerInfo;
import org.jivesoftware.openfire.SessionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.handler.IQHandler;
import org.jivesoftware.openfire.session.ClientSession;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.PacketError;

import java.time.Duration;
import java.util.List;

/**
 * XEP-0494's list and revoke (urn:xmpp:cam:0), answered to the account's own sessions alone. A revoke deletes the
 * client's FAST tokens, push registrations and what is remembered of it, answers, and ends its sessions for good. A
 * client that signed in with the password can do so again: only a password change keeps it out, which the XEP answers
 * password-reset-required for; as on ejabberd the sessions are ended all the same.
 */
class AccessHandler extends IQHandler {
    private static final Logger Log = LoggerFactory.getLogger(AccessHandler.class);

    private final IQHandlerInfo info = new IQHandlerInfo("list", Clients.NAMESPACE);
    private final ClientStore store;
    private final PushRegistrations push;
    /** The requests, one at a time off Openfire's threads: each reads the database. */
    private final Worker worker = new Worker("access-requests", 64);

    AccessHandler(ClientStore store, PushRegistrations push) {
        super("XEP-0494 Client Access Management");
        this.store = store;
        this.push = push;
    }

    void stopWorker() {
        worker.stop();
    }

    @Override
    public IQHandlerInfo getInfo() {
        return info;
    }

    /** Whether FROM asks for its own account: with no address or its own bare JID. */
    static boolean owner(JID from, JID to, String domain) {
        return from != null && from.getNode() != null && domain.equals(from.getDomain())
            && (to == null || to.equals(from.asBareJID()));
    }

    @Override
    public IQ handleIQ(IQ packet) {
        if (packet.isResponse()) {
            return null;
        }
        String domain = XMPPServer.getInstance().getServerInfo().getXMPPDomain();
        ClientSession asking = SessionManager.getInstance().getSession(packet.getFrom());
        if (!owner(packet.getFrom(), packet.getTo(), domain) || asking == null || !asking.isAuthenticated()
                || asking.isAnonymousUser()) {
            return error(packet, PacketError.Condition.forbidden, "Only the account's owner manages its clients");
        }
        IQ copy = packet.createCopy(); // Openfire's is not kept
        return worker.submit(() -> {
            IQ reply = answer(copy, asking, domain);
            if (reply != null) {
                asking.process(reply);
            }
        }) ? null : error(packet, PacketError.Condition.resource_constraint, null);
    }

    private IQ answer(IQ packet, ClientSession asking, String domain) {
        String username = packet.getFrom().getNode();
        Element child = packet.getChildElement();
        try {
            if (packet.getType() == IQ.Type.get && "list".equals(child.getName())) {
                IQ reply = IQ.createResultIQ(packet);
                reply.setChildElement(Clients.render(clients(username, domain)));
                return reply;
            }
            if (packet.getType() == IQ.Type.set && "revoke".equals(child.getName())) {
                String id = child.attributeValue("id");
                return id == null || id.isEmpty()
                    ? error(packet, PacketError.Condition.bad_request, "The revoke names no client")
                    : revoke(packet, asking, username, domain, id);
            }
            return error(packet, PacketError.Condition.bad_request, "Unknown request");
        } catch (Exception e) {
            Log.error("The clients of {} could not be listed or revoked", username, e);
            return error(packet, PacketError.Condition.internal_server_error, null);
        }
    }

    private List<Clients.Client> clients(String username, String domain) throws Exception {
        return Clients.build(username, domain, AccessModule.sessions(username), store.of(username), store.tokens(username),
            push.of(username), ClientStore.now());
    }

    private IQ revoke(IQ packet, ClientSession asking, String username, String domain, String id) throws Exception {
        Clients.Client client = clients(username, domain).stream().filter(c -> c.id.equals(id)).findFirst().orElse(null);
        if (client == null) {
            return error(packet, PacketError.Condition.item_not_found, "No such client");
        }
        if (client.agent != null) {
            store.deleteTokens(username, client.agent);
        }
        for (var registration : client.push) {
            push.delete(username, registration.id());
        }
        if (client.agent != null) {
            store.forget(username, client.agent);
        }
        Log.info("{} revoked the client {} ({} sessions, {} push registrations)", username, id, client.sessions.size(),
            client.push.size());
        asking.process(IQ.createResultIQ(packet)); // first: the asking session may be one of them
        for (ClientSession session : Sessions.of(username)) {
            if (client.sessions.stream().anyMatch(s -> s.streamId().equals(session.getStreamID().getID()))) {
                AccessModule.end(session);
            }
        }
        if (client.agent != null) {
            // a login by one of the tokens that was under way: its session, and the token it was given
            Sessions.later(Duration.ofSeconds(3), () -> sweep(username, client.agent));
        }
        return null;
    }

    private void sweep(String username, String agent) {
        boolean found = false;
        for (ClientSession session : Sessions.of(username)) {
            if (agent.equals(AccessModule.agent(session).agent()) && AccessModule.byToken(session)) {
                found = true;
                AccessModule.end(session);
            }
        }
        if (found) {
            try {
                store.deleteTokens(username, agent);
            } catch (Exception e) {
                Log.error("The tokens of a revoked client of {} could not be deleted", username, e);
            }
        }
    }

    private static IQ error(IQ packet, PacketError.Condition condition, String text) {
        IQ reply = IQ.createResultIQ(packet);
        reply.setError(text == null ? new PacketError(condition)
            : new PacketError(condition, condition.getDefaultType(), text, "en"));
        return reply;
    }
}
