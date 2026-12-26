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
import org.dom4j.Namespace;
import org.dom4j.QName;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;

import java.util.List;

/** Names and small pieces of XML. */
final class Stanzas {

    static final String NS_PRIVILEGE = "urn:xmpp:privilege:2";
    static final String NS_FORWARD = "urn:xmpp:forward:0";
    static final String NS_CLIENT = "jabber:client";
    static final String NS_ROSTER = "jabber:iq:roster";

    private Stanzas() { }

    /** A stanza's {@code <privilege/>} or {@code <privileged_iq/>}, null when it has none. */
    static Element privilege(final Packet packet, final String name) {
        return packet.getElement().element(QName.get(name, NS_PRIVILEGE));
    }

    /** The one child element of that name and namespace; null when it is missing, or not alone where {@code alone}. */
    static Element only(final Element parent, final String name, final String namespace, final boolean alone) {
        final List<Element> found = parent.elements(QName.get(name, namespace));
        return found.size() == 1 && (!alone || parent.elements().size() == 1) ? found.get(0) : null;
    }

    /**
     * An address as Openfire compares it: a component's stanza comes with its addresses unprepared.
     *
     * @throws IllegalArgumentException for what is no address
     */
    static JID prepared(final JID jid) {
        return jid == null ? null : new JID(jid.toString());
    }

    /**
     * A copy, its content namespace (jabber:client) taken off where {@code from} is that namespace, or put on where it is
     * none: inside the server a stanza has none, inside {@code <forwarded/>} it is written out.
     */
    static Element copy(final Element stanza, final String from, final String to) {
        final Element copy = stanza.createCopy();
        rename(copy, from, to);
        return copy;
    }

    private static void rename(final Element el, final String from, final String to) {
        if (!el.getNamespacePrefix().isEmpty() || !from.equals(el.getNamespaceURI())) {
            return; // another namespace's: what is inside is its own
        }
        for (final Namespace declared : el.declaredNamespaces()) {
            if (declared.getPrefix().isEmpty()) {
                el.remove(declared);
            }
        }
        el.setQName(QName.get(el.getName(), Namespace.get(to)));
        for (final Element child : el.elements()) {
            rename(child, from, to);
        }
    }

    /** The answer that refuses a request; for a message, its error. Null where none may be sent. */
    static Packet refusal(final Packet packet, final PacketError.Condition condition) {
        final Packet answer;
        if (packet instanceof IQ iq) {
            if (!iq.isRequest() || iq.getID() == null) {
                return null;
            }
            final IQ error = new IQ(IQ.Type.error, iq.getID());
            error.setError(condition);
            answer = error;
        } else if (packet instanceof Message message) {
            if (message.getType() == Message.Type.error) {
                return null;
            }
            final Message error = new Message();
            error.setID(message.getID());
            error.setError(condition);
            answer = error;
        } else {
            return null;
        }
        // as they came: an address that is none goes back as it was
        final Element el = packet.getElement();
        address(answer, "from", el.attributeValue("to"));
        address(answer, "to", el.attributeValue("from"));
        return answer;
    }

    private static void address(final Packet packet, final String attribute, final String value) {
        if (value != null) {
            packet.getElement().addAttribute(attribute, value);
        }
    }
}
