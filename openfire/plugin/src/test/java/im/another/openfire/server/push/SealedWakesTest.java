/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import im.another.openfire.server.push.Fakes.Push;
import im.another.openfire.server.push.Server.Device;
import org.json.JSONObject;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.Set;

import static im.another.openfire.server.push.Fakes.ANN;
import static im.another.openfire.server.push.Fakes.MUX_ROOM;
import static im.another.openfire.server.push.Fakes.PUSH;
import static im.another.openfire.server.push.Fakes.ROOM;
import static im.another.openfire.server.push.Fakes.body;
import static im.another.openfire.server.push.Fakes.event;
import static im.another.openfire.server.push.Fakes.stanza;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The sealed wake, by the cases every server's module takes (round-notes/sealed-wake/CASES.md; the sections are its). */
class SealedWakesTest {
    private static final String OMEMO2 = "<encrypted xmlns='urn:xmpp:omemo:2'/>" + body("encrypted");
    private static final String OMEMO03 =
        "<encrypted xmlns='eu.siacs.conversations.axolotl'><header/><payload>x</payload></encrypted>";
    private static final String MEGOLM =
        "<event xmlns='https://ns.another.im/megolm/0' type='m.room.encrypted'/>" + body("encrypted");
    private static final String EDIT = "<replace xmlns='urn:xmpp:message-correct:0' id='m0'/>";
    private static final long OURS = 365_000;
    private static final long OTHERS = 725_000;

    private Fakes ann;
    private int ids;

    @BeforeEach
    void ann() {
        ann = new Fakes();
        ann.enable("phone", "tok", "apushSealed=1", "apushMentionsOnly=" + ROOM + " ann");
    }

    private static String sign(String any) {
        return "<mention xmlns='https://ns.another.im/hints/0' any='" + any + "'/>";
    }

    private void line(String room, String nick, String inner) {
        Event e = event(stanza(room + "/" + nick, ANN, "groupchat", "g" + ++ids, inner), ann.now);
        if (e != null) {
            ann.decider.arrived("ann", e);
        }
    }

    private void line(String inner) {
        line(ROOM, "bob", inner);
    }

    /** What went out: "signed ID", "unknown ID", or another push's kind. */
    private List<String> went() {
        List<String> said = ann.pushes.stream().map(p -> !p.kind().equals("sealed") ? p.kind()
            : (p.summary().getBoolean("any") ? "signed " : "unknown ") + p.summary().getString("id")).toList();
        ann.pushes.clear();
        return said;
    }

    /** What one message in the room comes to at a fresh registration. */
    private String result(String nick, String inner, String... fields) {
        ann = new Fakes();
        String[] all = new String[fields.length + 1];
        System.arraycopy(fields, 0, all, 1, fields.length);
        all[0] = "apushMentionsOnly=" + ROOM + " ann";
        ann.enable("phone", "tok", all);
        ids = 0;
        line(ROOM, nick, inner);
        List<String> went = went();
        return went.isEmpty() ? "none" : went.get(0).replace(" g1", "");
    }

    private String result(String inner) {
        return result("bob", inner, "apushSealed=1");
    }

    // ---- 1. what a message is -----------------------------------------------

    @Test
    void theMessagesAndTheSign() {
        String ours = "<mention xmlns='urn:xmpp:mentions:0' jid='" + ANN + "'/>";
        String receipt = "<received xmlns='urn:xmpp:receipts' id='x'/>";
        Map<String, List<String>> cases = Map.ofEntries(
            Map.entry(OMEMO2, List.of("unknown", "signed", "none")),
            Map.entry(OMEMO03, List.of("unknown", "signed", "none")),
            Map.entry(OMEMO03 + body("no OMEMO?"), List.of("unknown", "signed", "none")),
            Map.entry(MEGOLM, List.of("unknown", "signed", "none")),
            Map.entry("<encrypted xmlns='urn:xmpp:omemo:2'/>", List.of("none", "none", "none")),
            Map.entry("<event xmlns='https://ns.another.im/megolm/0' type='m.room.encrypted'/>", List.of("none", "none", "none")),
            Map.entry("<encrypted xmlns='eu.siacs.conversations.axolotl'><header/></encrypted>" + body("x"), List.of("none", "none", "none")),
            Map.entry("<openpgp xmlns='urn:xmpp:openpgp:0'>x</openpgp>" + body("x"), List.of("none", "none", "none")),
            Map.entry(body("in the clear"), List.of("none", "none", "none")),
            Map.entry(body("ann: hi") + ours, List.of("message", "message", "message")),
            Map.entry(OMEMO2 + ours, List.of("message", "message", "message")),
            Map.entry(receipt, List.of("none", "none", "none")),
            Map.entry(OMEMO2 + EDIT, List.of("none", "signed", "none")),
            Map.entry(OMEMO2 + "<no-push xmlns='https://ns.another.im/hints/0'/>", List.of("none", "signed", "none")),
            Map.entry(OMEMO2 + "<attach-to xmlns='urn:xmpp:message-attaching:1' id='a'/><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'/>",
                List.of("none", "signed", "none")),
            Map.entry(OMEMO2 + "<reactions xmlns='urn:xmpp:reactions:0' id='m0'/>", List.of("none", "signed", "none")));
        cases.forEach((message, expected) -> assertEquals(expected,
            List.of(result(message), result(message + sign("1")), result(message + sign("0"))), message));
    }

    @Test
    void anotherValueOrAnotherNamespaceIsNoSign() {
        for (String value : List.of("", "2", "true")) {
            assertEquals("unknown", result(OMEMO2 + sign(value)), value);
        }
        assertEquals("unknown", result(OMEMO2 + "<mention xmlns='https://ns.another.im/hints/0'/>"));
        assertEquals("unknown", result(OMEMO2 + "<mention xmlns='urn:example:0' any='1'/>"));
    }

    @Test
    void ourOwnLineFromAnotherDeviceIsNone() {
        assertEquals("none", result("ann", OMEMO2 + sign("1"), "apushSealed=1"));
        assertEquals("none", result("other", OMEMO2 + sign("1") + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-ann'/>",
            "apushSealed=1"));
    }

    @Test
    void aMutedRoomIsNone() {
        assertEquals("none", result("bob", OMEMO2 + sign("1"), "apushSealed=1", "apushMuted=" + ROOM));
    }

    @Test
    void aWrapperOfTheRoomsIsOpened() {
        ann = new Fakes();
        ann.enable("phone", "tok", "apushSealed=1", "apushMentionsOnly=" + MUX_ROOM + " ann");
        String inner = "<message xmlns='jabber:client' type='groupchat' id='w1' from='" + MUX_ROOM + "/bob'>" + OMEMO2 + sign("1") + "</message>";
        String wrapped = "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='i'>"
            + inner + "</item></items></event>";
        ann.decider.arrived("ann", event(stanza(MUX_ROOM, ANN, "normal", "o1", wrapped), ann.now));
        assertEquals(List.of("signed w1"), went());
        assertNull(event(stanza(MUX_ROOM, ANN, "normal", "o2",
            wrapped + "<no-push xmlns='https://ns.another.im/hints/0' kind='own'/>"), ann.now));
    }

    @Test
    void otherChatsAreAsBefore() {
        line("open@conference.example.com", "bob", OMEMO2 + sign("0"));
        line("open@conference.example.com", "bob", OMEMO2 + EDIT + sign("1"));
        ann.comes("bob@example.com/x", OMEMO2 + sign("0"));
        assertEquals(List.of("message", "message"), went());
    }

    // ---- 2. who gets it -------------------------------------------------------

    @Test
    void onlyARegistrationThatAskedAndHasAKey() {
        assertEquals("none", result("bob", OMEMO2 + sign("1")));
        assertEquals("none", result("bob", OMEMO2 + sign("1"), "apushSealed=0"));
        assertEquals("signed", result("bob", OMEMO2 + sign("1"), "apushSealed=true"));
        assertEquals("none", result("bob", OMEMO2 + sign("1"), "apushSealed=1", "apushCalls=only"));
        ann = new Fakes();
        assertNull(ann.decider.enable("ann", "phone", PUSH, "tok",
            Fakes.form("apushSealed=1", "apushMentionsOnly=" + ROOM + " ann")));
        line(OMEMO2 + sign("1"));
        assertEquals(List.of(), went());
    }

    @Test
    void aWindowOfNothingTurnsItOff() {
        ann.decider.settings(new Settings(120_000, 120_000, 20_000, 0, 5_000, 2_000, true, 20));
        line(OMEMO2 + sign("1"));
        assertEquals(List.of(), went());
    }

    @Test
    void theKeepalivesWakeIsAsItWas() {
        ann.decider.wake("ann", "phone");
        Push p = ann.pushes.get(0);
        assertEquals("wake", p.fields().get("apushKind"));
        assertFalse(p.fields().containsKey("apushSealed"));
        assertEquals(Set.of("v", "kind", "account"), p.summary().keySet());
        assertTrue(box(p).length < 1085);
    }

    // ---- 3. what goes out -----------------------------------------------------

    private static byte[] box(Push p) {
        return Base64.getDecoder().decode(p.fields().get("apushEncrypted"));
    }

    @Test
    void whatIsToldAndOneLength() {
        ann.bookmarks.put(ROOM, "Talk");
        line(OMEMO2 + sign("1"));
        line(OMEMO2);
        Push signed = ann.pushes.get(0);
        Push unknown = ann.pushes.get(1);
        assertEquals(Map.of("FORM_TYPE", "urn:xmpp:push:summary", "apushKind", "wake", "apushSealed", "any",
            "apushEncrypted", signed.fields().get("apushEncrypted")), signed.fields());
        assertEquals("1", unknown.fields().get("apushSealed"));
        assertFalse(signed.told());
        assertEquals(Map.of("v", 2, "kind", "sealed", "account", ANN, "id", "g1", "any", true, "t", ann.now, "chat", ROOM, "name", "Talk"),
            signed.summary().toMap());
        assertEquals(Map.of("v", 2, "kind", "sealed", "account", ANN, "id", "g2", "any", false, "t", ann.now), unknown.summary().toMap());
        assertEquals(1085, box(signed).length);
        assertEquals(1085, box(unknown).length);
        assertEquals(1448, signed.fields().get("apushEncrypted").length());
    }

    private static JSONObject told(String account, String chat, String name) {
        return Summary.of("sealed", account).put("any", true).put("t", 1_700_000_000_000L).put("id", "\"".repeat(128))
            .putOpt("chat", chat).putOpt("name", name);
    }

    @Test
    void theNameIsCutThenTheRoomLeftOut() {
        String name = "\uD83D\uDE00".repeat(200);
        ann.bookmarks.put(ROOM, name);
        line(OMEMO2 + sign("1"));
        assertEquals("\uD83D\uDE00".repeat(128), ann.pushes.get(0).summary().getString("name"));
        assertEquals(1085, box(ann.pushes.get(0)).length);

        String capped = Event.capped(name, 128);
        for (int size : new int[] {30, 500}) {
            JSONObject s = told(ANN, "r".repeat(size), capped);
            byte[] plain = Summary.sealed(s);
            assertEquals(1024, plain.length);
            String left = new JSONObject(new String(plain, java.nio.charset.StandardCharsets.UTF_8)).getString("name");
            assertTrue(capped.startsWith(left) && left.length() % 2 == 0 && !left.isEmpty(), left);
        }
        JSONObject room = told(ANN, "r".repeat(1100), capped);
        assertEquals(1024, Summary.sealed(room).length);
        assertFalse(room.has("chat") || room.has("name"));
        assertNull(Summary.sealed(told("a".repeat(1100), ROOM, capped)));
    }

    @Test
    void anIdThatIsMissingOrTooLongIsLeftOut() {
        for (String id : new String[] {null, "x".repeat(129)}) {
            ann.pushes.clear();
            ann.decider.arrived("ann", event(stanza(ROOM + "/bob", ANN, "groupchat", id, OMEMO2 + sign("1")), ann.now += 1000));
            assertFalse(ann.only().has("id"));
        }
    }

    // ---- 4. the window --------------------------------------------------------

    @Test
    void oneAtOnceThenOnePerWindowForAllRooms() {
        ann.enable("phone", "tok", "apushSealed=1", "apushMentionsOnly=" + ROOM + " ann");
        line(OMEMO2);
        assertEquals(List.of("unknown g1"), went());
        line(OMEMO2);
        ann.pass(1000);
        line(OMEMO2);
        ann.pass(58_000);
        assertEquals(List.of(), went());
        ann.pass(1_000);
        assertEquals(List.of("unknown g3"), went());
        ann.pass(60_000);
        line(OMEMO2);
        assertEquals(List.of("unknown g4"), went());
    }

    @Test
    void aSignedLineGoesAtOnceAndLeavesTheWindow() {
        line(OMEMO2);
        line(OMEMO2);
        line(OMEMO2 + sign("1"));
        assertEquals(List.of("unknown g1", "signed g3"), went());
        line(OMEMO2);
        ann.pass(59_000);
        assertEquals(List.of(), went());
        ann.pass(1_000);
        assertEquals(List.of("unknown g4"), went()); // g2 was told with g3
    }

    @Test
    void afterTenInARowTheWindowIsLongUntilOneEndsEmpty() {
        // a wake every 6 minutes at the most: windows as long, so that the brake stays off
        ann.decider.settings(new Settings(120_000, 120_000, 20_000, 400_000, 5_000, 2_000, true, 20));
        line(OMEMO2);
        for (int i = 0; i < 9; i++) {
            line(OMEMO2);
            ann.pass(400_000);
        }
        assertEquals(10, went().size());
        line(OMEMO2);
        ann.pass(599_000);
        assertEquals(List.of(), went());
        ann.pass(1_000);
        assertEquals(1, went().size());
        ann.pass(600_000);
        line(OMEMO2);
        assertEquals(1, went().size());
        line(OMEMO2);
        ann.pass(400_000);
        assertEquals(1, went().size());
    }

    @Test
    void theAppAtTheFrontEndsTheWindowMerelyConnectingDoesNot() {
        line(OMEMO2);
        line(OMEMO2);
        ann.enable("phone", "tok", "apushSealed=1", "apushMentionsOnly=" + ROOM + " ann");
        line(OMEMO2);
        assertEquals(List.of("unknown g1"), went());
        ann.decider.inUse("ann", "phone");
        line(OMEMO2);
        assertEquals(List.of("unknown g4"), went());
    }

    // ---- 4. the brake ---------------------------------------------------------

    @Test
    void tenSignedLinesAtOurAppServerThenOneHeld() {
        for (int i = 0; i < 13; i++) {
            line(OMEMO2 + sign("1"));
        }
        assertEquals(10, went().size());
        ann.pass(OURS - 1000);
        assertEquals(List.of(), went());
        ann.pass(1000);
        assertEquals(List.of("signed g13"), went());
        ann.pass(2 * OURS);
        assertEquals(List.of(), went());
    }

    @Test
    void fiveAtAnotherServersAppServer() {
        ann = new Fakes();
        assertNull(ann.decider.enable("ann", "phone", "push.elsewhere.example", "tok", Fakes.form("apushSealed=1",
            "apushMentionsOnly=" + ROOM + " ann", "apushEncryptionPublicKey=" + Fakes.deviceKey())));
        for (int i = 0; i < 6; i++) {
            line(OMEMO2 + sign("1"));
        }
        assertEquals(5, went().size());
        ann.pass(OTHERS - 1000);
        assertEquals(List.of(), went());
        ann.pass(1000);
        assertEquals(List.of("signed g6"), went());
    }

    @Test
    void linesWithNoSignLeaveHalfToTheSigned() {
        assertNull(ann.decider.enable("ann", "phone", PUSH, "tok", twoRooms("work@conference.example.com")));
        for (int i = 0; i < 5; i++) {
            line(OMEMO2 + sign("1"));
        }
        assertEquals(5, went().size());
        line(OMEMO2);
        assertEquals(List.of(), went());
        line("work@conference.example.com", "bob", OMEMO2 + sign("1"));
        assertEquals(List.of("signed g7"), went());
        ann.pass(2 * OURS + 1000);
        assertEquals(List.of("unknown g6"), went());
    }

    // ---- 4. what is held, looked at again ---------------------------------------

    /** One wake went, one line is held; then this happens and the window ends. */
    private List<String> after(Runnable what) {
        ann = new Fakes();
        ids = 0;
        ann.enable("phone", "tok", "apushSealed=1", "apushMentionsOnly=" + ROOM + " ann");
        line(OMEMO2);
        line(OMEMO2);
        went();
        what.run();
        ann.pass(60_000);
        return went();
    }

    @Test
    void whatIsHeldIsDroppedWhenItIsNotNeeded() {
        assertEquals(List.of("unknown g2"), after(() -> { }));
        assertEquals(List.of(), after(() -> ann.reads("laptop", ROOM)));
        assertEquals(List.of(), after(() -> ann.sends("laptop", ROOM, body("mine"))));
        assertEquals(List.of(), after(() -> ann.enable("phone", "tok", "apushSealed=1", "apushMentionsOnly=" + ROOM + " ann")));
        assertEquals(List.of(), after(() -> ann.devices.put("phone", Device.ACTIVE)));
        assertEquals(List.of(), after(() -> {   // it came back, and went again before the window's end
            ann.devices.put("phone", Device.ACTIVE);
            ann.pass(2_000);
            ann.devices.put("phone", Device.HELD);
        }));
        assertEquals(List.of(), after(() -> ann.enable("phone", "tok", "apushSealed=1", "apushMuted=" + ROOM,
            "apushMentionsOnly=" + ROOM + " ann")));
        assertEquals(List.of(), after(() -> ann.decider.disable("ann", PUSH, "tok")));
    }

    @Test
    void aReadOfOneRoomLeavesTheOther() {
        String other = "work@conference.example.com";
        ann = new Fakes();
        assertNull(ann.decider.enable("ann", "phone", PUSH, "tok", twoRooms(other)));
        line(OMEMO2);
        line(ROOM, "bob", OMEMO2);
        line(other, "bob", OMEMO2);
        line(ROOM, "bob", OMEMO2);
        assertEquals(List.of("unknown g1"), went());
        ann.reads("laptop", ROOM);
        ann.pass(60_000);
        assertEquals(List.of("unknown g3"), went());
    }

    private static org.dom4j.Element twoRooms(String other) {
        org.dom4j.Element form = Fakes.form("apushSealed=1", "apushEncryptionPublicKey=" + Fakes.deviceKey(),
            "apushMentionsOnly=" + ROOM + " ann");
        form.elements("field").get(2).addElement("value").setText(other + " ann");
        return form;
    }

    @Test
    void whileTheUserIsInTheRoomElsewhereItWaits() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", ROOM, body("I am here"));
        ann.pass(1_000);
        line(OMEMO2 + sign("1"));
        assertEquals(List.of(), went());
        ann.pass(119_000);
        assertEquals(List.of("signed g1"), went());
    }

    @Test
    void aRoomTheUserIsInHoldsNoOtherRoomsLine() {
        String other = "work@conference.example.com";
        assertNull(ann.decider.enable("ann", "phone", PUSH, "tok", twoRooms(other)));
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", ROOM, body("I am here"));
        ann.pass(1_000);
        line(ROOM, "bob", OMEMO2 + sign("1"));
        line(ROOM, "bob", OMEMO2);
        line(other, "bob", OMEMO2 + sign("1"));
        line(other, "bob", OMEMO2);
        assertEquals(List.of("signed g3", "unknown g4"), went());
        ann.pass(119_000);
        assertEquals(List.of("signed g1"), went()); // g2 is told with it
    }

    @Test
    void anOlderLineIsHeldNoMoreWhenANewerOneOfItsRoomGoes() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", ROOM, body("I am here"));
        ann.pass(1_000);
        line(OMEMO2 + sign("1"));
        ann.devices.put("laptop", Device.NONE);
        line(OMEMO2 + sign("1"));
        assertEquals(List.of("signed g2"), went());
        ann.pass(300_000);
        assertEquals(List.of(), went());
    }

    @Test
    void theRowOfTenGoesOnAfterAWindowWithNoWake() {
        String other = "work@conference.example.com";
        assertNull(ann.decider.enable("ann", "phone", PUSH, "tok", twoRooms(other)));
        ann.decider.settings(new Settings(120_000, 120_000, 20_000, 400_000, 5_000, 2_000, true, 20));
        line(OMEMO2);
        for (int i = 0; i < 9; i++) {
            line(OMEMO2);
            ann.pass(400_000);
        }
        assertEquals(10, went().size());
        ann.pass(550_000);
        line(ROOM, "bob", OMEMO2);
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", ROOM, "<composing xmlns='http://jabber.org/protocol/chatstates'/>");
        line(ROOM, "bob", OMEMO2);
        ann.pass(50_000);
        assertEquals(List.of(), went());
        line(other, "bob", OMEMO2);
        assertEquals(1, went().size());
        line(other, "bob", OMEMO2);
        ann.pass(599_000);
        assertEquals(0, went().stream().filter(w -> !w.contains(" g")).count());
        assertEquals(0, ann.pushes.size());
        ann.pass(1_000);
        assertEquals(1, went().size());
    }

    /** Any order of what can happen: every line that wants a wake, its room not read after it, has one at last; none has two, nor one once its room was read. */
    @Test
    void anyOrderOfLinesReadsAndQueues() {
        String other = "work@conference.example.com";
        List<String> rooms = List.of(ROOM, other);
        for (int run = 1; run <= 1000; run++) {
            java.util.Random random = new java.util.Random(run);
            ann = new Fakes();
            ids = 0;
            assertNull(ann.decider.enable("ann", "phone", PUSH, "tok", twoRooms(other)));
            java.util.Map<String, Integer> untold = new java.util.LinkedHashMap<>(); // a line's id: its step
            java.util.Map<String, String> roomOf = new java.util.HashMap<>();
            List<String> told = new java.util.ArrayList<>();
            Set<String> read = new java.util.HashSet<>(); // lines whose room was read after they came
            String next = null; // the room read right after a queue
            StringBuilder steps = new StringBuilder();
            int of = run;
            Runnable look = () -> {
                for (Push p : ann.pushes) {
                    String id = p.summary().getString("id");
                    told.add(id);
                    assertFalse(read.contains(id), "run " + of + ", " + id + " woke after it was read: " + steps);
                    untold.clear(); // the phone fetches all there is
                }
                ann.pushes.clear();
            };
            for (int step = 0; step < 6; step++) {
                ann.pass(random.nextInt(3) * 1_000);
                look.run();
                String room = rooms.get(random.nextInt(2));
                int what = step == 5 ? 12 : random.nextInt(12);
                if (next != null && step < 5) {
                    room = next;
                    what = 7;
                }
                next = null;
                if (what < 6) {
                    ann.devices.put("phone", what < 2 ? Device.NONE : Device.HELD);
                    List<Event> lines = new java.util.ArrayList<>();
                    for (int i = what < 2 ? 0 : random.nextInt(4); i >= 0; i--) {
                        room = rooms.get(random.nextInt(2));
                        String id = "g" + ++ids;
                        boolean signed = random.nextInt(3) > 0;
                        lines.add(event(stanza(room + "/bob", ANN, "groupchat", id, OMEMO2 + (signed ? sign("1") : "")), ann.now));
                        roomOf.put(id, room);
                        untold.put(id, step);
                        steps.append(id).append(signed ? " signed " : " ").append(room, 0, 4).append(what < 2 ? "; " : " queued; ");
                    }
                    if (what < 2) {
                        lines.forEach(e -> ann.decider.arrived("ann", e));
                    } else {
                        ann.pass(random.nextInt(2) * 5_000);
                        lines.forEach(e -> ann.decider.queued("ann", "phone", e, true));
                        next = random.nextInt(2) == 0 ? lines.get(lines.size() - 1).bare() : null;
                    }
                } else if (what == 6 || what == 7) {
                    steps.append("busy ").append(room, 0, 4).append("; ");
                    ann.devices.put("laptop", Device.ACTIVE);
                    ann.sends("laptop", room, body("here"));
                    String busy = room;
                    untold.keySet().removeIf(id -> roomOf.get(id).equals(busy)); // writing reads it
                    roomOf.forEach((id, r) -> {
                        if (r.equals(busy)) {
                            read.add(id);
                        }
                    });
                } else if (what == 8) {
                    steps.append("the laptop goes; ");
                    ann.devices.put("laptop", Device.NONE);
                } else if (what == 9) {
                    steps.append("a window; ");
                    ann.pass(60_000);
                } else if (what == 10) {
                    steps.append("the App Server goes or comes; ");
                    if (!ann.away.remove(PUSH)) {
                        ann.away.add(PUSH);
                    }
                } else if (what == 11) {
                    steps.append("the brake; ");
                    for (int i = 0; i < 10 && ann.away.isEmpty(); i++) {
                        ann.decider.sealed.take(ann.of("ann").get(0), ann.now);
                    }
                } else {
                    ann.away.clear();
                    ann.devices.put("laptop", Device.NONE);
                    ann.pass(24 * OURS);
                }
                look.run();
            }
            assertEquals(Set.of(), untold.keySet(), "run " + run + ": " + steps);
            assertEquals(told.size(), Set.copyOf(told).size(), "run " + run + ": " + steps);
        }
    }

    @Test
    void aLoudPushThatWaitsHoldsNoSealedLine() {
        ann.devices.put("phone", Device.HELD);
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", "carol@example.com", body("I am here"));
        Event loud = event(stanza("carol@example.com/x", ANN, "chat", "c1", body("hi")), ann.now + 1);
        Event sealed = event(stanza(ROOM + "/bob", ANN, "groupchat", "r1", OMEMO2 + sign("1")), ann.now + 1);
        ann.pass(1_000);
        ann.decider.queued("ann", "phone", loud, true);
        ann.decider.queued("ann", "phone", sealed, true);
        assertEquals(List.of("signed r1"), went());
        ann.pass(120_000);
        assertEquals(List.of("message"), went());
    }

    @Test
    void anAccountHasSoManyWindows() {
        for (int i = 0; i < 30; i++) {
            assertNull(ann.decider.enable("ann", "d" + i, PUSH, "n" + i, Fakes.form("apushSealed=1",
                "apushEncryptionPublicKey=" + Fakes.deviceKey(), "apushMentionsOnly=" + ROOM + " ann")));
            ann.now += 1000;
        }
        ann.away.add(PUSH);
        line(OMEMO2);
        line(OMEMO2 + sign("1"));
        assertEquals(SealedWakes.ACCOUNT_MAX, ann.decider.parked());
        ann.decider.disable("ann", PUSH, null);
        assertEquals(0, ann.decider.parked());
    }

    @Test
    void aClockSetBackHoldsNothingForLonger() {
        for (int i = 0; i < 11; i++) {
            line(OMEMO2 + sign("1"));
        }
        assertEquals(10, went().size());
        ann.decider.inUse("ann", "phone");
        ann.now -= 3_600_000;
        line(OMEMO2 + sign("1"));
        ann.pass(OURS + 1_000);
        assertEquals(1, went().size());
    }

    @Test
    void whileTheAppServerIsAwayItWaits() {
        ann.away.add(PUSH);
        line(OMEMO2 + sign("1"));
        line(OMEMO2 + sign("1"));
        ann.pass(300_000);
        assertEquals(List.of(), went());
        ann.away.clear();
        ann.pass(2_000);
        assertEquals(List.of("signed g2"), went());
    }

    @Test
    void whatWaitedInASessionsQueueIsFetchedByOneWake() {
        ann.devices.put("phone", Device.HELD);
        List<Event> lines = java.util.stream.IntStream.range(0, 3)
            .mapToObj(i -> event(stanza(ROOM + "/bob", ANN, "groupchat", "q" + i, OMEMO2 + sign("1")), ann.now)).toList();
        ann.pass(5_000);
        lines.forEach(e -> ann.decider.queued("ann", "phone", e, true));
        assertEquals(List.of("signed q0"), went());
    }
}
