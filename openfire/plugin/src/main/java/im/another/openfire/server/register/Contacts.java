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
package im.another.openfire.server.register;

import im.another.openfire.server.common.Worker;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.session.Session;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;

/**
 * The contacts an invitation makes: the new account and its inviter, and (XEP-0379) whoever asks to subscribe with
 * the token of a contact invitation, whose request is accepted and returned in the owner's name.
 */
class Contacts implements PacketInterceptor {
    private static final Logger Log = LoggerFactory.getLogger(Contacts.class);

    private final Invites invites;
    /** Tokens come from anyone, other servers' users too: looked up one at a time, past 200 waiting dropped. */
    private final Worker worker = new Worker("invites", 200);

    Contacts(Invites invites) {
        this.invites = invites;
    }

    /** Both are this server's accounts. */
    void befriend(String username, String inviter) {
        worker.submit(() -> {
            JID a = jid(username);
            JID b = jid(inviter);
            send(Presence.Type.subscribe, a, b);
            send(Presence.Type.subscribed, b, a);
            send(Presence.Type.subscribe, b, a);
            send(Presence.Type.subscribed, a, b);
        });
    }

    /** Looks at a request once it is processed: the owner's roster then has it to accept. */
    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed) {
        if (!incoming || !processed || !(packet instanceof Presence presence)
                || presence.getType() != Presence.Type.subscribe || presence.getTo() == null || presence.getFrom() == null
                || presence.getTo().getNode() == null) {
            return;
        }
        Element preauth = presence.getElement().element(QName.get("preauth", PreLogin.PARS));
        if (preauth == null || !XMPPServer.getInstance().isLocal(presence.getTo())) {
            return;
        }
        String token = preauth.attributeValue("token");
        JID owner = presence.getTo().asBareJID();
        JID asker = presence.getFrom().asBareJID();
        if (token == null || owner.equals(asker)) {
            return;
        }
        worker.submit(() -> {
            if (invites.redeemContact(token, owner.getNode(), asker.toString())) {
                Log.debug("{} became a contact of {} by an invitation", asker, owner);
                send(Presence.Type.subscribed, owner, asker);
                send(Presence.Type.subscribe, owner, asker);
            }
        });
    }

    void forget(String username) {
        worker.submit(() -> invites.forget(username));
    }

    void stop() {
        worker.stop();
    }

    private static JID jid(String username) {
        return XMPPServer.getInstance().createJID(username, null);
    }

    private static void send(Presence.Type type, JID from, JID to) {
        Presence presence = new Presence(type);
        presence.setFrom(from);
        presence.setTo(to);
        XMPPServer.getInstance().getPresenceRouter().route(presence);
    }
}
