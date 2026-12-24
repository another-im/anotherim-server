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

import org.jivesoftware.openfire.IQHandlerInfo;
import org.jivesoftware.openfire.handler.IQHandler;
import org.jivesoftware.openfire.muc.MUCEventDispatcher;
import org.jivesoftware.openfire.muc.MUCOccupant;
import org.jivesoftware.openfire.muc.MUCRoom;
import org.jivesoftware.openfire.muc.MultiUserChatService;
import org.jivesoftware.openfire.muc.Role;
import org.jivesoftware.openfire.stanzaid.StanzaIDUtil;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.PacketError;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.locks.Lock;

/** Requests to the rooms of one service. Openfire hands over those to its own service alone, never those to an occupant. */
final class ModerationHandler extends IQHandler {
    private static final Logger Log = LoggerFactory.getLogger(ModerationHandler.class);
    private static final IQHandlerInfo INFO = new IQHandlerInfo("moderate", Request.NAMESPACE);

    final MultiUserChatService service;
    private final Moderation moderation;

    ModerationHandler(MultiUserChatService service, Moderation moderation) {
        super("XEP-0425: Moderated Message Retraction");
        this.service = service;
        this.moderation = moderation;
    }

    @Override
    public IQHandlerInfo getInfo() {
        return INFO;
    }

    @Override
    public IQ handleIQ(IQ iq) {
        if (iq.isResponse()) {
            return null;
        }
        String name = iq.getTo().getNode();
        if (name == null) {
            return moderation.handle(iq, null);
        }
        Lock lock = service.getChatRoomLock(name);
        lock.lock();
        try {
            MUCRoom room = service.getChatRoom(name);
            return moderation.handle(iq, room == null ? null : new OpenfireRoom(room));
        } catch (RuntimeException e) {
            Log.warn("A request to moderate a message in {} failed", iq.getTo(), e);
            IQ answer = IQ.createResultIQ(iq);
            answer.setError(PacketError.Condition.internal_server_error);
            return answer;
        } finally {
            lock.unlock();
        }
    }

    private record OpenfireRoom(MUCRoom room) implements Room {
        @Override
        public JID address() {
            return room.getJID();
        }

        @Override
        public long number() {
            return room.getID();
        }

        @Override
        public Stanzas.Moderator moderator(JID user) {
            MUCOccupant occupant = user == null ? null : room.getOccupantByFullJID(user);
            return occupant == null || occupant.getRole() != Role.moderator ? null
                : new Stanzas.Moderator(occupant.getOccupantJID(), room.generateOccupantId(user));
        }

        @Override
        public void send(Message notice, JID user) {
            StanzaIDUtil.ensureUniqueAndStableStanzaID(notice, room.getJID());
            room.broadcast(notice);
            // what a plugin that archives rooms listens to; Openfire fires it for an occupant's messages alone
            MUCOccupant occupant = room.getOccupantByFullJID(user);
            MUCEventDispatcher.messageReceived(room.getJID(), user, occupant.getNickname(), notice);
        }

        @Override
        public List<Message> history() {
            List<Message> messages = new ArrayList<>();
            room.getRoomHistory().getMessageHistory().forEachRemaining(messages::add);
            return messages;
        }

        @Override
        public void history(List<Message> messages) {
            room.getRoomHistory().purge();
            room.getRoomHistory().addOldMessages(messages);
        }
    }
}
