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

import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.PacketError;

import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;

import static im.another.openfire.server.moderation.Samples.*;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Who may, and what happens then. */
class ModerationTest {
    private final class Talk implements Room {
        List<Message> history = new ArrayList<>(List.of(new Message(xml(MESSAGE)), new Message(xml(MESSAGE.replace("0001", "0002")))));
        final List<Message> sent = new ArrayList<>();
        int written;

        @Override
        public JID address() {
            return ROOM;
        }

        @Override
        public long number() {
            return 7;
        }

        @Override
        public Stanzas.Moderator moderator(JID user) {
            return MODERATOR.equals(user) ? BY : null;
        }

        @Override
        public void send(Message notice, JID user) {
            sent.add(notice);
        }

        @Override
        public List<Message> history() {
            return history;
        }

        @Override
        public void history(List<Message> messages) {
            history = messages;
            written++;
        }
    }

    private final Talk room = new Talk();
    private final List<Moderation.Job> jobs = new ArrayList<>();
    private boolean full;
    private final Moderation moderation = new Moderation(job -> !full && jobs.add(job), Clock.fixed(Instant.parse(STAMP), ZoneOffset.UTC));

    private static PacketError.Condition error(IQ answer) {
        assertEquals(IQ.Type.error, answer.getType());
        return answer.getError().getCondition();
    }

    private void nothingHappened() {
        assertTrue(room.sent.isEmpty() && jobs.isEmpty() && room.written == 0);
    }

    @Test
    void aModeratorsRequestIsDone() {
        IQ answer = moderation.handle(ask(ID), room);
        assertEquals(IQ.Type.result, answer.getType());
        assertEquals(MODERATOR, answer.getTo());
        assertNull(answer.getChildElement());
        assertEquals(1, room.sent.size());
        assertEquals(List.of(JOB), jobs);
        assertFalse(room.history.get(0).toXML().contains("secret"));
        assertNull(room.history.get(0).getBody());
        assertEquals("secret", room.history.get(1).getBody());
        assertEquals(1, room.written);
    }

    @Test
    void onlyAModeratorWhoIsThereMay() {
        for (String other : new String[] {"ann@example.com/laptop", "ann@example.com", "bob@example.com/phone", "talk@conference.example.com/Ann"}) {
            IQ iq = ask(ID);
            iq.setFrom(other);
            assertSame(PacketError.Condition.forbidden, error(moderation.handle(iq, room)));
        }
        assertSame(PacketError.Condition.forbidden, error(moderation.handle(ask(ID), null)), "as for no such room");
        nothingHappened();
    }

    @Test
    void aBadRequestIsRefused() {
        assertSame(PacketError.Condition.bad_request, error(moderation.handle(ask("%"), room)));
        nothingHappened();
    }

    @Test
    void withTooMuchToDoNothingIsSaid() {
        full = true;
        IQ answer = moderation.handle(ask(ID), room);
        assertSame(PacketError.Condition.resource_constraint, error(answer));
        assertSame(PacketError.Type.wait, answer.getError().getType());
        nothingHappened();
    }

    @Test
    void aMessageTheHistoryDoesNotHaveIsModeratedAllTheSame() {
        assertEquals(IQ.Type.result, moderation.handle(ask("3f1d2c4e-0000-4000-8000-00000000000f"), room).getType());
        assertEquals("1 1 0", room.sent.size() + " " + jobs.size() + " " + room.written);
    }
}
