/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.Message;
import org.xmpp.packet.PacketError;

import java.util.ArrayList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

/** Push without our push service: the pushnotification plugin's defaults, and no registration lost. */
class StockPushTest {
    private final Fakes ann = new Fakes();
    private final List<IQ> refused = new ArrayList<>();
    private final StockPush push = new StockPush(ann, ann, (user, task) -> task.run(), refused::add, true);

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
    void anEncryptedMessageWithoutATextIsPushedWithTheSameWords() {
        enable("push.elsewhere.example", "tok");
        for (String[] e : new String[][] {{"encrypted", "eu.siacs.conversations.axolotl"}, {"encrypted", "urn:xmpp:omemo:2"}, {"openpgp", "urn:xmpp:openpgp:0"}, {"x", "jabber:x:encrypted"}}) {
            Message m = message("e", null);
            m.addChildElement(e[0], e[1]);
            push.message("ann", m);
        }
        assertEquals(4, ann.pushes.size());
        assertEquals(StockPush.summary().asXML(), ann.pushes.get(3).xml());

        Message composing = message("c", null);
        composing.addChildElement("composing", "http://jabber.org/protocol/chatstates");
        push.message("ann", composing);
        Message headline = message("h", null);
        headline.setType(Message.Type.headline);
        headline.addChildElement("encrypted", "urn:xmpp:omemo:2");
        push.message("ann", headline);
        assertEquals(4, ann.pushes.size());
    }

    @Test
    void anotherServerIsRefusedAtPushAndNobodyElse() throws Exception {
        for (String from : List.of("elsewhere.example", "eve@elsewhere.example/x", "notexample.com")) {
            IQ iq = iq(from, "push.example.com");
            assertThrows(PacketRejectedException.class, () -> push.interceptPacket(iq, null, true, false), from);
        }
        assertEquals(3, refused.size());
        assertEquals("elsewhere.example", refused.get(0).getTo().toString());
        assertEquals(PacketError.Condition.service_unavailable, refused.get(0).getError().getCondition());
        for (String from : List.of("example.com", "ann@example.com/phone", "mux.example.com")) {
            push.interceptPacket(iq(from, "push.example.com"), null, true, false);
        }
        push.interceptPacket(iq("elsewhere.example", "example.com"), null, true, false);
        push.interceptPacket(iq("push.example.com", "elsewhere.example"), null, true, false);
        // open to all on purpose
        new StockPush(ann, ann, (user, task) -> task.run(), refused::add, false)
            .interceptPacket(iq("elsewhere.example", "push.example.com"), null, true, false);
        assertEquals(3, refused.size());
    }

    private static IQ iq(String from, String to) {
        IQ iq = new IQ(IQ.Type.set);
        iq.setFrom(from);
        iq.setTo(to);
        iq.setChildElement("pubsub", Xml.PUBSUB);
        return iq;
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
