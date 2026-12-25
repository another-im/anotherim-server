/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;

import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The queue as the released Openfire 5.1.2 keeps it: a private deque of its own entries, guarded by the manager. */
class UnackedQueueTest {
    static class Released {
        public static class UnackedPacket {
            public final long x;
            public final Packet packet;

            UnackedPacket(long x, Packet packet) {
                this.x = x;
                this.packet = packet;
            }
        }

        private final Deque<UnackedPacket> unacknowledgedServerStanzas = new LinkedList<>();

        synchronized Packet sent(Packet p) {
            Packet copy = p.createCopy();
            unacknowledgedServerStanzas.addLast(new UnackedPacket(unacknowledgedServerStanzas.size() + 1, copy));
            return copy;
        }

        synchronized void acknowledged() {
            unacknowledgedServerStanzas.removeFirst();
        }
    }

    private static Message message(String id) {
        Message m = new Message();
        m.setID(id);
        m.setFrom("bob@example.com/x");
        return m;
    }

    @Test
    void theReleasedOnesQueueIsRead() throws Exception {
        UnackedQueue queue = UnackedQueue.open(Released.class);
        Released manager = new Released();
        assertNull(queue.copyOf(manager, message("a")));
        Packet a = manager.sent(message("a"));
        manager.sent(new Presence());
        Packet b = manager.sent(message("b"));
        assertSame(a, queue.copyOf(manager, message("a")));
        assertSame(b, queue.copyOf(manager, message("b")));
        assertNull(queue.copyOf(manager, message("c")));
        assertTrue(queue.holds(manager, a));
        manager.acknowledged();
        assertFalse(queue.holds(manager, a));
        assertTrue(queue.holds(manager, b));
    }

    @Test
    void whatIsNoMessageInTheQueueIsPassedOver() throws Exception {
        UnackedQueue queue = UnackedQueue.open(Released.class);
        Released manager = new Released();
        List<Packet> others = new ArrayList<>();
        List<Packet> messages = new ArrayList<>();
        for (String id : List.of("a", "b")) { // before, between and after
            others.add(manager.sent(other(new Presence(), id)));
            others.add(manager.sent(other(new IQ(), id)));
            messages.add(manager.sent(message(id)));
        }
        others.add(manager.sent(other(new Presence(), "b")));
        others.add(manager.sent(other(new IQ(), "b")));
        others.add(manager.sent(new Presence()));
        assertSame(messages.get(0), queue.copyOf(manager, message("a")));
        assertSame(messages.get(1), queue.copyOf(manager, message("b")));
        assertNull(queue.copyOf(manager, message("c")));
        for (Packet p : others) {
            assertTrue(queue.holds(manager, p));
        }
        manager.acknowledged();
        assertFalse(queue.holds(manager, others.get(0)));
        assertTrue(queue.holds(manager, messages.get(0)));
    }

    private static Packet other(Packet p, String id) {
        p.setID(id);
        p.setFrom("bob@example.com/x");
        return p;
    }

    @Test
    void oneThatShowsNothingIsSaidSo() {
        assertThrows(ReflectiveOperationException.class, () -> UnackedQueue.open(Object.class));
    }
}
