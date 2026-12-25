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

import java.sql.SQLException;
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
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Openfire's own rooms and a phone whose session is gone. */
class SeatsTest {
    private static final Seat PHONE = new Seat("ann", "phone");

    /** The table: "username/resource room". */
    private final Set<String> rows = new HashSet<>();
    private final List<Set<Seat>> given = new ArrayList<>();
    private final Set<String> registered = new HashSet<>(List.of("ann/phone"));
    private Seats seats;
    private boolean down;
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
        public void remove(String username, String room) throws SQLException {
            if (down) {
                throw new SQLException("away", "08006");
            }
            rows.removeIf(r -> r.startsWith(username + "/") && r.endsWith(" " + room));
        }

        @Override
        public void remove(String room) {
            rows.removeIf(r -> r.endsWith(" " + room));
        }
    };

    @BeforeEach
    void start() throws Exception {
        seats = new Seats(table, u -> registered.stream().anyMatch(r -> r.startsWith(u + "/")),
            (u, r) -> registered.contains(u + "/" + r), (u, task) -> task.run(), (of, m) -> given.add(Set.copyOf(of)));
        seats.open();
        ann = new Fakes();
        ann.enable("phone", "tok");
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
    void oneTheRoomWritesToIsNot() {
        ann.present.put(ROOM, Set.of("ann/phone"));
        for (Device d : List.of(Device.ACTIVE, Device.HELD, Device.AWAY)) {
            ann.devices.put("phone", d);
            inRoom("bob", "d" + d, body("hi"));
        }
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void oneWhoseSessionSleepsAndIsNotInTheRoomIs() {
        ann.present.put(ROOM, Set.of("ann/laptop"));
        for (Device d : List.of(Device.HELD, Device.AWAY)) {
            ann.devices.put("phone", d);
            inRoom("bob", "d" + d, body("hi") + "<mention xmlns='urn:xmpp:mentions:0' occupantid='occupant-ann'/>");
            assertEquals(1, ann.pushed().size());
            ann.pass(30_000);
        }
        ann.enable("phone", "tok", "apushMentionsOnly=" + ROOM + " ann", "apushSealed=1");
        inRoom("bob", "s1", body("x") + "<encrypted xmlns='urn:xmpp:omemo:2'/><mention xmlns='https://ns.another.im/hints/0' any='1'/>");
        assertEquals("sealed", ann.only().getString("kind"));
        ann.devices.put("phone", Device.ACTIVE); // the app is up, and comes in
        inRoom("bob", "s2", body("hi") + "<mention xmlns='urn:xmpp:mentions:0' occupantid='occupant-ann'/>");
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void notForARoomTheUserLeftForGood() {
        for (Server.Bookmark b : List.of(Server.Bookmark.NONE, Server.Bookmark.KEPT)) {
            ann.marks.put(ROOM, Server.Bookmark.ENTERED);
            ann.decider.bookmarked("ann");
            inRoom("bob", "r1" + b, body("hi"));
            assertEquals(1, ann.pushed().size());
            ann.marks.put(ROOM, b);
            ann.decider.bookmarked("ann"); // else within a minute
            ann.pass(30_000);
            inRoom("bob", "r2" + b, body("hi"));
            assertEquals(List.of(), ann.pushed());
            assertEquals(List.of("ann " + ROOM), ann.unseated);
            ann.unseated.clear();
        }
    }

    @Test
    void notForARoomTheUserIsShutOutOf() {
        inRoom("bob", "r1", body("hi"));
        assertEquals(1, ann.pushed().size());
        inRoom("bob", "r2", body("hi")); // waits for the chat's window
        ann.shut.add(ROOM);
        ann.pass(30_000);
        inRoom("bob", "r3", body("hi"));
        assertEquals(List.of(), ann.pushed());
        assertEquals(List.of("ann " + ROOM), ann.unseated);
    }

    @Test
    void bookmarksThatCannotBeReadTakeNoSeat() {
        ann.marks.put(ROOM, Server.Bookmark.UNKNOWN);
        inRoom("bob", "r1", body("hi"));
        assertEquals(List.of(), ann.pushed());
        assertEquals(List.of(), ann.unseated);
        ann.marks.clear();
        ann.pass(6_000);
        inRoom("bob", "r2", body("hi"));
        assertEquals(1, ann.pushed().size());
    }

    @Test
    void theSeatGoesWhenTheUserIsNoLongerOfTheRoomUnlessTheDatabaseIsAway() {
        comesIn("phone");
        down = true;
        seats.leave("ann", ROOM);
        spoken();
        assertEquals(List.of(Set.of(PHONE)), given);
        down = false;
        seats.leave("ann", ROOM);
        assertEquals(Set.of(), rows);
        given.clear();
        spoken();
        assertEquals(List.of(), given);
        comesIn("phone");
        assertEquals(1, rows.size());
    }

    @Test
    void anotherClientsRegistrationIsNotPushedForIt() {
        ann = new Fakes();
        assertNull(ann.decider.enable("ann", "phone", "other.example.com", "n", null));
        inRoom("bob", "r1", body("hi"));
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void noDatabaseIsAskedForWhatSaysNothingToTheDevice() {
        ann.enable("phone", "tok", "apushMentionsOnly=" + ROOM + " ann", "apushSealed=1", "apushMuted=quiet@conference.example.com");
        String encrypted = body("x") + "<encrypted xmlns='urn:xmpp:omemo:2'/>";
        inRoom("bob", "r1", body("hi"));
        inRoom("bob", "r2", encrypted + "<mention xmlns='https://ns.another.im/hints/0' any='0'/>");
        ann.decider.inRoom("ann", Set.of("phone"),
            event(stanza("quiet@conference.example.com/bob", null, "groupchat", "r3", body("hi")), ann.now));
        assertEquals(List.of(), ann.queries);
        for (int i = 0; i < 5; i++) {
            inRoom("bob", "s" + i, encrypted + "<mention xmlns='https://ns.another.im/hints/0' any='1'/>");
        }
        assertEquals(5, ann.pushed().size());
        assertEquals(List.of("bookmark", "blocks"), ann.queries);
    }

    // ---- the desktop is in the room (CASES.md, 8) ----------------------------------

    private void stands(String room, String id, String nick, String inner) {
        ann.decider.stands("ann", event(stanza(room + "/" + nick, ANN + "/laptop", "groupchat", id, inner), ann.now()));
    }

    private static final String SEALED = body("x") + "<encrypted xmlns='urn:xmpp:omemo:2'/>";
    private static final String NAMES = "<mention xmlns='urn:xmpp:mentions:0' occupantid='occupant-ann'/>";
    private static final String ANY = "<mention xmlns='https://ns.another.im/hints/0' any='%s'/>";

    /** What a line comes to at a fresh phone, both ways it is seen: by the room, and at the desktop that stands there. */
    private String comesTo(String inner, String... fields) {
        ann = new Fakes();
        ann.enable("phone", "tok", fields);
        ann.devices.put("laptop", Device.ACTIVE);
        ann.present.put(ROOM, Set.of("ann/laptop"));
        stands(ROOM, "l1", "bob", inner);
        inRoom("bob", "l1", inner);
        stands(ROOM, "l1", "bob", inner);
        ann.pass(100_000);
        return ann.pushes.isEmpty() ? "none" : ann.pushes.stream().map(p -> p.kind() + (p.summary().optBoolean("mention") ? " mention" : "")
            + (p.summary().has("any") ? " " + p.summary().getBoolean("any") : "")).collect(java.util.stream.Collectors.joining(", "));
    }

    @Test
    void aDesktopThatStandsInTheRoomSilencesNothing() {
        String[] all = {"apushSealed=1"};
        String[] mentions = {"apushSealed=1", "apushMentionsOnly=" + ROOM + " ann"};
        String[] none = {"apushSealed=1", "apushMuted=" + ROOM};
        for (String[] c : new String[][] {
            {body("hi"), "message", "none", "none"},
            {body("hi") + NAMES, "message mention", "message mention", "none"},
            {SEALED + ANY.formatted(1), "message", "sealed true", "none"},
            {SEALED + ANY.formatted(0), "message", "none", "none"},
            {SEALED, "message", "sealed false", "none"}}) {
            assertEquals(List.of(c[1], c[2], c[3]), List.of(comesTo(c[0], all), comesTo(c[0], mentions), comesTo(c[0], none)), c[0]);
        }
    }

    @Test
    void oneThatIsUsedDoes() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", ROOM, "<composing xmlns='http://jabber.org/protocol/chatstates'/>");
        stands(ROOM, "l1", "bob", body("hi"));
        ann.pass(119_000);
        assertEquals(List.of(), ann.pushed());
        ann.pass(2_000);
        assertEquals(List.of("tok message " + ROOM + " 1"), ann.pushed());
        ann.sends("laptop", ROOM, "<composing xmlns='http://jabber.org/protocol/chatstates'/>");
        ann.pass(1_000);
        stands(ROOM, "l2", "bob", body("hi"));
        ann.pass(1_000);
        ann.reads("laptop", ROOM);
        ann.pass(200_000);
        assertEquals(List.of(), ann.pushed());
        stands(ROOM, "l3", "bob", body("hi"));
        assertEquals(1, ann.pushed().size());
        ann.pass(30_000);
        ann.sends("laptop", ROOM, "<composing xmlns='http://jabber.org/protocol/chatstates'/>");
        ann.devices.put("laptop", Device.HELD); // its connection is gone
        stands(ROOM, "l4", "bob", body("hi"));
        assertEquals(1, ann.pushed().size());
    }

    @Test
    void whatWaitsIsNotLostWhenTheDesktopSignsOut() {
        for (Object[] c : new Object[][] {{Server.Bookmark.KEPT, "", 1}, {Server.Bookmark.NONE, ROOM + " ann", 1},
            {Server.Bookmark.NONE, "", 0}}) {
            ann = new Fakes();
            ann.enable("phone", "tok", "apushQuiet=" + c[1]);
            ann.marks.put(ROOM, Server.Bookmark.KEPT);
            ann.devices.put("laptop", Device.ACTIVE);
            ann.present.put(ROOM, Set.of("ann/laptop"));
            ann.sends("laptop", ROOM, "<composing xmlns='http://jabber.org/protocol/chatstates'/>");
            stands(ROOM, "l1", "bob", body("hi"));
            ann.marks.put(ROOM, (Server.Bookmark) c[0]);
            ann.decider.bookmarked("ann");
            ann.devices.put("laptop", Device.NONE);
            ann.present.clear();
            ann.pass(2_000);
            assertEquals(c[2], ann.pushed().size(), c[0] + " " + c[1]);
        }
    }

    @Test
    void ourOwnLineAndOldOnesRingNothing() {
        ann.devices.put("laptop", Device.ACTIVE);
        Activity a = Activity.of(stanza(null, ROOM, "groupchat", "mine", body("mine")), ANN);
        ann.decider.active("ann", "laptop", a);
        ann.pass(300_000);
        stands(ROOM, "mine", "whoever", body("mine"));
        stands(ROOM, "l1", "other", body("mine") + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-ann'/>");
        stands(ROOM, "l2", "bob", body("old") + "<delay xmlns='urn:xmpp:delay' from='" + ROOM + "' stamp='2023-11-14T21:13:20Z'/>");
        String person = body("old") + "<delay xmlns='urn:xmpp:delay' from='bob@example.com/x' stamp='2023-11-14T21:13:20Z'/>";
        ann.decider.enters("ann", ROOM); // Openfire's history where everybody may see who is who
        stands(ROOM, "p1", "bob", person);
        assertEquals(List.of(), ann.pushed());
        stands(ROOM, "p3", "bob", person.replace(" from='bob@example.com/x'", "")); // a room's that names nobody
        stands(ROOM, "p4", "bob", person.replace("bob@example.com/x", "conference.elsewhere.example"));
        assertEquals(List.of(), ann.pushed());
        ann.pass(61_000);
        stands(ROOM, "p2", "bob", person); // dated by its author, written offline
        assertEquals(1, ann.pushed().size());
        ann.pass(30_000);
        ann.enable("phone", "tok", "apushQuiet=" + ROOM + " annie");
        stands(ROOM, "l3", "annie", body("mine"));
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void ourOwnLineRingsNoPhoneWhoseSessionSleeps() {
        ann.devices.put("laptop", Device.ACTIVE);
        for (Device d : List.of(Device.HELD, Device.AWAY)) {
            ann.devices.put("phone", d);
            for (String occupant : List.of("", "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-ann'/>")) {
                String id = "mine" + d + occupant.length();
                ann.decider.active("ann", "laptop", Activity.of(stanza(null, ROOM, "groupchat", id, body("mine")), ANN));
                Event e = event(stanza(ROOM + "/desk", ANN + "/phone", "groupchat", id, body("mine") + occupant), ann.now());
                ann.decider.queued("ann", "phone", e, d == Device.HELD);
                ann.pass(200_000); // past the grace period too
                ann.devices.put("phone", Device.NONE); // the session ends, and what it held is routed again
                ann.decider.stands("ann", e);
                ann.devices.put("phone", d);
            }
        }
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void aNickThatIsSomebodyElsesIsNotOurs() {
        for (String[] fields : new String[][] {{"apushQuiet=" + ROOM + " ann"}, {"apushMentionsOnly=" + ROOM + " ann", "apushSealed=1"}}) {
            ann = new Fakes();
            ann.enable("phone", "tok", fields);
            String other = "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-bob'/>";
            stands(ROOM, "l1", "ann", body("hi") + NAMES + other); // refused us, or left by us
            assertEquals(1, ann.pushed().size());
            stands(ROOM, "l2", "annie", body("hi") + NAMES + other.replace("bob", "ann")); // ours, whatever the nick
            assertEquals(List.of(), ann.pushed());
        }
        stands(ROOM, "l3", "ann", SEALED + ANY.formatted(1) + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-bob'/>");
        assertEquals("sealed", ann.only().getString("kind"));
    }

    private static org.xmpp.packet.Presence self(String room, String nick, String type, String more) {
        return new org.xmpp.packet.Presence(Fakes.parse("<presence from='" + room + "/" + nick + "' to='" + ANN + "/laptop'" + type
            + "><x xmlns='http://jabber.org/protocol/muc#user'><status code='110'/></x>" + more + "</presence>"));
    }

    @Test
    void whoWeAreInARoomElsewhereTheRoomSays() {
        String away = "talk@rooms.elsewhere.example";
        ann.enable("phone", "tok", "apushQuiet=" + away + " ann");
        ann.told.told("ann", "laptop", self(away, "ann2", "", ""), ann.now()); // ann was refused: she is bob's
        stands(away, "l1", "ann", body("hi"));
        assertEquals(1, ann.pushed().size());
        ann.pass(30_000);
        stands(away, "l2", "ann2", body("mine"));
        ann.devices.put("phone", Device.HELD);
        ann.decider.queued("ann", "phone", event(stanza(away + "/ann2", ANN + "/phone", "groupchat", "l3", body("mine")), ann.now()), true);
        ann.devices.put("phone", Device.NONE);
        ann.pass(200_000);
        assertEquals(List.of(), ann.pushed());
        ann.told.told("ann", "laptop", self(away, "ann2", " type='unavailable'", ""), ann.now());
        ann.told.told("ann", "laptop", self(away, "ann3", "", "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='o9'/>"), ann.now());
        stands(away, "l4", "ann2", body("hi") + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='o1'/>");
        assertEquals(1, ann.pushed().size());
        ann.pass(30_000);
        stands(away, "l5", "whoever", body("mine") + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='o9'/>");
        assertEquals(List.of(), ann.pushed());
        ann.told.told("ann", "laptop", self(away, "ann3", " type='unavailable'", ""), ann.now());
        assertNull(ann.told.nicks(away, "ann", ann.now()));
    }

    private void wrapped(String id, long keptMs) {
        String delay = keptMs == 0 ? "" : "<delay xmlns='urn:xmpp:delay' from='example.com' stamp='"
            + java.time.Instant.ofEpochMilli(ann.now - keptMs) + "'/>";
        ann.decider.arrived("ann", event(stanza(Fakes.MUX_ROOM, ANN, "normal", "w" + id,
            "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='i'>"
            + "<message xmlns='jabber:client' type='groupchat' id='" + id + "' from='" + Fakes.MUX_ROOM + "/bob'>" + body("hi")
            + "</message></item></items></event>" + delay), ann.now()));
    }

    @Test
    void lastNightsRoomsThatWereKeptForADesktopRingNothing() {
        wrapped("m1", 8 * 3_600_000);
        assertEquals(List.of(), ann.pushed());
        wrapped("m2", 10_000); // a session ended a moment ago with it
        assertEquals(1, ann.pushed().size());
        ann.pass(30_000);
        ann.reads("laptop", Fakes.MUX_ROOM);
        wrapped("m3", 10_000); // read since
        assertEquals(List.of(), ann.pushed());
        wrapped("m4", 0);
        assertEquals(1, ann.pushed().size());
    }

    @Test
    void aPhoneThatIsThereIsNotPushedWhetherItHasEnabledOrResumedYet() {
        ann.devices.put("phone", Device.HELD); // its queue decides
        stands(ROOM, "l1", "bob", body("hi"));
        ann.devices.put("phone", Device.ACTIVE); // resumed; or signed in anew at the same resource, no enable yet
        stands(ROOM, "l2", "bob", body("hi"));
        inRoom("bob", "l2", body("hi"));
        wrapped("l3", 0);
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void whatIsKnownOfRoomsIsBounded() {
        for (int i = 0; i < 20_100; i++) {
            ann.told.told("ann", "laptop", self("r" + i + "@rooms.elsewhere.example", "ann", "", ""), ann.now());
        }
        assertNull(ann.told.nicks("r0@rooms.elsewhere.example", "ann", ann.now()));
        for (int i = 0; i < 200; i++) {
            ann.told.told("ann", "d" + i, self("r20000@rooms.elsewhere.example", "n" + i, "", ""), ann.now());
        }
        assertEquals(100, ann.told.nicks("r20000@rooms.elsewhere.example", "ann", ann.now()).size());
        assertNull(ann.told.nicks("r20000@rooms.elsewhere.example", "ann", ann.now() + 86_400_001));
    }

    @Test
    void aLineRightAfterTheTypingIsNotTooOldAtTheEndOfTheGracePeriod() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.now += 100; // between two ticks
        ann.sends("laptop", ROOM, "<composing xmlns='http://jabber.org/protocol/chatstates'/>");
        ann.now += 20;
        stands(ROOM, "l1", "bob", body("hi"));
        ann.now += 30;
        ann.decider.tick();
        ann.pass(121_000);
        assertEquals(1, ann.pushed().size());
    }

    @Test
    void aLineWithNoNameRingsOnceForTwoDesktops() {
        for (int i = 0; i < 4; i++) {
            ann.decider.stands("ann", event(stanza(ROOM + "/bob", ANN + "/desk" + i, "groupchat", null, body("ok")), ann.now()));
            ann.now += 700;
        }
        ann.pass(60_000);
        assertEquals(1, ann.pushed().size());
        stands(ROOM, "l2", "bob", body("ok"));
        ann.pass(30_000);
        ann.decider.stands("ann", event(stanza(ROOM + "/bob", ANN + "/desk1", "groupchat", null, body("ok")), ann.now()));
        assertEquals(2, ann.pushed().size()); // said again
    }

    @Test
    void aForgedDelayOfThisServersMakesNoLineNewAgain() {
        String forged = body("hi") + "<delay xmlns='urn:xmpp:delay' from='example.com' stamp='2033-11-14T21:13:20Z'/>";
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", ROOM, "<composing xmlns='http://jabber.org/protocol/chatstates'/>");
        stands(ROOM, "f1", "bob", forged); // waits for the grace period
        ann.pass(1_000);
        ann.reads("laptop", ROOM);
        ann.pass(200_000);
        assertEquals(List.of(), ann.pushed());
        ann.devices.put("phone", Device.HELD);
        Event queued = event(stanza(ROOM + "/bob", ANN + "/phone", "groupchat", "f2", forged), ann.now());
        ann.pass(1_000);
        ann.reads("laptop", ROOM);
        ann.pass(1_000);
        ann.decider.queued("ann", "phone", queued, true);
        ann.devices.put("phone", Device.NONE);
        ann.pass(200_000);
        stands(ROOM, "f2", "bob", forged); // routed again, read as of now
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void aRoomTheAppDoesNotKnowDoesNotStartToRing() {
        String large = "large@conference.elsewhere.example";
        ann.marks.put(large, Server.Bookmark.NONE);
        stands(large, "l1", "bob", body("hi"));
        assertEquals(List.of(), ann.pushed());
        ann.enable("phone", "tok", "apushQuiet=" + large + " ann");
        stands(large, "l2", "bob", body("hi"));
        assertEquals(1, ann.pushed().size());
        ann.enable("phone", "tok");
        ann.marks.put(large, Server.Bookmark.KEPT);
        ann.pass(30_000);
        stands(large, "l3", "bob", body("hi"));
        assertEquals(1, ann.pushed().size());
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
        ann.pass(Decider.MARKED_FOR);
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
