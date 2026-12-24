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

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;

/** A room, its people and a message to be moderated. */
final class Samples {
    static final JID ROOM = new JID("talk@conference.example.com");
    static final JID MODERATOR = new JID("ann@example.com/phone");
    static final String ID = "3f1d2c4e-0000-4000-8000-000000000001";
    static final Stanzas.Moderator BY = new Stanzas.Moderator(new JID("talk@conference.example.com/Ann"), "occ-ann");
    static final String STAMP = "2026-12-24T03:00:00Z";
    static final Request REQUEST = new Request(ID, "off topic");
    static final Moderation.Job JOB = new Moderation.Job(ROOM, 7, REQUEST, BY, STAMP);

    static final String MESSAGE = "<message type='groupchat' id='c1' from='talk@conference.example.com/Bob' xml:lang='en'>"
        + "<body>secret</body><thread>secret</thread><html xmlns='http://jabber.org/protocol/xhtml-im'>secret</html>"
        + "<replace xmlns='urn:xmpp:message-correct:0' id='c0'/>"
        + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occ-bob'/>"
        + "<stanza-id xmlns='urn:xmpp:sid:0' id='" + ID + "' by='talk@conference.example.com'/></message>";

    private Samples() {
    }

    static Element xml(String text) {
        try {
            return DocumentHelper.parseText(text).getRootElement();
        } catch (Exception e) {
            throw new AssertionError(e);
        }
    }

    static IQ ask(String type, String child) {
        return new IQ(xml("<iq type='" + type + "' id='q' from='" + MODERATOR + "' to='" + ROOM + "'>" + child + "</iq>"));
    }

    static IQ ask(String id) {
        return ask("set", "<moderate xmlns='urn:xmpp:message-moderate:1' id='" + id + "'>"
            + "<retract xmlns='urn:xmpp:message-retract:1'/><reason>off topic</reason></moderate>");
    }
}
