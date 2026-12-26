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

import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.ComponentSession;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class MessagesTest {

    private static String wrap(final String from, final String to, final String content) {
        return "<message from='" + from + "' to='" + to + "' id='o1'><privilege xmlns='urn:xmpp:privilege:2'>" + content + "</privilege></message>";
    }

    private static String forwarded(final String attributes) {
        return "<forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' type='chat' " + attributes
            + "><body>hi</body><x xmlns='urn:x:y'><body xmlns='jabber:client'/></x></message></forwarded>";
    }

    private static final String INNER = forwarded("from='ann@example.org' to='friend@far.example'");

    @Test
    void aMessageGoesAsTheUsersWithCopiesToTheirClients() {
        for (final String to : new String[] {"example.org", "ann@example.org"}) {
            final Fakes s = new Fakes("message outgoing");
            assertTrue(s.comes(s.gateway, wrap(Fakes.GATEWAY, to, INNER)));
            final Message sent = (Message) s.routed.get(0);
            assertEquals(new JID("ann@example.org"), sent.getFrom());
            assertEquals("hi", sent.getBody());
            assertEquals("", sent.getElement().getNamespaceURI());
            assertEquals("", sent.getElement().element("body").getNamespaceURI());
            assertEquals("jabber:client", sent.getElement().element("x").elements().get(0).getNamespaceURI());
            assertEquals(1, s.carbons.size());
            assertTrue(s.gateway.sent.isEmpty());
        }
    }

    @Test
    void aNoteToSelfNeedsNoCopies() {
        final Fakes s = new Fakes("message outgoing");
        s.comes(s.gateway, wrap(Fakes.GATEWAY, "example.org", forwarded("from='ann@example.org'")));
        assertEquals(new JID("ann@example.org"), s.routed.get(0).getTo());
        assertTrue(s.carbons.isEmpty());
    }

    private static void refused(final Fakes s, final String stanza, final String condition) {
        assertTrue(s.comes(s.gateway, stanza), stanza);
        assertTrue(s.routed.isEmpty(), stanza);
        assertTrue(s.carbons.isEmpty(), stanza);
        assertEquals(condition, Fakes.error(s.gateway.last()), stanza);
    }

    @Test
    void withoutThePermissionItIsForbidden() {
        refused(new Fakes("roster both; iq both urn:xmpp:blocking; presence roster"), wrap(Fakes.GATEWAY, "example.org", INNER), "forbidden");
    }

    @Test
    void onlyAnAccountsBareAddressMaySend() {
        final Fakes s = new Fakes("message outgoing");
        for (final String from : new String[] {"ann@example.org/phone", "nobody@example.org", "ann@far.example", "example.org", Fakes.OTHER, "x@gw.example.org"}) {
            refused(s, wrap(Fakes.GATEWAY, "example.org", forwarded("from='" + from + "' to='friend@far.example'")), "forbidden");
        }
        refused(s, wrap(Fakes.GATEWAY, "example.org", forwarded("to='friend@far.example'")), "forbidden");
        refused(s, wrap(Fakes.GATEWAY, "bob@example.org", INNER), "forbidden");
        refused(s, wrap(Fakes.GATEWAY, "far.example", INNER), "forbidden");
        refused(s, wrap(Fakes.GATEWAY, "example.org", forwarded("from='@@' to='friend@far.example'")), "jid-malformed");
    }

    @Test
    void theWrapperMustBeOne() {
        final Fakes s = new Fakes("message outgoing");
        refused(s, wrap(Fakes.GATEWAY, "example.org", ""), "bad-request");
        refused(s, wrap(Fakes.GATEWAY, "example.org", "<perm access='message' type='outgoing'/>"), "bad-request");
        refused(s, wrap(Fakes.GATEWAY, "example.org", INNER + INNER), "bad-request");
        refused(s, wrap(Fakes.GATEWAY, "example.org", INNER.replace(" xmlns='jabber:client' type", " type")), "bad-request");
        final String nested = "<forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' from='ann@example.org' to='gw.example.org'>"
            + "<privilege xmlns='urn:xmpp:privilege:2'/></message></forwarded>";
        refused(s, wrap(Fakes.GATEWAY, "example.org", nested), "forbidden");
    }

    @Test
    void noNotificationIsMadeUp() {
        final String event = "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:omemo:2:devices'/></event>";
        final String carbon = "<sent xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client'>%s</message></forwarded></sent>";
        final String prefixed = "<p:event xmlns:p='http://jabber.org/protocol/pubsub#event'><p:items node='x'/></p:event>";
        final String nodes = "message outgoing; iq both http://jabber.org/protocol/pubsub node urn:xmpp:bookmarks:1";
        for (final String grant : new String[] {"message outgoing", nodes, "message outgoing; iq get http://jabber.org/protocol/pubsub"}) {
            for (final String content : new String[] {event, carbon.formatted(event), prefixed}) {
                refused(new Fakes(grant), wrap(Fakes.GATEWAY, "example.org", INNER.replace("<body>hi</body>", "<body>hi</body>" + content)), "forbidden");
            }
        }
        for (final String content : new String[] {carbon.formatted("<body>hi</body>"), "<event xmlns='urn:x'/>",
            "<displayed xmlns='urn:xmpp:chat-markers:0' id='1'/>", "<x xmlns='jabber:x:conference' jid='r@rooms.example'/>"}) {
            final Fakes s = new Fakes(nodes);
            s.comes(s.gateway, wrap(Fakes.GATEWAY, "example.org", INNER.replace("<body>hi</body>", content)));
            assertEquals(1, s.routed.size(), content);
        }
        final Fakes s = new Fakes("message outgoing; iq both http://jabber.org/protocol/pubsub");
        s.comes(s.gateway, wrap(Fakes.GATEWAY, "example.org", INNER.replace("<body>hi</body>", event)));
        assertEquals(1, s.routed.size());
    }

    @Test
    void whomTheUserBlocksTheyDoNotWriteTo() {
        final Fakes s = new Fakes("message outgoing");
        s.blocked.add("friend@far.example");
        refused(s, wrap(Fakes.GATEWAY, "example.org", INNER), "not-acceptable");
    }

    @Test
    void nobodyElseIsHeard() {
        final Fakes s = new Fakes("message outgoing");
        assertTrue(s.comes(s.other, wrap(Fakes.OTHER, "example.org", INNER)));
        assertEquals("forbidden", Fakes.error(s.other.last()));
        assertTrue(s.comes(s.other, wrap(Fakes.GATEWAY, "example.org", INNER)));
        assertEquals(2, s.other.sent.size());
        assertTrue(s.comes(null, wrap(Fakes.GATEWAY, "example.org", INNER)));
        assertTrue(s.comes(null, wrap("far.example", "ann@example.org", INNER)));
        assertTrue(s.comes(null, Fakes.session(ClientSession.class, "ann@example.org/x"), Fakes.stanza(wrap("ann@example.org/x", "example.org", INNER))));
        assertTrue(s.routed.isEmpty());
        assertTrue(s.gateway.sent.isEmpty());
        // an error is not answered
        assertTrue(s.comes(s.other, wrap(Fakes.OTHER, "example.org", INNER).replaceFirst("id='o1'", "type='error'")));
        assertEquals(2, s.other.sent.size());
    }

    @Test
    void ordinaryMessagesPassAndSoDoAdvertisements() {
        final Fakes s = new Fakes("message outgoing");
        assertFalse(s.comes(s.other, "<message from='other.example.org' to='ann@example.org'><body>hi</body></message>"));
        final ComponentSession session = Fakes.session(ComponentSession.class, Fakes.GATEWAY);
        assertDoesNotThrow(() -> s.privileges.interceptPacket(Fakes.stanza(wrap("example.org", Fakes.GATEWAY, "")), session, false, false));
    }
}
