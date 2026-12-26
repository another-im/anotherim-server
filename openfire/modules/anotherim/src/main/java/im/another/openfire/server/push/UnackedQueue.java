/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.jivesoftware.openfire.streammanagement.StreamManager;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;

import java.lang.reflect.AccessibleObject;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Collection;
import java.util.List;

/**
 * The stanzas a client has not acknowledged (XEP-0198). Openfire gives no
 * access to them: this class alone reaches for its private parts. When they
 * are not there, open() fails and the module goes without the check.
 */
final class UnackedQueue {
    private static final int TAIL = 64;

    private final Method entries;
    private final Method packet;

    private UnackedQueue(Method entries, Method packet) {
        this.entries = entries;
        this.packet = packet;
    }

    static UnackedQueue open() throws ReflectiveOperationException {
        return open(StreamManager.class);
    }

    static UnackedQueue open(Class<?> type) throws ReflectiveOperationException {
        Method entries = type.getDeclaredMethod("getUnacknowledgedEntries");
        Method packet = Class.forName("org.jivesoftware.openfire.streammanagement.UnacknowledgedStanzaQueue$Entry",
            false, type.getClassLoader()).getDeclaredMethod("getPacket");
        reach(entries, packet);
        return new UnackedQueue(entries, packet);
    }

    private static void reach(AccessibleObject... parts) throws ReflectiveOperationException {
        try {
            AccessibleObject.setAccessible(parts, true);
        } catch (RuntimeException refused) {
            throw new ReflectiveOperationException(refused);
        }
    }

    /** What a stream manager's queue holds now, the oldest first: Openfire's own copies. */
    private List<Packet> read(Object manager) throws ReflectiveOperationException {
        List<Packet> packets = new ArrayList<>();
        for (Object entry : (Collection<?>) entries.invoke(manager)) {
            packets.add((Packet) packet.invoke(entry));
        }
        return packets;
    }

    /** The queue's own copy of a message just sent, or null when it is not there. */
    Packet copyOf(Object manager, Message sent) throws ReflectiveOperationException {
        List<Packet> packets = read(manager);
        for (int i = packets.size() - 1; i >= Math.max(0, packets.size() - TAIL); i--) {
            Packet p = packets.get(i);
            if (p instanceof Message && same(p, sent, "id") && same(p, sent, "from")) {
                return p;
            }
        }
        return null;
    }

    /** Whether the client has yet to acknowledge that copy. It stays the same one when the session is resumed. */
    boolean holds(Object manager, Packet copy) throws ReflectiveOperationException {
        return read(manager).stream().anyMatch(p -> p == copy);
    }

    private static boolean same(Packet a, Packet b, String attribute) {
        return java.util.Objects.equals(a.getElement().attributeValue(attribute), b.getElement().attributeValue(attribute));
    }
}
