/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.jivesoftware.openfire.streammanagement.StreamManager;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;

import java.lang.reflect.Constructor;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.function.IntSupplier;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.Mockito.RETURNS_DEFAULTS;
import static org.mockito.Mockito.mock;

/** Openfire's own queue of the version the image is built from, behind a stream manager. */
class UnackedQueueTest {
    private static class Manager {
        private final Object queue;
        final StreamManager itself;
        private long acknowledged;

        Manager() throws ReflectiveOperationException {
            Constructor<?> made = Class.forName("org.jivesoftware.openfire.streammanagement.UnacknowledgedStanzaQueue")
                .getDeclaredConstructor(IntSupplier.class);
            made.setAccessible(true);
            queue = made.newInstance((IntSupplier) () -> 1000);
            itself = mock(StreamManager.class, call -> "getUnacknowledgedEntries".equals(call.getMethod().getName())
                ? call("getEntries") : RETURNS_DEFAULTS.answer(call));
        }

        private Object call(String name, Object... args) throws ReflectiveOperationException {
            Class<?>[] types = Arrays.stream(args).map(a -> a instanceof Packet ? Packet.class : long.class).toArray(Class<?>[]::new);
            Method method = queue.getClass().getDeclaredMethod(name, types);
            method.setAccessible(true);
            return method.invoke(queue, args);
        }

        Packet sent(Packet p) throws ReflectiveOperationException {
            Packet copy = p.createCopy();
            call("add", copy);
            return copy;
        }

        void acknowledged() throws ReflectiveOperationException {
            call("acknowledge", ++acknowledged);
        }
    }

    private static Message message(String id) {
        Message m = new Message();
        m.setID(id);
        m.setFrom("bob@example.com/x");
        return m;
    }

    @Test
    void theQueueIsRead() throws Exception {
        UnackedQueue queue = UnackedQueue.open();
        Manager manager = new Manager();
        assertNull(queue.copyOf(manager.itself, message("a")));
        Packet a = manager.sent(message("a"));
        manager.sent(new Presence());
        Packet b = manager.sent(message("b"));
        assertSame(a, queue.copyOf(manager.itself, message("a")));
        assertSame(b, queue.copyOf(manager.itself, message("b")));
        assertNull(queue.copyOf(manager.itself, message("c")));
        assertTrue(queue.holds(manager.itself, a));
        manager.acknowledged();
        assertFalse(queue.holds(manager.itself, a));
        assertTrue(queue.holds(manager.itself, b));
    }

    @Test
    void whatIsNoMessageInTheQueueIsPassedOver() throws Exception {
        UnackedQueue queue = UnackedQueue.open();
        Manager manager = new Manager();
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
        assertSame(messages.get(0), queue.copyOf(manager.itself, message("a")));
        assertSame(messages.get(1), queue.copyOf(manager.itself, message("b")));
        assertNull(queue.copyOf(manager.itself, message("c")));
        for (Packet p : others) {
            assertTrue(queue.holds(manager.itself, p));
        }
        manager.acknowledged();
        assertFalse(queue.holds(manager.itself, others.get(0)));
        assertTrue(queue.holds(manager.itself, messages.get(0)));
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
