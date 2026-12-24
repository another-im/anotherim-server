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

import org.dom4j.Element;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;

import java.util.List;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;

/** What tests/client-access.sh lists, and mod_client_access's kinds of client. */
class ClientsTest {
    private static final long NOW = 1_800_000_000L;

    private static Clients.SessionInfo session(String stream, String agent, String device, long detached, boolean password) {
        return new Clients.SessionInfo(stream, "r-" + stream, "203.0.113.9", NOW - 500, detached, "c2s_tls", null,
            new Clients.Agent(agent, agent == null ? null : "app", device, password));
    }

    private static List<Clients.Client> clients() {
        return Clients.build("ann", "example.com",
            List.of(session("1", "phone-id", "phone", NOW - 100, true), session("2", "laptop-id", "laptop", 0, true),
                session("3", "laptop-id", "laptop", 0, false), session("4", null, null, 0, true)),
            List.of(new Clients.Remembered("laptop-id", "old", "old", "r-2", true, NOW - 9000, NOW - 600),
                new Clients.Remembered("tablet-id", "app", "tablet", "r-tablet", true, NOW - 8000, NOW - 700),
                new Clients.Remembered("desk-id", "app", "desk", null, false, NOW - 8000, NOW - 700)),
            Set.of("phone-id", "tablet-id", "unseen-id"),
            List.of(new PushRegistrations.Registration("1", "push.example.org", "r-2", 5),
                new PushRegistrations.Registration("2", "push.example.org", "r-tablet", 5),
                new PushRegistrations.Registration("3", "push.example.org", "gone", 5)), NOW);
    }

    private static Element client(Element list, String device) {
        return list.elements("client").stream()
            .filter(c -> c.element("user-agent") != null && device.equals(c.element("user-agent").elementText("device")))
            .findFirst().orElseThrow();
    }

    private static boolean announced(IQ.Type type, String from, String to, String namespace) {
        IQ iq = new IQ(type);
        iq.setFrom(from);
        if (to != null) {
            iq.setTo(to);
        }
        iq.setChildElement("query", namespace);
        return AccessModule.asksItself(iq);
    }

    @Test
    void announcedToTheAccountItselfAlone() {
        String info = "http://jabber.org/protocol/disco#info";
        assertTrue(announced(IQ.Type.get, "ann@example.com/phone", "ann@example.com", info));
        assertFalse(announced(IQ.Type.get, "bob@example.com/phone", "ann@example.com", info));
        assertFalse(announced(IQ.Type.get, "ann@example.org/phone", "ann@example.com", info));
        assertFalse(announced(IQ.Type.get, "example.com", "example.com", info));
        assertFalse(announced(IQ.Type.get, "ann@example.com/phone", null, info));
        assertFalse(announced(IQ.Type.get, "ann@example.com/phone", "ann@example.com", "urn:xmpp:ping"));
        assertFalse(announced(IQ.Type.result, "ann@example.com/phone", "ann@example.com", info));
    }

    @Test
    void sessionsTokensAndPushOfOneAgentAreOneClient() {
        List<Clients.Client> clients = clients();
        assertEquals(7, clients.size());
        assertEquals("cc" + "sccc" + "p", clients.stream().map(c -> c.id.substring(0, 1)).reduce("", String::concat));
        assertEquals(clients.size(), clients.stream().map(c -> c.id).distinct().count());
        assertEquals(clients.get(0).id, clients().get(0).id, "the same at each list");
        assertNotEquals(Clients.agentId("ann", "example.com", "x"), Clients.agentId("bob", "example.com", "x"));
    }

    @Test
    void theListAsTheReferenceWritesIt() {
        Element list = Clients.render(clients());
        assertEquals("urn:xmpp:cam:0", list.getNamespaceURI());
        Element phone = client(list, "phone");
        assertEquals("session", phone.attributeValue("type"));
        assertEquals("true", phone.attributeValue("connected"));
        assertNotNull(phone.element("auth").element("fast"));
        assertNotNull(phone.element("auth").element("password"));
        Element session = phone.elements().stream().filter(e -> "session".equals(e.getName())).findFirst().orElseThrow();
        assertEquals("https://ns.another.im/client-access/0", session.getNamespaceURI());
        assertEquals("hibernated", session.attributeValue("state"));
        assertEquals("203.0.113.9", session.attributeValue("ip"));
        assertEquals(java.time.Instant.ofEpochSecond(NOW - 100).toString(), phone.elementText("last-seen"));

        Element laptop = client(list, "laptop");
        assertEquals(2, laptop.elements().stream().filter(e -> "session".equals(e.getName())).count());
        assertEquals(1, laptop.elements().stream().filter(e -> "push".equals(e.getName())).count());
        assertEquals(java.time.Instant.ofEpochSecond(NOW - 9000).toString(), laptop.elementText("first-seen"));
        assertEquals(java.time.Instant.ofEpochSecond(NOW).toString(), laptop.elementText("last-seen"));

        Element tablet = client(list, "tablet");
        assertEquals(1, tablet.elements().stream().filter(e -> "push".equals(e.getName())).count(), "by its last resource");
        assertEquals("access", tablet.attributeValue("type"));
        assertEquals("false", tablet.attributeValue("connected"));
        assertEquals("unrestricted", tablet.element("permission").attributeValue("status"));

        Element stray = list.elements("client").get(6);
        assertEquals("restricted", stray.element("permission").attributeValue("status"));
        assertTrue(stray.element("auth").elements().isEmpty());
    }

    @Test
    void onlyTheAccountsOwnerAsks() {
        JID ann = new JID("ann@example.com/phone");
        assertTrue(AccessHandler.owner(ann, null, "example.com"));
        assertTrue(AccessHandler.owner(ann, new JID("ann@example.com"), "example.com"));
        assertFalse(AccessHandler.owner(ann, new JID("bob@example.com"), "example.com"));
        assertFalse(AccessHandler.owner(ann, new JID("example.com"), "example.com"));
        assertFalse(AccessHandler.owner(new JID("ann@example.org/phone"), new JID("ann@example.org"), "example.com"));
        assertFalse(AccessHandler.owner(null, null, "example.com"));
        assertFalse(AccessHandler.owner(new JID("example.com"), null, "example.com"));
    }
}
