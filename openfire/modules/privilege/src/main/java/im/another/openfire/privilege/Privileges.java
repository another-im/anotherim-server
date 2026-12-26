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
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.ComponentSession;
import org.jivesoftware.openfire.session.Session;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.PacketError.Condition;
import org.xmpp.packet.Presence;

import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Sees every stanza and picks out those that claim a privilege. One is carried out only for a component that has a grant,
 * by the connection the stanza came in on; from anyone else it is refused.
 */
final class Privileges implements PacketInterceptor {

    private static final Logger Log = LoggerFactory.getLogger(Privileges.class);

    /** Never sent: it makes Openfire forget the id of a component's request that the plugin answers itself. */
    static final class Forget extends IQ {
        Forget(final String id) {
            super(Type.result, id);
        }
    }

    private final Server server;
    private final Grants grants;
    private final Requests requests;
    private final Messages messages;
    private final Presences presences;
    private final Set<String> warned = ConcurrentHashMap.newKeySet();

    Privileges(final Server server, final Grants grants, final Presences presences) {
        this.server = server;
        this.grants = grants;
        this.requests = new Requests(server);
        this.messages = new Messages(server);
        this.presences = presences;
    }

    Requests requests() {
        return requests;
    }

    @Override
    public void interceptPacket(final Packet packet, final Session session, final boolean incoming, final boolean processed)
            throws PacketRejectedException {
        if (processed) {
            return;
        }
        if (!incoming) {
            outgoing(packet, session);
        } else if (packet instanceof IQ iq) {
            iq(iq, session);
        } else if (packet instanceof Message message) {
            final Element wrapper = Stanzas.privilege(message, "privilege");
            if (wrapper != null) {
                final Component component = component(message, session);
                settle(message, session, component == null ? Condition.forbidden
                    : messages.privileged(message, wrapper, grants.of(component.domain())));
            }
        } else if (packet instanceof Presence presence) {
            presences.incoming(presence);
        }
    }

    private void iq(final IQ iq, final Session session) throws PacketRejectedException {
        if (iq.isResponse()) {
            if (requests.answered(iq) || session == null && RosterPushes.isAnswer(iq) && server.origin() != null) {
                throw new PacketRejectedException();
            }
            return;
        }
        final Element wrapper = Stanzas.privilege(iq, "privileged_iq");
        if (wrapper != null) {
            final Component component = component(iq, session);
            settle(iq, session, component == null ? Condition.forbidden
                : requests.privileged(iq, wrapper, component, grants.of(component.domain())));
        }
        if (session == null && requests.isRoster(iq)) {
            final Component component = component(iq, null);
            if (component != null && !grants.of(component.domain()).isNone()) {
                settle(iq, null, requests.roster(iq, component, grants.of(component.domain())));
            }
            // Openfire refuses the others itself
        }
    }

    /** The component a stanza is from: by its connection, and the stanza must say the same. */
    private Component component(final Packet packet, final Session session) {
        final Component origin = session == null ? server.origin() : null;
        final JID from = packet.getFrom();
        return origin != null && from != null && from.getNode() == null && origin.domain().equals(from.getDomain()) ? origin : null;
    }

    /** Ends a stanza's way here, with an answer to its sender where it was refused. */
    private void settle(final Packet packet, final Session session, final Condition refused) throws PacketRejectedException {
        final PacketRejectedException end = new PacketRejectedException();
        if (refused == null) {
            throw end;
        }
        if (session != null) {
            end.setRejectionError(new PacketError(refused)); // Openfire tells the client
            throw end;
        }
        final Packet answer = Stanzas.refusal(packet, refused);
        final Component origin = server.origin();
        if (origin != null) {
            Log.debug("A privileged stanza of {} is refused: {}", origin.domain(), refused);
            if (answer != null) {
                origin.send(answer);
            }
        } else if (answer instanceof IQ && packet.getFrom() != null) {
            server.route(answer);
        }
        throw end;
    }

    private void outgoing(final Packet packet, final Session session) throws PacketRejectedException {
        if (packet instanceof Forget) {
            throw new PacketRejectedException();
        }
        if (packet instanceof Message && !(packet instanceof Grants.Advertisement) && session instanceof ComponentSession
                && Stanzas.privilege(packet, "privilege") != null) {
            final String domain = session.getAddress().getDomain();
            if (!grants.of(domain).isNone() && warned.add(domain)) {
                Log.warn("Something else on this server grants {} privileges (XEP-0356) too. Leave it to one of them: "
                    + "delete {}{}, or switch the other off.", domain, Grants.PREFIX, domain);
            }
        }
    }
}
