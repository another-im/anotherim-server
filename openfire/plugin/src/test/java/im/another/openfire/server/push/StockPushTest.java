/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.junit.jupiter.api.Test;
import org.xmpp.packet.Message;

import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

/** Push without our push service: the pushnotification plugin's defaults, and no registration lost. */
class StockPushTest {
    private final Fakes ann = new Fakes();
    private final StockPush push = new StockPush(ann, ann, (user, task) -> task.run());

    StockPushTest() {
        ann.decider.plain(true);
    }

    private static Message message(String id, String body) {
        Message m = new Message();
        m.setID(id);
        m.setFrom("bob@example.com/pc");
        m.setTo("ann@example.com");
        if (body != null) {
            m.setBody(body);
        }
        return m;
    }

    private void enable(String service, String node, String... fields) {
        assertNull(ann.decider.enable("ann", "phone", service, node, fields.length == 0 ? null : Fakes.form(fields)));
    }

    @Test
    void aMessageWithATextIsPushedToEveryServerAndSaysNothingOfIt() {
        enable("push.example.com", "fpush", "pushModule=monal");
        enable("push.elsewhere.example", "other");
        push.message("ann", message("1", "the secret text"));
        assertEquals(List.of("fpush", "other"), ann.pushes.stream().map(Fakes.Push::node).sorted().toList());
        String form = StockPush.summary().asXML();
        assertEquals(form, ann.pushes.get(0).xml());
        assertTrue(form.contains("New Message") && form.contains("message-count"));

        push.message("ann", message("2", null)); // a call, a mark of having read
        push.message("bob", message("3", "no registration"));
        assertEquals(2, ann.pushes.size());
    }

    @Test
    void theSameMessageIsPushedOnceInFiveMinutesAndSixInASecond() {
        enable("push.elsewhere.example", "tok");
        push.message("ann", message("1", "hello"));
        push.message("ann", message("1", "hello")); // to another device, or into the offline store
        assertEquals(1, ann.pushes.size());
        ann.now += 5 * 60_000;
        push.message("ann", message("1", "hello"));
        assertEquals(2, ann.pushes.size());

        ann.now += 1000;
        for (int i = 0; i < 10; i++) {
            push.message("ann", message("m" + i, "hello"));
        }
        assertEquals(8, ann.pushes.size());
        ann.now += 1000;
        push.message("ann", message("later", "hello"));
        assertEquals(9, ann.pushes.size());
    }

    @Test
    void aServerOfOursThatIsNotConnectedGetsNothingAndTheRegistrationStays() {
        enable("push.example.com", "fpush", "pushModule=monal");
        ann.away.add("push.example.com");
        push.message("ann", message("1", "hello"));
        assertEquals(List.of(), ann.pushes);
        assertEquals(List.of("fpush"), ann.nodes());
    }

    @Test
    void ourAppsRegistrationIsKeptAndNotShownToWhoeverHasTheName() {
        enable("push.example.com", "ours", "apushMuted=bob@example.com");
        enable("push.elsewhere.example", "foreign", "apushMuted=bob@example.com", "pushModule=m");
        push.message("ann", message("1", "hello"));
        assertEquals(List.of("foreign"), ann.pushes.stream().map(Fakes.Push::node).toList());
        assertEquals(List.of("foreign", "ours"), ann.nodes());
    }

    @Test
    void withOurPushServiceAPlainRegistrationAtItIsRefusedAsBefore() {
        Fakes other = new Fakes();
        assertNotNull(other.decider.enable("ann", "phone", "push.example.com", "fpush", null));
    }
}
