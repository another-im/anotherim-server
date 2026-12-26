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

import org.dom4j.Element;
import org.jivesoftware.openfire.Connection;
import org.jivesoftware.openfire.SessionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.auth.UnauthorizedException;
import org.jivesoftware.openfire.carbons.Sent;
import org.jivesoftware.openfire.component.ExternalComponentConfiguration;
import org.jivesoftware.openfire.component.ExternalComponentManager;
import org.jivesoftware.openfire.forward.Forwarded;
import org.jivesoftware.openfire.handler.IQHandler;
import org.jivesoftware.openfire.privacy.PrivacyList;
import org.jivesoftware.openfire.privacy.PrivacyListManager;
import org.jivesoftware.openfire.roster.RosterItem;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.ComponentSession;
import org.jivesoftware.openfire.session.LocalComponentSession;
import org.jivesoftware.openfire.user.UserManager;
import org.jivesoftware.openfire.user.UserNotFoundException;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.Presence;
import org.xmpp.packet.Roster;

import java.util.ArrayList;
import java.util.List;
import java.util.function.Supplier;

/** Openfire itself. */
final class OpenfireServer implements Server {

    private static final String NS_BLOCKING = "urn:xmpp:blocking";

    private final XMPPServer server = XMPPServer.getInstance();
    private final String domain = server.getServerInfo().getXMPPDomain();

    private record Connected(LocalComponentSession session) implements Component {
        @Override
        public String domain() {
            return session.getAddress().getDomain();
        }

        @Override
        public void send(final Packet packet) {
            if (packet instanceof IQ iq && iq.isResponse()) {
                // Openfire keeps the id of a component's request until its answer passes here, to find the connection it
                // came from. By that id alone, which another component may have used since: so it is taken out, and the
                // answer goes straight to the connection that asked.
                session.getExternalComponent().processPacket(new Privileges.Forget(iq.getID()));
            }
            session.process(packet);
        }
    }

    @Override
    public String domain() {
        return domain;
    }

    @Override
    public boolean isAccount(final JID jid) {
        return jid != null && jid.getNode() != null && domain.equals(jid.getDomain())
            && UserManager.getInstance().isRegisteredUser(jid, false);
    }

    @Override
    public Component origin() {
        final Connection connection = Origin.current();
        if (connection == null) {
            return null;
        }
        for (final LocalComponentSession session : sessions()) {
            if (session.getConnection() == connection) {
                return new Connected(session);
            }
        }
        return null;
    }

    @Override
    public List<Component> connected(final String component) {
        final List<Component> result = new ArrayList<>();
        for (final LocalComponentSession session : sessions()) {
            if (component.equals(session.getAddress().getDomain())) {
                result.add(new Connected(session));
            }
        }
        return result;
    }

    /** The external components connected to this server, once they have shown their secret. */
    private static List<LocalComponentSession> sessions() {
        final List<LocalComponentSession> result = new ArrayList<>();
        for (final ComponentSession session : SessionManager.getInstance().getComponentSessions()) {
            if (session instanceof LocalComponentSession local && local.isAuthenticated()) {
                result.add(local);
            }
        }
        return result;
    }

    @Override
    public boolean hasOwnSecret(final String component) {
        final String subdomain = component.substring(0, component.length() - domain.length() - 1);
        final List<ExternalComponentConfiguration> all = new ArrayList<>(ExternalComponentManager.getAllowedComponents());
        String secret = null;
        for (final ExternalComponentConfiguration one : all) {
            if (!one.isWildcard() && subdomain.equals(one.getSubdomain())) {
                secret = one.getSecret();
            }
        }
        if (secret == null || secret.isEmpty() || secret.equals(ExternalComponentManager.getDefaultSecret())) {
            return false;
        }
        for (final ExternalComponentConfiguration one : all) {
            if (secret.equals(one.getSecret()) && (one.isWildcard() || !subdomain.equals(one.getSubdomain()))) {
                return false;
            }
        }
        return true;
    }

    @Override
    public void route(final Packet packet) {
        Origin.without(() -> {
            server.getPacketRouter().route(packet);
            return null;
        });
    }

    /**
     * What Openfire's router does with a client's request, but for the answer: Openfire's own handlers send theirs to a
     * client's full address, and a user without a client has none. So their answer is taken here.
     */
    @Override
    public IQ request(final IQ request) {
        final JID user = request.getFrom();
        final JID to = request.getTo();
        final boolean own = to == null || to.equals(user);
        if (!own && (!domain.equals(to.getDomain()) || to.getResource() != null)) {
            route(request);
            return null;
        }
        if (!own && to.getNode() != null && blocks(to, request)) {
            return error(request, PacketError.Condition.service_unavailable);
        }
        final Element payload = request.getChildElement();
        if (own && request.getType() == IQ.Type.get && NS_BLOCKING.equals(payload.getNamespaceURI()) && "blocklist".equals(payload.getName())) {
            return blocklist(request, user);
        }
        for (final IQHandler handler : server.getIQHandlers()) {
            if (handler.getInfo() != null && payload.getNamespaceURI().equalsIgnoreCase(handler.getInfo().getNamespace())) {
                return Origin.without(() -> handle(handler, request));
            }
        }
        return error(request, PacketError.Condition.service_unavailable);
    }

    private static IQ handle(final IQHandler handler, final IQ request) {
        if (handler.performNoSuchUserCheck()) {
            final IQ nobody = handler.processNoSuchUserCheck(request).orElse(null);
            if (nobody != null) {
                return nobody;
            }
        }
        try {
            return handler.handleIQ(request);
        } catch (final UnauthorizedException e) {
            return error(request, PacketError.Condition.not_authorized);
        }
    }

    /** Openfire's handler answers this one only to a client that is connected. */
    private static IQ blocklist(final IQ request, final JID user) {
        final IQ answer = IQ.createResultIQ(request);
        final Element blocklist = answer.setChildElement("blocklist", NS_BLOCKING);
        final PrivacyList list = PrivacyListManager.getInstance().getDefaultPrivacyList(user.getNode());
        if (list != null) {
            for (final JID blocked : list.getBlockedJIDs()) {
                blocklist.addElement("item").addAttribute("jid", blocked.toString());
            }
        }
        return answer;
    }

    private static IQ error(final IQ request, final PacketError.Condition condition) {
        final IQ answer = IQ.createResultIQ(request);
        answer.setError(condition);
        return answer;
    }

    @Override
    public IQ setRoster(final Roster request) {
        for (final IQHandler handler : server.getIQHandlers()) {
            if (handler.getInfo() != null && Stanzas.NS_ROSTER.equals(handler.getInfo().getNamespace())) {
                return Origin.without(() -> handle(handler, request));
            }
        }
        return null;
    }

    @Override
    public Roster roster(final JID account) throws UserNotFoundException {
        return server.getRosterManager().getRoster(account.getNode()).getReset();
    }

    @Override
    public void carbons(final Message message) {
        if (!Forwarded.isEligibleForCarbonsDelivery(message)) {
            return;
        }
        final JID user = message.getFrom().asBareJID();
        for (final JID route : server.getRoutingTable().getRoutes(user, null)) {
            final ClientSession client = SessionManager.getInstance().getSession(route);
            if (client != null && client.isMessageCarbonsEnabled()) {
                final Message carbon = new Message();
                carbon.setType(message.getType());
                carbon.setFrom(user);
                carbon.setTo(route);
                carbon.addExtension(new Sent(new Forwarded(message)));
                client.process(carbon);
            }
        }
    }

    @Override
    public boolean blocks(final JID account, final Packet packet) {
        final PrivacyList list = PrivacyListManager.getInstance().getDefaultPrivacyList(account.getNode());
        return list != null && list.shouldBlockPacket(packet);
    }

    @Override
    public boolean seesPresence(final JID account, final JID contact) {
        try {
            final RosterItem.SubType subscription = server.getRosterManager().getRoster(account.getNode()).getRosterItem(contact).getSubStatus();
            return subscription == RosterItem.SUB_TO || subscription == RosterItem.SUB_BOTH;
        } catch (final UserNotFoundException e) {
            return false;
        }
    }

    @Override
    public List<Supplier<Presence>> presences() {
        final List<Supplier<Presence>> result = new ArrayList<>();
        for (final ClientSession session : SessionManager.getInstance().getSessions()) {
            if (isAccount(session.getAddress())) {
                result.add(() -> {
                    final Presence presence = session.getPresence();
                    if (presence == null) {
                        return null;
                    }
                    final Presence copy = presence.createCopy();
                    copy.setFrom(session.getAddress());
                    return copy;
                });
            }
        }
        return result;
    }
}
