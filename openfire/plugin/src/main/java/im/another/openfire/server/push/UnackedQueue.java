/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.jivesoftware.openfire.streammanagement.StreamManager;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;

import java.lang.reflect.AccessibleObject;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Collection;
import java.util.List;

/**
 * The stanzas a client has not acknowledged (XEP-0198). Openfire gives no
 * access to them: this class alone reaches for its private parts. It asks for
 * getUnacknowledgedStanzas() first, the accessor proposed upstream
 * (openfire/patches/), then for the queue as the version after 5.1.2 keeps it,
 * then as 5.1.2 does. With none there, open() fails and the module goes
 * without the check.
 */
final class UnackedQueue {
    private static final int TAIL = 64;

    /** What a stream manager's queue holds now, the oldest first: Openfire's own copies. */
    private interface Reader {
        List<Packet> read(Object manager) throws ReflectiveOperationException;
    }

    private final Reader reader;

    private UnackedQueue(Reader reader) {
        this.reader = reader;
    }

    static UnackedQueue open() throws ReflectiveOperationException {
        return open(StreamManager.class);
    }

    static UnackedQueue open(Class<?> type) throws ReflectiveOperationException {
        try {
            Method stanzas = type.getMethod("getUnacknowledgedStanzas");
            return new UnackedQueue(manager -> packets((Collection<?>) stanzas.invoke(manager), p -> p));
        } catch (NoSuchMethodException e) {
            return ofEntries(type);
        }
    }

    private static UnackedQueue ofEntries(Class<?> type) throws ReflectiveOperationException {
        Method entries;
        try {
            entries = type.getDeclaredMethod("getUnacknowledgedEntries");
        } catch (NoSuchMethodException e) {
            return ofReleased(type);
        }
        Method packet = Class.forName("org.jivesoftware.openfire.streammanagement.UnacknowledgedStanzaQueue$Entry",
            false, type.getClassLoader()).getDeclaredMethod("getPacket");
        reach(entries, packet);
        return new UnackedQueue(manager -> packets((Collection<?>) entries.invoke(manager), packet::invoke));
    }

    /** 5.1.2's: a list that is changed under the manager's own lock. */
    private static UnackedQueue ofReleased(Class<?> type) throws ReflectiveOperationException {
        try {
            Field queue = type.getDeclaredField("unacknowledgedServerStanzas");
            Field packet = Class.forName(type.getName() + "$UnackedPacket", false, type.getClassLoader()).getDeclaredField("packet");
            reach(queue, packet);
            return new UnackedQueue(manager -> {
                synchronized (manager) {
                    return packets((Collection<?>) queue.get(manager), packet::get);
                }
            });
        } catch (NoSuchFieldException e) {
            throw new ReflectiveOperationException(e);
        }
    }

    private static void reach(AccessibleObject... parts) throws ReflectiveOperationException {
        try {
            AccessibleObject.setAccessible(parts, true);
        } catch (RuntimeException refused) {
            throw new ReflectiveOperationException(refused);
        }
    }

    private interface Stanza {
        Object of(Object entry) throws ReflectiveOperationException;
    }

    private static List<Packet> packets(Collection<?> entries, Stanza stanza) throws ReflectiveOperationException {
        List<Packet> packets = new ArrayList<>(entries.size());
        for (Object entry : entries) {
            packets.add((Packet) stanza.of(entry));
        }
        return packets;
    }

    /** The queue's own copy of a message just sent, or null when it is not there. */
    Packet copyOf(Object manager, Message sent) throws ReflectiveOperationException {
        List<Packet> packets = reader.read(manager);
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
        return reader.read(manager).stream().anyMatch(p -> p == copy);
    }

    private static boolean same(Packet a, Packet b, String attribute) {
        return java.util.Objects.equals(a.getElement().attributeValue(attribute), b.getElement().attributeValue(attribute));
    }
}
