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
import org.jivesoftware.openfire.roster.RosterItem;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.JID;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class RosterPushesTest {

    private static final RosterItem ITEM = new RosterItem(1, new JID("friend@far.example"), RosterItem.SUB_TO, RosterItem.ASK_SUBSCRIBE,
        RosterItem.RECV_NONE, "Friend", List.of("Friends"));

    @Test
    void aChangeIsPushedToWhomItIsGranted() {
        final Fakes s = new Fakes("roster get");
        final RosterPushes pushes = new RosterPushes(s, s.grants);
        pushes.push("ann", ITEM, false);
        final Element push = s.gateway.last();
        assertEquals("set ann@example.org gw.example.org", push.attributeValue("type") + " " + push.attributeValue("from") + " " + push.attributeValue("to"));
        final Element item = push.element("query").element("item");
        assertEquals("friend@far.example Friend to subscribe Friends", item.attributeValue("jid") + " " + item.attributeValue("name") + " "
            + item.attributeValue("subscription") + " " + item.attributeValue("ask") + " " + item.elementText("group"));
        pushes.push("ann", ITEM, true);
        assertEquals("remove", s.gateway.last().element("query").element("item").attributeValue("subscription"));
        assertTrue(s.other.sent.isEmpty());
        // the component's answer ends here
        assertTrue(s.comes(s.gateway, "<iq type='result' from='gw.example.org' to='ann@example.org' id='" + push.attributeValue("id") + "'/>"));
        assertFalse(s.comes(null, "<iq type='result' from='far.example' to='ann@example.org' id='" + push.attributeValue("id") + "'/>"));
    }

    @Test
    void notWithoutIt() {
        for (final String grant : new String[] {"roster set", "roster both nopush", "message outgoing"}) {
            final Fakes s = new Fakes(grant);
            new RosterPushes(s, s.grants).push("ann", ITEM, false);
            assertTrue(s.gateway.sent.isEmpty());
        }
    }
}
