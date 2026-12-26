/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import im.another.openfire.server.Props;
import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

class AdviceTest {
    @Test
    void aServerAsItComesIsToldEachThing() {
        try (Props props = new Props()) {
            List<String> lines = Advice.lines("example.org", false);
            assertEquals(4, lines.size(), "" + lines);
            assertTrue(lines.get(0).startsWith("The external component push.example.org is not allowed"));
            assertTrue(lines.get(1).startsWith("xmpp.component.idle is not set (360000): "));
            assertTrue(lines.get(2).startsWith("stream.management.requestFrequency is not set (5): ") && lines.get(2).endsWith("Set it to 1."));
            assertTrue(lines.get(3).startsWith("route.all-resources is not set (false): "));
            props.set("stream.management.requestFrequency", 3);
            assertTrue(Advice.lines("example.org", true).get(1).startsWith("stream.management.requestFrequency is 3: "));
            props.set("xmpp.component.socket.active", false);
            assertTrue(Advice.lines("example.org", true).get(0).startsWith("xmpp.component.socket.active is false: "));
        }
    }

    @Test
    void oneSetUpAsOurImageIsIsToldNothing() {
        try (Props props = new Props()) {
            props.set("xmpp.component.socket.active", true).set("xmpp.component.idle", -1)
                .set("stream.management.requestFrequency", 1).set("route.all-resources", true);
            assertEquals(List.of(), Advice.lines("example.org", true));
        }
    }
}
