/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import im.another.openfire.server.push.Seats.Seat;
import im.another.openfire.server.push.Server.Device;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.function.BiConsumer;

import static im.another.openfire.server.push.Fakes.ANN;
import static im.another.openfire.server.push.Fakes.ROOM;
import static im.another.openfire.server.push.Fakes.body;
import static im.another.openfire.server.push.Fakes.event;
import static im.another.openfire.server.push.Fakes.stanza;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Openfire's own rooms and a phone whose session is gone. */
class SeatsTest {
    private static final Seat PHONE = new Seat("ann", "phone");

    /** The table: "username/resource room". */
    private final Set<String> rows = new HashSet<>();
    private final List<Set<Seat>> given = new ArrayList<>();
    private final Set<String> registered = new HashSet<>(List.of("ann/phone"));
    private Seats seats;
    private Fakes ann;

    private final Seats.Table table = new Seats.Table() {
        @Override
        public void read(BiConsumer<Seat, String> found) {
            rows.forEach(r -> found.accept(new Seat(r.split("[/ ]")[0], r.split("[/ ]")[1]), r.split(" ")[1]));
        }

        @Override
        public void add(Seat s, String room) {
            rows.add(s.username() + "/" + s.resource() + " " + room);
        }

        @Override
        public void remove(Seat s) {
            rows.removeIf(r -> r.startsWith(s.username() + "/" + s.resource() + " "));
        }

        @Override
        public void remove(String room) {
            rows.removeIf(r -> r.endsWith(" " + room));
        }
    };

    @BeforeEach
    void start() throws Exception {
        seats = new Seats(table, u -> registered.stream().anyMatch(r -> r.startsWith(u + "/")),
            (u, r) -> registered.contains(u + "/" + r), (u, task) -> task.run(), (of, m) -> given.add(of));
        seats.open();
        ann = new Fakes();
        ann.enable("phone", "tok");
        ann.sits.add(ROOM);
    }

    private void comesIn(String resource) {
        seats.occupantJoined(new JID(ROOM + "/ann"), new JID("ann@example.com/" + resource), "ann");
    }

    private void spoken() {
        seats.messageReceived(new JID(ROOM), new JID("bob@example.com/x"), "bob",
            new Message(stanza(ROOM + "/bob", null, "groupchat", "m1", body("hi"))));
    }

    @Test
    void aDeviceWithARegistrationKeepsItsSeatOverARestart() throws Exception {
        comesIn("phone");
        comesIn("laptop");
        seats.occupantLeft(new JID(ROOM + "/ann"), new JID("ann@example.com/phone"), "ann");
        spoken();
        assertEquals(List.of(Set.of(PHONE)), given);
        start();
        spoken();
        assertEquals(List.of(Set.of(PHONE), Set.of(PHONE)), given);
    }

    @Test
    void theSeatGoesWithTheRegistrationTheAccountAndTheRoom() {
        for (Runnable end : List.<Runnable>of(() -> seats.leave(PHONE), () -> seats.leave("ann"),
            () -> seats.roomDestroyed(1, new JID(ROOM)))) {
            comesIn("phone");
            assertEquals(1, rows.size());
            end.run();
            assertEquals(Set.of(), rows);
            spoken();
            assertEquals(List.of(), given);
        }
    }

    @Test
    void aDeviceHasSoManySeats() {
        for (int i = 0; i < Seats.ROOMS_MAX + 5; i++) {
            seats.take(PHONE, "r" + i + "@conference.example.com");
        }
        assertEquals(Seats.ROOMS_MAX, rows.size());
    }

    // ---- what the phone gets --------------------------------------------------

    private void inRoom(String nick, String id, String inner) {
        ann.decider.inRoom("ann", Set.of("phone"), event(stanza(ROOM + "/" + nick, null, "groupchat", id, inner), ann.now));
    }

    @Test
    void aPhoneWithNoSessionIsPushedForItsRoom() {
        inRoom("bob", "r1", body("hi"));
        assertEquals(List.of("tok message " + ROOM + " 1"), ann.pushed());
        ann.pass(30_000);
        inRoom("other", "r2", body("mine") + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-ann'/>");
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void oneThatIsConnectedOrHeldIsNot() {
        for (Device d : List.of(Device.ACTIVE, Device.HELD, Device.AWAY)) { // the room itself writes to it
            ann.devices.put("phone", d);
            inRoom("bob", "d" + d, body("hi"));
        }
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void notForARoomTheUserIsNoLongerOf() {
        inRoom("bob", "r1", body("hi"));
        assertEquals(1, ann.pushed().size());
        ann.sits.clear();
        ann.pass(Decider.SEATED_FOR + 1_000);
        inRoom("bob", "r2", body("hi"));
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void theRegistrationsRulesHold() {
        ann.enable("phone", "tok", "apushMentionsOnly=" + ROOM + " ann", "apushSealed=1");
        inRoom("bob", "r1", body("hi"));
        assertEquals(List.of(), ann.pushed());
        inRoom("bob", "r2", body("hi") + "<mention xmlns='urn:xmpp:mentions:0' occupantid='occupant-ann'/>");
        assertEquals(1, ann.pushed().size());
        inRoom("bob", "r3", body("x") + "<encrypted xmlns='urn:xmpp:omemo:2'/><mention xmlns='https://ns.another.im/hints/0' any='1'/>");
        assertEquals("sealed", ann.only().getString("kind"));
        ann.blocked.add(ROOM);
        inRoom("bob", "r4", body("hi") + "<mention xmlns='urn:xmpp:mentions:0' occupantid='occupant-ann'/>");
        assertTrue(ann.pushed().isEmpty());
    }

    @Test
    void oneMessageBothWaysIsOnePush() {
        String id = "<stanza-id xmlns='urn:xmpp:sid:0' id='a1' by='" + ROOM + "'/>";
        inRoom("bob", "r1", body("hi") + id);
        ann.decider.queued("ann", "phone", event(stanza(ROOM + "/bob", ANN + "/phone", "groupchat", "r1", body("hi") + id), ann.now), true);
        assertEquals(1, ann.pushed().size());
    }
}
