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

import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import java.util.List;

/** What moderation needs of a room; used with the room locked. */
interface Room {
    JID address();

    /** The number its messages are kept under in Openfire's own log. */
    long number();

    /** The occupant this user is with this very client, if a moderator now; else null. */
    Stanzas.Moderator moderator(JID user);

    /** To everyone in the room and, as the moderator's, to those that keep its archive. */
    void send(Message notice, JID user);

    /** What a newcomer is shown. */
    List<Message> history();

    void history(List<Message> messages);
}
