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
package im.another.openfire.server.moderation;

import org.dom4j.Element;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.JID;

import static im.another.openfire.server.moderation.Samples.*;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** What is asked, what the room is told and what is left. */
class StanzasTest {
    @Test
    void aRequestIsReadOrRefused() {
        assertEquals(REQUEST, Request.of(ask(ID)));
        String retract = "<retract xmlns='urn:xmpp:message-retract:1'/>";
        assertEquals(new Request("a", ""), Request.of(ask("set", "<moderate xmlns='urn:xmpp:message-moderate:1' id='a'>" + retract + "</moderate>")));
        for (IQ_ bad : new IQ_[] {
            new IQ_("get", "id='a'", retract), new IQ_("set", "", retract), new IQ_("set", "id=''", retract),
            new IQ_("set", "id='a'", ""), new IQ_("set", "id='a'", "<retract xmlns='urn:example'/>"),
            new IQ_("set", "id='%'", retract), new IQ_("set", "id='" + "a".repeat(129) + "'", retract),
            new IQ_("set", "id='a'", retract + "<reason>" + "a".repeat(1001) + "</reason>")}) {
            assertNull(Request.of(ask(bad.type, "<moderate xmlns='urn:xmpp:message-moderate:1' " + bad.id + ">" + bad.in + "</moderate>")), bad.toString());
        }
    }

    private record IQ_(String type, String id, String in) {
    }

    @Test
    void theNoticeSaysWhichWhoAndWhy() {
        Element notice = Stanzas.notice(ROOM, "n1", REQUEST, BY).getElement();
        assertEquals("groupchat|talk@conference.example.com|n1", notice.attributeValue("type") + "|" + notice.attributeValue("from") + "|" + notice.attributeValue("id"));
        Element retract = Stanzas.child(notice, "retract", "urn:xmpp:message-retract:1");
        assertEquals(ID, retract.attributeValue("id"));
        assertEquals("off topic", Stanzas.child(retract, "reason", "urn:xmpp:message-retract:1").getText());
        Element moderated = Stanzas.child(retract, "moderated", "urn:xmpp:message-moderate:1");
        assertEquals("talk@conference.example.com/Ann", moderated.attributeValue("by"));
        assertEquals("occ-ann", Stanzas.child(moderated, "occupant-id", "urn:xmpp:occupant-id:0").attributeValue("id"));
    }

    @Test
    void theTombstoneKeepsWhoseAndWhichAndNothingItSaid() {
        Element message = xml(MESSAGE.replace("</message>", "loose secret<a xmlns='urn:example'>secret</a></message>"));
        Element left = Stanzas.tombstone(message, REQUEST, BY, STAMP);
        String text = left.asXML();
        assertFalse(text.contains("secret"), text);
        assertEquals("c1", left.attributeValue("id"));
        assertEquals("talk@conference.example.com/Bob", left.attributeValue("from"));
        assertTrue(Stanzas.has(left, ROOM, ID));
        assertEquals("c0", Stanzas.child(left, "replace", "urn:xmpp:message-correct:0").attributeValue("id"));
        assertEquals("occ-bob", Stanzas.child(left, "occupant-id", "urn:xmpp:occupant-id:0").attributeValue("id"));
        Element retracted = Stanzas.child(left, "retracted", "urn:xmpp:message-retract:1");
        assertEquals(STAMP, retracted.attributeValue("stamp"));
        assertEquals("talk@conference.example.com/Ann", Stanzas.child(retracted, "moderated", "urn:xmpp:message-moderate:1").attributeValue("by"));
        assertTrue(message.asXML().contains("secret"), "the original is not touched");
        assertNull(Stanzas.tombstone(left, REQUEST, BY, STAMP), "once is enough");
        assertTrue(Stanzas.has(xml(text), ROOM, ID), "and it can be read back");
    }

    @Test
    void onlyTheRoomsOwnIdCounts() {
        assertTrue(Stanzas.has(xml(MESSAGE), ROOM, ID));
        assertFalse(Stanzas.has(xml(MESSAGE), new JID("other@conference.example.com"), ID));
        assertFalse(Stanzas.has(xml(MESSAGE), ROOM, "3f1d2c4e"));
        assertFalse(Stanzas.has(xml("<message><body>" + ID + "</body></message>"), ROOM, ID));
    }
}
