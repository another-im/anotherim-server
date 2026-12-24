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
package im.another.openfire.server.push;

import org.jivesoftware.openfire.streammanagement.StreamManager;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;

import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Collection;
import java.util.List;

/**
 * The stanzas a client has not acknowledged (XEP-0198). Openfire gives no
 * access to them: this class alone reaches for its private parts. It asks for
 * getUnacknowledgedStanzas() first, the accessor proposed upstream
 * (openfire/patches/). With neither there, open() fails and the module goes
 * without the check.
 */
final class UnackedQueue {
    private static final int TAIL = 64;

    private final Method list;
    /** What gives the stanza of an entry, null when the list holds stanzas. */
    private final Method stanza;

    private UnackedQueue(Method list, Method stanza) {
        this.list = list;
        this.stanza = stanza;
    }

    static UnackedQueue open() throws ReflectiveOperationException {
        try {
            return new UnackedQueue(StreamManager.class.getMethod("getUnacknowledgedStanzas"), null);
        } catch (NoSuchMethodException e) {
            Method entries = StreamManager.class.getDeclaredMethod("getUnacknowledgedEntries");
            Method packet = Class.forName("org.jivesoftware.openfire.streammanagement.UnacknowledgedStanzaQueue$Entry",
                false, StreamManager.class.getClassLoader()).getDeclaredMethod("getPacket");
            try {
                entries.setAccessible(true);
                packet.setAccessible(true);
            } catch (RuntimeException refused) {
                throw new ReflectiveOperationException(refused);
            }
            return new UnackedQueue(entries, packet);
        }
    }

    /** The queue's own copy of a message just sent, or null when it is not there. */
    Packet copyOf(StreamManager manager, Message sent) throws ReflectiveOperationException {
        List<?> entries = new ArrayList<>((Collection<?>) list.invoke(manager));
        for (int i = entries.size() - 1; i >= Math.max(0, entries.size() - TAIL); i--) {
            Packet p = packet(entries.get(i));
            if (p instanceof Message && same(p, sent, "id") && same(p, sent, "from")) {
                return p;
            }
        }
        return null;
    }

    /** Whether the client has yet to acknowledge that copy. It stays the same one when the session is resumed. */
    boolean holds(StreamManager manager, Packet copy) throws ReflectiveOperationException {
        for (Object entry : (Collection<?>) list.invoke(manager)) {
            if (packet(entry) == copy) {
                return true;
            }
        }
        return false;
    }

    private Packet packet(Object entry) throws ReflectiveOperationException {
        return (Packet) (stanza == null ? entry : stanza.invoke(entry));
    }

    private static boolean same(Packet a, Packet b, String attribute) {
        return java.util.Objects.equals(a.getElement().attributeValue(attribute), b.getElement().attributeValue(attribute));
    }
}
