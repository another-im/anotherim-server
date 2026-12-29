/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

class AdviceTest {
    @Test
    void aServerAsItComesIsToldEachThing() {
        try (Props props = new Props()) {
            List<String> lines = Advice.lines(true);
            assertEquals(3, lines.size(), "" + lines);
            assertTrue(lines.get(0).startsWith("xmpp.component.idle is not set (360000): "));
            assertTrue(lines.get(1).startsWith("stream.management.requestFrequency is not set (5): ") && lines.get(1).endsWith("Set it to 1."));
            assertTrue(lines.get(2).startsWith("route.all-resources is not set (false): "));
            assertEquals(2, Advice.lines(false).size(), "no App Server of its own");
            props.set("stream.management.requestFrequency", 3);
            assertTrue(Advice.lines(true).get(1).startsWith("stream.management.requestFrequency is 3: "));
            props.set("xmpp.component.socket.active", false);
            assertTrue(Advice.lines(true).get(0).startsWith("xmpp.component.socket.active is false: "));
        }
    }

    @Test
    void oneSetUpAsOurImageIsIsToldNothing() {
        try (Props props = new Props()) {
            props.set("xmpp.component.socket.active", true).set("xmpp.component.idle", -1)
                .set("stream.management.requestFrequency", 1).set("route.all-resources", true);
            assertEquals(List.of(), Advice.lines(true));
        }
    }
}
