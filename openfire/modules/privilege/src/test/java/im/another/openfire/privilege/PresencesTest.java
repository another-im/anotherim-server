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

import org.junit.jupiter.api.Test;
import org.xmpp.packet.JID;
import org.xmpp.packet.Presence;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

class PresencesTest {

    private static Presence presence(final String attributes) {
        return (Presence) Fakes.stanza("<presence " + attributes + "/>");
    }

    private static final String ANN = "from='ann@example.org/phone' ";
    private static final String FRIEND = "from='friend@far.example/pc' ";

    @Test
    void theAccountsOwnPresence() {
        final Fakes s = new Fakes("presence managed_entity");
        s.presences.own(presence(ANN));
        s.presences.own(presence(ANN + "type='unavailable'"));
        assertEquals(2, s.gateway.sent.size());
        assertEquals(new JID("ann@example.org/phone"), s.gateway.sent.get(0).getFrom());
        assertEquals(new JID(Fakes.GATEWAY), s.gateway.sent.get(0).getTo());
        s.presences.own(presence(ANN + "type='subscribe'"));
        s.presences.own(presence("from='x@example.org/anonymous'"));
        s.comes(null, "<presence from='friend@far.example/pc' to='ann@example.org'/>");
        assertEquals(2, s.gateway.sent.size());
        assertTrue(s.other.sent.isEmpty());
    }

    @Test
    void theirContactsPresenceOnce() {
        final Fakes s = new Fakes("roster get; presence roster");
        s.contacts.add("ann@example.org friend@far.example");
        s.contacts.add("bob@example.org friend@far.example");
        s.comes(null, "<presence " + FRIEND + "to='ann@example.org'/>");
        s.comes(null, "<presence " + FRIEND + "to='bob@example.org'/>");
        assertEquals(1, s.gateway.sent.size());
        s.comes(null, "<presence " + FRIEND + "to='ann@example.org' type='unavailable'/>");
        s.comes(null, "<presence " + FRIEND + "to='ann@example.org'/>");
        assertEquals(3, s.gateway.sent.size());
        s.presences.own(presence(ANN));
        assertEquals(4, s.gateway.sent.size());
    }

    @Test
    void aStrangersPresenceAndRequestsAreNotPassedOn() {
        final Fakes s = new Fakes("roster get; presence roster");
        s.contacts.add("ann@example.org friend@far.example");
        s.comes(null, "<presence from='stranger@far.example/pc' to='ann@example.org'/>");
        s.comes(null, "<presence " + FRIEND + "to='nobody@example.org'/>");
        s.comes(null, "<presence " + FRIEND + "to='example.org'/>");
        s.comes(null, "<presence " + FRIEND + "to='ann@example.org' type='subscribe'/>");
        s.comes(null, "<presence " + FRIEND + "to='ann@example.org' type='probe'/>");
        assertTrue(s.gateway.sent.isEmpty());
    }

    @Test
    void whoIsThereWhenTheComponentComes() {
        final Fakes s = new Fakes("presence managed_entity");
        s.clients.add(() -> presence(ANN));
        s.clients.add(() -> presence("from='bob@example.org/pc' type='unavailable'"));
        final boolean[] gone = {false};
        s.clients.add(() -> {
            final Presence p = presence("from='bob@example.org/tab'" + (gone[0] ? " type='unavailable'" : ""));
            gone[0] = true;
            return p;
        });
        s.presences.arrived(Fakes.GATEWAY);
        assertEquals("[ann@example.org/phone, bob@example.org/tab, bob@example.org/tab]", s.gateway.sent.stream().map(p -> p.getFrom().toString()).toList().toString());
        assertEquals("unavailable", s.gateway.last().attributeValue("type"));
        s.presences.arrived(Fakes.OTHER);
        assertTrue(s.other.sent.isEmpty());
    }

    @Test
    void withoutThePermissionNothing() {
        final Fakes s = new Fakes("roster both; message outgoing");
        s.contacts.add("ann@example.org friend@far.example");
        s.presences.own(presence(ANN));
        s.comes(null, "<presence " + FRIEND + "to='ann@example.org'/>");
        s.clients.add(() -> presence(ANN));
        s.presences.arrived(Fakes.GATEWAY);
        assertTrue(s.gateway.sent.isEmpty());
    }
}
