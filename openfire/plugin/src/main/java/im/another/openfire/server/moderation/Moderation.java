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
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.PacketError;

import java.time.Clock;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

/** The decisions: who may, what the room is told, what its history shows, what the archive is to do. */
final class Moderation {
    /** Takes the work on the archive; false when there is too much of it. */
    interface Archive {
        boolean submit(Job job);
    }

    /** One message to put a tombstone for. */
    record Job(JID room, long number, Request request, Stanzas.Moderator by, String stamp) {
        Element tombstone(Element message) {
            return Stanzas.tombstone(message, request, by, stamp);
        }
    }

    private final Archive archive;
    private final Clock clock;

    Moderation(Archive archive, Clock clock) {
        this.archive = archive;
        this.clock = clock;
    }

    /** The answer; the room, null when there is none, is locked. */
    IQ handle(IQ iq, Room room) {
        IQ answer = IQ.createResultIQ(iq);
        Stanzas.Moderator by = room == null ? null : room.moderator(iq.getFrom());
        if (by == null) {
            // the same for no room, so that nobody finds a hidden one
            return error(answer, PacketError.Condition.forbidden, PacketError.Type.auth,
                "Only moderators are allowed to retract messages");
        }
        Request request = Request.of(iq);
        if (request == null) {
            return error(answer, PacketError.Condition.bad_request, PacketError.Type.modify, null);
        }
        Job job = new Job(room.address(), room.number(), request, by, clock.instant().truncatedTo(ChronoUnit.MILLIS).toString());
        if (!archive.submit(job)) {
            return error(answer, PacketError.Condition.resource_constraint, PacketError.Type.wait, null);
        }
        clean(room, job);
        room.send(Stanzas.notice(room.address(), UUID.randomUUID().toString(), request, by), iq.getFrom());
        return answer;
    }

    private static void clean(Room room, Job job) {
        List<Message> now = new ArrayList<>();
        boolean changed = false;
        for (Message message : room.history()) {
            Element left = Stanzas.has(message.getElement(), job.room, job.request.id())
                ? job.tombstone(message.getElement()) : null;
            now.add(left == null ? message : new Message(left));
            changed |= left != null;
        }
        if (changed) {
            room.history(now);
        }
    }

    private static IQ error(IQ answer, PacketError.Condition condition, PacketError.Type type, String text) {
        answer.setError(new PacketError(condition, type, text));
        return answer;
    }
}
