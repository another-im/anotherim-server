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
import org.jivesoftware.openfire.session.ClientSession;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.PacketError;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class RequestsTest {

    private static final String BLOCKING = "<blocklist xmlns='urn:xmpp:blocking'/>";

    private static String outer(final String from, final String to, final String type, final String content) {
        return "<iq from='" + from + "' to='" + to + "' type='" + type + "' id='o1'><privileged_iq xmlns='urn:xmpp:privilege:2'>"
            + content + "</privileged_iq></iq>";
    }

    private static String inner(final String attributes, final String payload) {
        return "<iq xmlns='jabber:client' id='i1' " + attributes + ">" + payload + "</iq>";
    }

    private static final String GOOD = outer(Fakes.GATEWAY, "ann@example.org", "get", inner("type='get'", BLOCKING));

    @Test
    void aRequestRunsAsTheUserAndItsAnswerIsForwarded() {
        final Fakes s = new Fakes("iq get urn:xmpp:blocking");
        assertTrue(s.comes(s.gateway, GOOD));
        final IQ request = s.requests.get(0);
        assertEquals(new JID("ann@example.org"), request.getFrom());
        assertNotEquals("i1", request.getID());
        assertEquals("", request.getElement().getNamespaceURI());
        final Element answer = s.gateway.last();
        assertEquals("result o1 ann@example.org gw.example.org", answer.attributeValue("type") + " " + answer.attributeValue("id") + " "
            + answer.attributeValue("from") + " " + answer.attributeValue("to"));
        final Element forwarded = answer.element("privilege").elements().get(0);
        assertEquals("urn:xmpp:forward:0", forwarded.getNamespaceURI());
        final Element iq = forwarded.elements().get(0);
        assertEquals("jabber:client iq result i1 ann@example.org", iq.getNamespaceURI() + " " + iq.getName() + " " + iq.attributeValue("type")
            + " " + iq.attributeValue("id") + " " + iq.attributeValue("to"));
        assertEquals(0, s.other.sent.size());
    }

    @Test
    void anAnswerThatComesLaterIsTakenOnceAndFromTheAddressAskedAlone() {
        final Fakes s = new Fakes("iq both urn:xmpp:blocking");
        s.handler = request -> null;
        assertTrue(s.comes(s.gateway, outer(Fakes.GATEWAY, "ann@example.org", "set", inner("type='set' to='far.example'", BLOCKING))));
        assertTrue(s.gateway.sent.isEmpty());
        final String id = s.requests.get(0).getID();
        final String answer = "<iq id='" + id + "' type='%s' from='%s' to='%s'/>";
        assertFalse(s.comes(null, answer.formatted("result", "evil.example", "ann@example.org")));
        assertFalse(s.comes(s.other, answer.formatted("result", Fakes.OTHER, "ann@example.org")));
        assertFalse(s.comes(null, answer.formatted("result", "far.example", "bob@example.org")));
        assertFalse(s.comes(null, "<iq id='" + id + "' type='result' to='ann@example.org'/>"));
        assertFalse(s.comes(null, "<iq id='i1' type='result' from='far.example' to='ann@example.org'/>"));
        assertTrue(s.gateway.sent.isEmpty());
        assertTrue(s.comes(null, answer.formatted("error", "far.example", "ann@example.org")));
        assertEquals("error", s.gateway.last().element("privilege").elements().get(0).elements().get(0).attributeValue("type"));
        assertFalse(s.comes(null, answer.formatted("error", "far.example", "ann@example.org")));
        assertEquals(1, s.gateway.sent.size());
    }

    private static void refused(final Fakes s, final Component on, final String stanza, final String condition) {
        final int before = s.gateway.sent.size();
        assertTrue(s.comes(on, stanza), stanza);
        assertTrue(s.requests.isEmpty(), stanza);
        if (on == s.gateway) {
            assertEquals(before + 1, s.gateway.sent.size());
            assertEquals(condition, Fakes.error(s.gateway.last()), stanza);
            assertEquals("o1", s.gateway.last().attributeValue("id"));
        }
    }

    @Test
    void outsideTheGrantIsForbidden() {
        final Fakes s = new Fakes("roster both; message outgoing; iq get urn:xmpp:blocking");
        refused(s, s.gateway, outer(Fakes.GATEWAY, "ann@example.org", "set", inner("type='set'", "<block xmlns='urn:xmpp:blocking'/>")), "forbidden");
        refused(s, s.gateway, outer(Fakes.GATEWAY, "ann@example.org", "get", inner("type='get'", "<vCard xmlns='vcard-temp'/>")), "forbidden");
        refused(s, s.gateway, outer(Fakes.GATEWAY, "ann@example.org", "get", inner("type='get'", "<query xmlns='jabber:iq:roster'/>")), "forbidden");
        refused(new Fakes(null), null, GOOD, null);
    }

    @Test
    void onlyForAccountsOfThisServer() {
        final Fakes s = new Fakes("iq get urn:xmpp:blocking");
        for (final String to : new String[] {"nobody@example.org", "ann@far.example", "example.org", "ann@example.org/phone", Fakes.OTHER, "x@gw.example.org"}) {
            refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='get'", BLOCKING)), "forbidden");
        }
        refused(s, s.gateway, outer(Fakes.GATEWAY, "a b@example.org", "get", inner("type='get'", BLOCKING)), "jid-malformed");
    }

    @Test
    void theInnerRequestMustFit() {
        final Fakes s = new Fakes("iq both urn:xmpp:blocking");
        final String to = "ann@example.org";
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='set'", BLOCKING)), "forbidden");
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='get' from='bob@example.org'", BLOCKING)), "forbidden");
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='get' from='ann@example.org/x'", BLOCKING)), "forbidden");
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", "<iq type='get' id='i1'>" + BLOCKING + "</iq>"), "forbidden");
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", ""), "forbidden");
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='get'", BLOCKING) + inner("type='get'", BLOCKING)), "forbidden");
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='get'", "")), "bad-request");
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='get'", BLOCKING + "<vCard xmlns='vcard-temp'/>")), "bad-request");
        refused(s, s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='get'", BLOCKING).replace(" id='i1'", "")), "bad-request");
        assertTrue(s.comes(s.gateway, outer(Fakes.GATEWAY, to, "get", inner("type='get' from='ann@example.org'", BLOCKING))));
        assertEquals(1, s.requests.size());
    }

    @Test
    void nobodyElseIsHeard() {
        final Fakes s = new Fakes("iq get urn:xmpp:blocking");
        // another component, under its own name and under the gateway's
        refused(s, s.other, outer(Fakes.OTHER, "ann@example.org", "get", inner("type='get'", BLOCKING)), null);
        assertEquals("forbidden", Fakes.error(s.other.last()));
        refused(s, s.other, GOOD, null);
        assertEquals("forbidden", Fakes.error(s.other.last()));
        // the gateway under another's name
        refused(s, s.gateway, outer(Fakes.OTHER, "ann@example.org", "get", inner("type='get'", BLOCKING)), "forbidden");
        refused(s, s.gateway, outer("ann@example.org", "ann@example.org", "get", inner("type='get'", BLOCKING)), "forbidden");
        refused(s, s.gateway, outer("x@" + Fakes.GATEWAY, "ann@example.org", "get", inner("type='get'", BLOCKING)), "forbidden");
        s.gateway.sent.clear();
        // another server, one that says it is the gateway, a client
        refused(s, null, outer("far.example", "ann@example.org", "get", inner("type='get'", BLOCKING)), null);
        assertEquals("forbidden", Fakes.error(s.routed.get(0).getElement()));
        assertEquals("far.example", s.routed.get(0).getElement().attributeValue("to"));
        refused(s, null, GOOD, null);
        s.origin = null;
        assertTrue(s.comes(s.gateway, Fakes.session(ClientSession.class, "ann@example.org/x"), Fakes.stanza(GOOD)));
        assertTrue(s.requests.isEmpty());
        assertTrue(s.gateway.sent.isEmpty());
    }

    @Test
    void aFailureIsToldAndNothingStaysBehind() {
        final Fakes s = new Fakes("iq get urn:xmpp:blocking");
        s.handler = request -> {
            throw new IllegalStateException("x");
        };
        for (int i = 0; i <= Pending.MAX_PER_COMPONENT; i++) {
            assertTrue(s.comes(s.gateway, GOOD));
        }
        assertEquals("internal-server-error", Fakes.error(s.gateway.last()));
    }

    @Test
    void waitingRequestsAreLimitedAndExpire() {
        final Fakes s = new Fakes("iq get urn:xmpp:blocking");
        s.handler = request -> null;
        for (int i = 0; i < Pending.MAX_PER_COMPONENT; i++) {
            s.comes(s.gateway, GOOD);
        }
        assertTrue(s.gateway.sent.isEmpty());
        s.comes(s.gateway, GOOD);
        assertEquals("resource-constraint", Fakes.error(s.gateway.last()));
        s.gateway.sent.clear();
        s.privileges.requests().expire(System.currentTimeMillis());
        assertTrue(s.gateway.sent.isEmpty());
        s.privileges.requests().expire(System.currentTimeMillis() + Pending.TIMEOUT_MS + 1);
        assertEquals(Pending.MAX_PER_COMPONENT, s.gateway.sent.size());
        assertEquals("remote-server-timeout", Fakes.error(s.gateway.last()));
        s.gateway.sent.clear();
        s.comes(s.gateway, GOOD);
        assertTrue(s.gateway.sent.isEmpty());
    }

    // --- rosters

    private static String roster(final String from, final String to, final String type) {
        return "<iq from='" + from + "' to='" + to + "' type='" + type + "' id='r1'><query xmlns='jabber:iq:roster'>"
            + ("set".equals(type) ? "<item jid='friend@far.example' name='F'/>" : "") + "</query></iq>";
    }

    @Test
    void aRosterIsReadAndChangedForItsUser() {
        final Fakes s = new Fakes("roster both");
        assertTrue(s.comes(s.gateway, roster(Fakes.GATEWAY, "ann@example.org", "get")));
        final Element got = s.gateway.last();
        assertEquals("result r1 ann@example.org gw.example.org", got.attributeValue("type") + " " + got.attributeValue("id") + " "
            + got.attributeValue("from") + " " + got.attributeValue("to"));
        assertEquals("friend@far.example", got.element("query").element("item").attributeValue("jid"));
        assertTrue(s.comes(s.gateway, roster(Fakes.GATEWAY, "ann@example.org", "set")));
        assertEquals(new JID("ann@example.org"), s.rosterSets.get(0).getFrom());
        assertNull(s.rosterSets.get(0).getTo());
        assertEquals(1, s.rosterSets.get(0).getItems().size());
        assertEquals("result", s.gateway.last().attributeValue("type"));
        assertEquals(Fakes.GATEWAY, s.gateway.last().attributeValue("to"));
    }

    @Test
    void aRosterRequestOutsideTheGrantIsForbidden() {
        for (final String[] c : new String[][] {{"roster get", "set"}, {"roster set", "get"}, {"message outgoing", "get"}, {"message outgoing", "set"}}) {
            final Fakes s = new Fakes(c[0]);
            assertTrue(s.comes(s.gateway, roster(Fakes.GATEWAY, "ann@example.org", c[1])));
            assertEquals("forbidden", Fakes.error(s.gateway.last()));
            assertTrue(s.rosterSets.isEmpty());
        }
    }

    @Test
    void thereIsNoRosterOfNobody() {
        final Fakes s = new Fakes("roster both");
        assertTrue(s.comes(s.gateway, roster(Fakes.GATEWAY, "nobody@example.org", "set")));
        assertEquals("forbidden", Fakes.error(s.gateway.last()));
        assertTrue(s.rosterSets.isEmpty());
    }

    @Test
    void openfireAnswersTheOthersRosterRequests() {
        final Fakes s = new Fakes("roster both");
        assertFalse(s.comes(s.other, roster(Fakes.OTHER, "ann@example.org", "set")));
        assertFalse(s.comes(s.other, roster(Fakes.GATEWAY, "ann@example.org", "set")));
        assertFalse(s.comes(s.gateway, roster("ann@example.org", "ann@example.org", "set")));
        assertFalse(s.comes(null, roster(Fakes.GATEWAY, "ann@example.org", "set")));
        assertFalse(s.comes(s.gateway, roster(Fakes.GATEWAY, "ann@far.example", "set")));
        assertFalse(s.comes(s.gateway, roster(Fakes.GATEWAY, "ann@example.org/phone", "set")));
        assertFalse(s.comes(null, Fakes.session(ClientSession.class, "ann@example.org/x"), Fakes.stanza(roster("ann@example.org/x", "ann@example.org", "get"))));
        assertTrue(s.rosterSets.isEmpty());
        assertTrue(s.gateway.sent.isEmpty());
    }

    @Test
    void ordinaryRequestsPass() {
        final Fakes s = new Fakes("iq get urn:xmpp:blocking");
        assertFalse(s.comes(s.gateway, "<iq from='gw.example.org' to='ann@example.org' type='get' id='1'>" + BLOCKING + "</iq>"));
        assertFalse(s.comes(null, "<iq from='far.example' to='ann@example.org' type='result' id='1'/>"));
    }

    @Test
    void anErrorKeepsItsCondition() {
        final Fakes s = new Fakes("iq get urn:xmpp:blocking");
        s.handler = request -> {
            final IQ answer = IQ.createResultIQ(request);
            answer.setError(PacketError.Condition.not_authorized);
            return answer;
        };
        s.comes(s.gateway, GOOD);
        assertEquals("result", s.gateway.last().attributeValue("type"));
        final Element iq = s.gateway.last().element("privilege").elements().get(0).elements().get(0);
        assertEquals("not-authorized", Fakes.error(iq));
        assertEquals("jabber:client", iq.element("error").getNamespaceURI());
    }
}
