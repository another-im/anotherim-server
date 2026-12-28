/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.jivesoftware.openfire.session.LocalClientSession;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;

import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

import static im.another.openfire.server.push.Fakes.ANN;
import static im.another.openfire.server.push.Fakes.body;
import static im.another.openfire.server.push.Fakes.stanza;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

/** What Openfire's threads hand over. */
class TapsTest {
    @Test
    void aSleepingSessionsPresencesAndIqsCostItNoPush() throws Exception {
        Fakes ann = new Fakes();
        ann.enable("phone", "tok");
        ann.devices.put("phone", Server.Device.HELD);
        OpenfireServer server = mock(OpenfireServer.class);
        when(server.notRooms()).thenReturn(d -> d.equals("example.com"));
        when(server.domain()).thenReturn("example.com");
        when(server.now()).thenReturn(ann.now());
        when(server.wall()).thenReturn(ann.wall());
        RegistrationStore store = mock(RegistrationStore.class);
        when(store.knows(anyString())).thenReturn(true);
        LocalClientSession session = mock(LocalClientSession.class);
        when(session.getAddress()).thenReturn(new JID(ANN + "/phone"));
        when(session.isDetached()).thenReturn(true);
        Lanes lanes = new Lanes(() -> ann.decider, () -> Settings.DEFAULTS);
        Taps taps = new Taps(server, store, lanes);

        IQ empty = new IQ(IQ.Type.result, "r1");
        IQ query = new IQ(IQ.Type.get, "g1");
        query.setChildElement("query", "jabber:iq:version");
        Presence plain = new Presence();
        Presence room = new Presence(Fakes.parse("<presence from='" + Fakes.ROOM + "/ann'><x xmlns='http://jabber.org/protocol/muc#user'>"
            + "<status code='110'/></x></presence>"));
        for (Packet p : List.of(plain, room, empty, query)) {
            taps.interceptPacket(p, session, false, false);
            taps.interceptPacket(p, session, false, true);
        }
        taps.interceptPacket(new Message(stanza("bob@example.com/x", ANN + "/phone", "chat", "m1", body("hi"))), session, false, true);
        CountDownLatch done = new CountDownLatch(1);
        lanes.submit("ann", d -> done.countDown());
        assertTrue(done.await(5, TimeUnit.SECONDS));
        assertEquals(List.of("tok message bob@example.com 1"), ann.pushed());
        lanes.stop();
    }

    @Test
    void whatAGatewaySendsInHerNameIsReadHereAndHoldsNothing() throws Exception {
        Fakes ann = new Fakes();
        ann.enable("phone", "tok", "apushRead=1");
        ann.devices.put("laptop", Server.Device.ACTIVE);
        OpenfireServer server = mock(OpenfireServer.class);
        when(server.notRooms()).thenReturn(d -> d.equals("example.com"));
        when(server.domain()).thenReturn("example.com");
        RegistrationStore store = mock(RegistrationStore.class);
        when(store.knows("ann")).thenReturn(true);
        Lanes lanes = new Lanes(() -> ann.decider, () -> Settings.DEFAULTS);
        Taps taps = new Taps(server, store, lanes);
        String marker = "<displayed xmlns='urn:xmpp:chat-markers:0' id='x'/>";
        String reaction = "<reactions xmlns='urn:xmpp:reactions:0' id='x'><reaction>+</reaction></reactions>";
        for (String said : List.of(body("hi"), marker, reaction)) {
            ann.comes("dora@tg.example/r");
            ann.pushed();
            taps.interceptPacket(new Message(stanza(ANN, "dora@tg.example", "chat", "m", said)), null, true, false);
            settled(lanes);
            assertEquals(said.equals(reaction) ? List.of() : List.of("tok read dora@tg.example"), ann.pushed(), said);
            ann.pass(25_000);
            ann.comes("dora@tg.example/r");
            assertEquals(List.of("tok message dora@tg.example " + (said.equals(reaction) ? 2 : 1)), ann.pushed(), "told at once: " + said);
            ann.now += 200_000;
            ann.reads("laptop", "dora@tg.example");
            ann.now += 200_000;
            ann.pushed();
        }
        ann.comes("dora@tg.example/r");
        ann.pushed();
        // nobody of ours, or a client that is not logged in here
        for (String from : List.of("ann@elsewhere.example", ANN + "/x", "example.com", "bob@example.com")) {
            taps.interceptPacket(new Message(stanza(from, "dora@tg.example", "chat", "m", marker)), null, true, false);
        }
        settled(lanes);
        assertEquals(List.of(), ann.pushed());
        lanes.stop();
    }

    private static void settled(Lanes lanes) throws Exception {
        CountDownLatch done = new CountDownLatch(1);
        lanes.submit("ann", d -> done.countDown());
        assertTrue(done.await(5, TimeUnit.SECONDS));
    }
}
