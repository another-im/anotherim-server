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
import org.dom4j.QName;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import java.util.List;
import java.util.Set;

/** The two stanzas of XEP-0425: the notice to the room, and what is left of the message, its tombstone. */
final class Stanzas {
    /** Who moderated, as the room shows them. */
    record Moderator(JID occupant, String occupantId) {
    }

    private static final String SID = "urn:xmpp:sid:0";
    private static final String OCCUPANT = "urn:xmpp:occupant-id:0";
    /** What a tombstone keeps: whose the message was, which it was, which it corrected and when; nothing it said. */
    private static final Set<String> KEPT = Set.of("occupant-id " + OCCUPANT, "stanza-id " + SID,
        "x http://jabber.org/protocol/muc#user", "replace urn:xmpp:message-correct:0", "delay urn:xmpp:delay");
    private static final Set<String> ATTRIBUTES = Set.of("type", "id", "from", "to");

    private Stanzas() {
    }

    static Message notice(JID room, String stanzaId, Request request, Moderator by) {
        Message notice = new Message();
        notice.setType(Message.Type.groupchat);
        notice.setFrom(room);
        notice.setID(stanzaId);
        Element retract = notice.getElement().addElement(QName.get("retract", Request.RETRACT));
        retract.addAttribute("id", request.id());
        moderated(retract, request, by);
        return notice;
    }

    /** What is left of a room's message; null when it is a tombstone already. */
    static Element tombstone(Element message, Request request, Moderator by, String stamp) {
        if (child(message, "retracted", Request.RETRACT) != null) {
            return null;
        }
        Element left = message.createCopy();
        for (Element child : List.copyOf(left.elements())) {
            if (!KEPT.contains(child.getName() + " " + child.getNamespaceURI())) {
                left.remove(child);
            }
        }
        left.attributes().removeIf(a -> !ATTRIBUTES.contains(a.getQualifiedName()));
        // text between the elements is none of a message's, but a client may have sent it
        List.copyOf(left.content()).stream().filter(n -> !(n instanceof Element)
            && n.getNodeType() != org.dom4j.Node.NAMESPACE_NODE).forEach(left::remove);
        Element retracted = left.addElement(QName.get("retracted", Request.RETRACT));
        retracted.addAttribute("stamp", stamp);
        moderated(retracted, request, by);
        return left;
    }

    private static void moderated(Element parent, Request request, Moderator by) {
        Element moderated = parent.addElement(QName.get("moderated", Request.NAMESPACE));
        moderated.addAttribute("by", by.occupant().toString());
        if (by.occupantId() != null) {
            moderated.addElement(QName.get("occupant-id", OCCUPANT)).addAttribute("id", by.occupantId());
        }
        if (!request.reason().isEmpty()) {
            parent.addElement(QName.get("reason", Request.RETRACT)).setText(request.reason());
        }
    }

    /** Whether the room itself gave the message this id. */
    static boolean has(Element message, JID room, String id) {
        return message.elements(QName.get("stanza-id", SID)).stream()
            .anyMatch(s -> id.equals(s.attributeValue("id")) && room.toString().equals(s.attributeValue("by")));
    }

    static Element child(Element parent, String name, String namespace) {
        return parent.element(QName.get(name, namespace));
    }
}
