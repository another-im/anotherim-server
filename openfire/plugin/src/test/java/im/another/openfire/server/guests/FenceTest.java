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

import im.another.openfire.server.Props;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.XMPPServerInfo;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.junit.jupiter.api.Test;
import org.mockito.MockedStatic;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.Presence;

import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

/** mod_guests_tests.erl's fence cases by name, and Openfire's own. */
class FenceTest {
    private static final String NODE = "0b6f8a2e-6d0c-4f1e-9a55-2f6f2f0c7a11";
    private static final JID GUEST = new JID(NODE + "@example.com/" + NODE);
    private static final Set<String> ROOMS = Set.of("conference.example.com", "mux.example.com");

    private static boolean allowed(Packet packet) {
        packet.setFrom(GUEST);
        return Fence.allowed(packet, GUEST, "example.com", ROOMS);
    }

    private static void passes(Packet packet) {
        assertTrue(allowed(packet), packet.toXML());
    }

    private static void refused(Packet packet) {
        assertFalse(allowed(packet), packet.toXML());
    }

    private static Message msg(String to, String... children) {
        return new Message(xml("<message type='groupchat'" + (to == null ? "" : " to='" + to + "'") + "><body>hi</body>"
            + String.join("", children) + "</message>"));
    }

    private static Presence pres(String type, String to) {
        return new Presence(xml("<presence" + (type == null ? "" : " type='" + type + "'")
            + (to == null ? "" : " to='" + to + "'") + "/>"));
    }

    private static IQ iq(String type, String to, String child) {
        return new IQ(xml("<iq id='1' type='" + type + "'" + (to == null ? "" : " to='" + to + "'") + ">" + child + "</iq>"));
    }

    private static IQ ns(String type, String to, String namespace) {
        return iq(type, to, "<query xmlns='" + namespace + "'/>");
    }

    private static Element xml(String xml) {
        try {
            return DocumentHelper.parseText(xml).getRootElement();
        } catch (Exception e) {
            throw new IllegalArgumentException(xml, e);
        }
    }

    @Test
    void theFenceLetsAGuestWriteToItselfTheDomainAndTheRooms() {
        passes(msg(NODE + "@example.com"));
        passes(msg(null));
        passes(ns("get", "example.com", "http://jabber.org/protocol/disco#info"));
        passes(ns("get", "example.com/res", "urn:xmpp:ping"));
        passes(msg("lobby@conference.example.com"));
        passes(msg("lobby@conference.example.com/ann"));
        passes(msg("hall@mux.example.com"));
        passes(pres(null, "lobby@conference.example.com/guest"));
        passes(pres("unavailable", "lobby@conference.example.com/guest"));
        passes(pres(null, null));
        passes(ns("set", null, "jabber:iq:roster"));
        passes(ns("get", "conference.example.com", "http://jabber.org/protocol/disco#items"));
        passes(ns("get", "lobby@conference.example.com", "urn:xmpp:mam:2"));
    }

    @Test
    void andRefusesEveryoneAndEverythingElse() {
        refused(msg("ann@example.com"));
        refused(msg("victim@example.org"));
        refused(msg("bob%example.org@matrix.example.com"));
        refused(ns("set", "telegram.example.com", "http://jabber.org/protocol/disco#info"));
        refused(ns("get", "upload.example.com", "urn:xmpp:http:upload:0"));
        refused(ns("get", "ann@example.com/phone", "jabber:iq:version"));
        refused(pres(null, "ann@example.com"));
        for (String type : new String[]{"subscribe", "subscribed", "unsubscribe", "unsubscribed", "probe"}) {
            refused(pres(type, "ann@example.com"));
            refused(pres(type, "lobby@conference.example.com"));
        }
        refused(iq("set", NODE + "@example.com", "<enable xmlns='urn:xmpp:push:0' jid='push.example.org' node='n'/>"));
        refused(ns("result", "ann@example.com", "jabber:iq:version"));
        refused(new Message(xml("<message type='error' to='ann@example.com'/>")));
    }

    @Test
    void noRoomRelaysAGuestsInviteOrDecline() {
        String user = "http://jabber.org/protocol/muc#user";
        refused(msg("lobby@conference.example.com", "<x xmlns='" + user + "'><decline to='victim@example.org'/></x>"));
        refused(msg("lobby@conference.example.com", "<x xmlns='" + user + "'><invite to='victim@example.org'/></x>"));
        refused(msg("lobby@conference.example.com", "<x xmlns='jabber:x:data'/>", "<x xmlns='" + user + "'><invite/></x>"));
        refused(msg("lobby@conference.example.com", "<invite xmlns='" + user + "'/>"));
        passes(msg("lobby@conference.example.com/ann", "<x xmlns='" + user + "'/>"));
        passes(msg("lobby@conference.example.com", "<active xmlns='http://jabber.org/protocol/chatstates'/>"));
    }

    @Test
    void theAccountsServicesOnTheDomainAreRefusedAGuest() {
        // to the domain, to nobody and to itself: Openfire has one handler for the three
        for (String to : new String[]{"example.com", null, NODE + "@example.com"}) {
            for (String namespace : new String[]{"urn:xmpp:extdisco:2", "jabber:iq:register", "urn:xmpp:cam:0",
                "http://jabber.org/protocol/commands", "urn:xmpp:push:0", "urn:example:unknown"}) {
                refused(ns("set", to, namespace));
                refused(ns("get", to, namespace));
            }
            for (String namespace : new String[]{"http://jabber.org/protocol/disco#info",
                "http://jabber.org/protocol/disco#items", "urn:xmpp:ping", "urn:xmpp:time", "jabber:iq:version",
                "jabber:iq:last", "vcard-temp"}) {
                passes(ns("get", to, namespace));
            }
            passes(ns("result", to, "urn:xmpp:ping"));
        }
        refused(ns("set", "example.com", "urn:xmpp:mam:2"));
        passes(ns("set", NODE + "@example.com", "urn:xmpp:mam:2"));
        refused(new IQ(xml("<iq id='1' type='get' to='example.com'/>")));
        refused(iq("get", "example.com", "<ping xmlns='urn:xmpp:ping'/><query xmlns='jabber:iq:register'/>"));
    }

    @Test
    void theAdministratorsGetNoGuestsMessageAndNoStanzaIsMulticast() {
        refused(msg("example.com"));
        String addresses = "<addresses xmlns='http://jabber.org/protocol/address'><address type='to' jid='a@example.org'/></addresses>";
        refused(msg("lobby@conference.example.com", addresses));
        refused(iq("get", "example.com", "<query xmlns='urn:xmpp:ping'>" + addresses + "</query>"));
        Presence presence = pres(null, "example.com");
        presence.getElement().add(xml(addresses));
        refused(presence);
    }

    /** What goes through the interceptor: only a guest's session is fenced, and what cannot be told is refused. */
    @Test
    void anAccountIsNotFencedAndAnErrorRefuses() throws Exception {
        XMPPServer server = mock(XMPPServer.class);
        XMPPServerInfo info = mock(XMPPServerInfo.class);
        when(server.getServerInfo()).thenReturn(info);
        when(info.getXMPPDomain()).thenReturn("example.com");
        LocalClientSession session = mock(LocalClientSession.class);
        when(session.getAddress()).thenReturn(GUEST);
        when(session.isAuthenticated()).thenReturn(true);
        Message message = msg("ann@example.com");
        message.setFrom(GUEST);
        Fence fence = new Fence();
        try (Props props = new Props().set("plugin.anotherim.guests.services", "[conference.example.com, MUX.example.com]");
             MockedStatic<XMPPServer> servers = mockStatic(XMPPServer.class)) {
            servers.when(XMPPServer::getInstance).thenReturn(server);
            assertEquals(ROOMS, Fence.services());
            fence.interceptPacket(message, session, true, false);
            when(session.isAnonymousUser()).thenReturn(true);
            PacketRejectedException e = assertThrows(PacketRejectedException.class,
                () -> fence.interceptPacket(message, session, true, false));
            assertEquals(PacketError.Condition.not_allowed, e.getRejectionError().getCondition());
            fence.interceptPacket(message, session, true, true);
            fence.interceptPacket(message, session, false, false);
            message.setType(Message.Type.error);
            assertNull(assertThrows(PacketRejectedException.class,
                () -> fence.interceptPacket(message, session, true, false)).getRejectionError());
            when(session.isAnonymousUser()).thenThrow(new IllegalStateException("a test's"));
            assertThrows(PacketRejectedException.class, () -> fence.interceptPacket(message, session, true, false));
        }
    }
}
