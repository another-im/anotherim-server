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
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.PacketError.Condition;

/** The message permission: a component's message sent as a user's own. */
final class Messages {

    private final Server server;

    Messages(final Server server) {
        this.server = server;
    }

    /** Sends the message inside a {@code <privilege/>} as the user it names; returns what refuses it, or null. */
    Condition privileged(final Message outer, final Element wrapper, final Grant grant) {
        if (!grant.message()) {
            return Condition.forbidden;
        }
        final Message message;
        final JID user;
        try {
            final Element forwarded = Stanzas.only(wrapper, "forwarded", Stanzas.NS_FORWARD, true);
            final Element inner = forwarded == null ? null : Stanzas.only(forwarded, "message", Stanzas.NS_CLIENT, false);
            if (inner == null) {
                return Condition.bad_request;
            }
            message = new Message(Stanzas.copy(inner, Stanzas.NS_CLIENT, ""));
            user = message.getFrom();
            // the server's address, or the user's
            final JID to = Stanzas.prepared(outer.getTo());
            if (to == null || !to.toString().equals(server.domain()) && !to.equals(user)) {
                return Condition.forbidden;
            }
        } catch (final IllegalArgumentException e) {
            return Condition.jid_malformed;
        }
        if (user == null || user.getNode() == null || user.getResource() != null || !server.domain().equals(user.getDomain())
                || !server.isAccount(user) || Stanzas.privilege(message, "privilege") != null) {
            return Condition.forbidden;
        }
        if (!grant.notifications() && isNotification(message.getElement())) {
            return Condition.forbidden;
        }
        if (message.getTo() == null) {
            message.setTo(user);
        }
        // what the user's block list keeps from them, they cannot send to either (XEP-0191)
        final Message back = new Message();
        back.setFrom(message.getTo());
        back.setTo(user);
        if (server.blocks(user, back)) {
            return Condition.not_acceptable;
        }
        final boolean toSelf = message.getTo().asBareJID().equals(user);
        server.route(message);
        if (!toSelf) {
            server.carbons(message);
        }
        return null;
    }

    /** Whether there is a pubsub notification anywhere in it, in a carbon or another forwarded message too. */
    private static boolean isNotification(final Element element) {
        return "event".equals(element.getName()) && (Grant.NS_PUBSUB + "#event").equals(element.getNamespaceURI())
            || element.elements().stream().anyMatch(Messages::isNotification);
    }
}
