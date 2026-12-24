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
package im.another.openfire.server.guests;

import im.another.openfire.server.common.Settings;
import im.another.openfire.server.tombstones.Tombstones;
import org.dom4j.Element;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.Session;
import org.jivesoftware.openfire.user.UserManager;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.Presence;

import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/**
 * Where an anonymous session may write: to itself, to the services of plugin.anotherim.guests.services and, a few requests
 * alone, to the domain; anything else is refused not-allowed, as mod_guests refuses it on ejabberd. Openfire hands a
 * request with no address, or to the sender's own bare JID, to the same handlers as one to the domain, so what a
 * guest may ask there is a list as well. A guest is known by its login, and by its name's shape when its session is
 * just gone.
 */
class Fence implements PacketInterceptor {
    private static final Logger Log = LoggerFactory.getLogger(Fence.class);
    static final String TEXT = "A guest may write only to this server's rooms";

    private static final Set<String> DOMAIN = Set.of(
        "http://jabber.org/protocol/disco#info", "http://jabber.org/protocol/disco#items", "urn:xmpp:ping",
        "urn:xmpp:time", "jabber:iq:version", "jabber:iq:last", "vcard-temp");
    private static final Set<String> SELF = Set.of(
        "jabber:iq:roster", "jabber:iq:private", "http://jabber.org/protocol/pubsub",
        "http://jabber.org/protocol/pubsub#owner", "urn:xmpp:mam:2", "urn:xmpp:blocking", "jabber:iq:privacy",
        "urn:xmpp:carbons:2", "urn:ietf:params:xml:ns:xmpp-bind", "urn:ietf:params:xml:ns:xmpp-session");
    /** The accounts' alone, wherever sent: push, TURN and the external services, commands but a room's own. */
    private static final Set<String> NEVER = Set.of("urn:xmpp:push:0", "urn:xmpp:extdisco:1", "urn:xmpp:extdisco:2");
    private static final String MUC_USER = "http://jabber.org/protocol/muc#user";
    private static final String COMMANDS = "http://jabber.org/protocol/commands";

    static Set<String> services() {
        Set<String> services = new HashSet<>();
        for (String s : Settings.text("guests.services").toLowerCase(Locale.ROOT).split("[^a-z0-9.-]+")) {
            if (!s.isEmpty()) {
                services.add(s);
            }
        }
        return services;
    }

    /** InterceptorManager lets a stanza through when an interceptor throws anything else: all of it is a refusal. */
    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed)
            throws PacketRejectedException {
        if (!incoming || processed) {
            return;
        }
        boolean allowed;
        try {
            JID guest = guest(packet, session);
            allowed = guest == null
                || allowed(packet, guest, XMPPServer.getInstance().getServerInfo().getXMPPDomain(), services());
        } catch (RuntimeException | LinkageError e) {
            Log.warn("A stanza was refused: whether a guest may send it could not be told", e);
            allowed = false;
        }
        if (!allowed) {
            PacketRejectedException refusal = new PacketRejectedException(TEXT);
            // an error is not answered with an error; IQRouter answers any rejected iq all the same
            if (!(packet instanceof Message m && m.getType() == Message.Type.error)) {
                refusal.setRejectionError(new PacketError(PacketError.Condition.not_allowed, PacketError.Type.cancel, TEXT, "en"));
            }
            throw refusal;
        }
    }

    /** The guest who sent PACKET, or null: someone else, or a stream before its login (the routers stop that). */
    private static JID guest(Packet packet, Session session) {
        if (session instanceof ClientSession client) {
            return client.isAuthenticated() && client.isAnonymousUser() ? client.getAddress() : null;
        }
        JID from = packet.getFrom();
        return session == null && from != null && Tombstones.guestShaped(from.getNode())
            && XMPPServer.getInstance().isLocal(from) && !UserManager.getInstance().isRegisteredUser(from, false) ? from : null;
    }

    static boolean allowed(Packet packet, JID guest, String domain, Set<String> services) {
        if (packet.getElement().element("addresses") != null) {
            return false; // XEP-0033 would send it on to anyone
        }
        JID to = packet.getTo();
        if (packet instanceof Presence presence) {
            Presence.Type type = presence.getType();
            return (type == null || type == Presence.Type.unavailable || type == Presence.Type.error)
                && (to == null || self(to, guest) || domain(to, domain) || service(to, services));
        }
        if (packet instanceof Message message) {
            // one to the domain itself Openfire hands to the administrators
            return (to == null || self(to, guest) || service(to, services)) && !relayed(message.getElement());
        }
        return packet instanceof IQ iq && allowed(iq, to, guest, domain, services);
    }

    private static boolean allowed(IQ iq, JID to, JID guest, String domain, Set<String> services) {
        boolean mine = to == null || self(to, guest);
        if (!mine && !domain(to, domain) && !service(to, services)) {
            return false;
        }
        if (iq.isResponse()) {
            return true;
        }
        List<Element> children = iq.getElement().elements();
        if (children.size() != 1 || children.get(0).element("addresses") != null) {
            return false;
        }
        Element child = children.get(0);
        String namespace = child.getNamespaceURI();
        if (NEVER.contains(namespace)) {
            return false;
        }
        if (service(to, services)) {
            return !COMMANDS.equals(namespace) || to.getNode() != null;
        }
        return DOMAIN.contains(namespace) || mine && SELF.contains(namespace);
    }

    /** A room relays a mediated invite or a decline to the JID it names, anyone's. */
    private static boolean relayed(Element message) {
        for (Element x : message.elements()) {
            if (MUC_USER.equals(x.getNamespaceURI())
                    && (!"x".equals(x.getName()) || x.element("invite") != null || x.element("decline") != null)) {
                return true;
            }
        }
        return false;
    }

    private static boolean self(JID to, JID guest) {
        return guest.getNode().equals(to.getNode()) && guest.getDomain().equals(to.getDomain());
    }

    private static boolean domain(JID to, String domain) {
        return to.getNode() == null && domain.equals(to.getDomain());
    }

    private static boolean service(JID to, Set<String> services) {
        return to != null && services.contains(to.getDomain());
    }
}
