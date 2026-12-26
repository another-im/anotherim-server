/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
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
        Event e = event(stanza(room + "/" + nick, ANN, "groupchat", "g" + ++ids, inner), ann.now());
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
        assertEquals(20, ann.decider.parked());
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

    // ---- what a reader found ------------------------------------------------------

    private static org.dom4j.Element manyRooms(List<String> rooms) {
        org.dom4j.Element form = Fakes.form("apushSealed=1", "apushEncryptionPublicKey=" + Fakes.deviceKey());
        org.dom4j.Element field = form.addElement("field").addAttribute("var", "apushMentionsOnly");
        rooms.forEach(r -> field.addElement("value").setText(r + " ann"));
        return form;
    }

    private Event queuedLine(String id, String inner) {
        return event(stanza(ROOM + "/bob", ANN, "groupchat", id, inner), ann.now());
    }

    @Test
    void aSignedLineIsNotToldByAnUnsignedOnesWake() {
        ann.devices.put("phone", Device.AWAY);
        Event unsigned = queuedLine("q1", OMEMO2);
        ann.pass(2_000);
        Event signed = queuedLine("q2", OMEMO2 + sign("1"));
        Event last = queuedLine("q3", OMEMO2);
        ann.pass(3_000);
        ann.decider.queued("ann", "phone", unsigned, false);
        ann.pass(2_000);
        ann.decider.queued("ann", "phone", signed, false);
        ann.decider.queued("ann", "phone", last, false);
        assertEquals(List.of("unknown q1", "signed q2"), went());
        ann.pass(3_600_000);
        assertEquals(List.of(), went());
    }

    @Test
    void aSignedLineThatIsHeldIsNotDroppedByAnUnsignedOneOfItsRoom() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", ROOM, body("I am here"));
        ann.pass(1_000);
        line(OMEMO2 + sign("1"));
        ann.devices.put("laptop", Device.NONE);
        line(OMEMO2);
        ann.pass(300_000);
        assertTrue(went().contains("signed g1"));
    }

    @Test
    void everyDeviceHearsOfEveryRoomTheUserWasIn() {
        List<String> rooms = java.util.stream.IntStream.range(0, 8).mapToObj(i -> "r" + i + "@conference.example.com").toList();
        for (int d = 0; d < 3; d++) {
            assertNull(ann.decider.enable("ann", "d" + d, PUSH, "n" + d, manyRooms(rooms)));
        }
        ann.decider.disable("ann", PUSH, "tok");
        ann.devices.put("laptop", Device.ACTIVE);
        for (String room : rooms) { // each a second after the one before, so that each grace period ends by itself
            ann.sends("laptop", room, body("I am here"));
            ann.pass(1_000);
            line(room, "bob", OMEMO2);
            line(room, "bob", OMEMO2 + sign("1"));
        }
        assertEquals(List.of(), ann.pushes);
        ann.pass(200_000);
        for (int d = 0; d < 3; d++) {
            String node = "n" + d;
            assertEquals(Set.copyOf(rooms), ann.pushes.stream().filter(p -> p.node().equals(node) && p.summary().getBoolean("any"))
                .map(p -> p.summary().getString("chat")).collect(java.util.stream.Collectors.toSet()), node);
        }
    }

    @Test
    void whenTheUserLeavesTheDesktopWhatWaitsGoesSoon() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", ROOM, body("I am here"));
        ann.pass(1_000);
        line(OMEMO2 + sign("1"));
        ann.devices.put("laptop", Device.NONE);
        ann.pass(2_000);
        assertEquals(List.of("signed g1"), went());
    }

    @Test
    void anAppServerThatCameBackGetsSoManyAtOnce() {
        ann.decider.settings(new Settings(120_000, 120_000, 20_000, 60_000, 5_000, 2_000, true, 100));
        for (int i = 0; i < 60; i++) {
            assertNull(ann.decider.enable("ann", "d" + i, PUSH, "n" + i, manyRooms(List.of(ROOM))));
            ann.now += 1000;
        }
        ann.decider.disable("ann", PUSH, "tok");
        ann.away.add(PUSH);
        line(OMEMO2 + sign("1"));
        ann.pass(10_000);
        ann.away.clear();
        int before = 0;
        for (int tick = 0; tick < 12; tick++) {
            ann.pass(250);
            assertTrue(ann.pushes.size() - before <= Decider.PACE, "a tick lets out " + (ann.pushes.size() - before));
            before = ann.pushes.size();
        }
        assertEquals(60, ann.pushes.stream().map(Push::node).distinct().count());
        assertEquals(60, ann.pushes.size());
    }

    @Test
    void whileTheAppServerIsAwayALineWaitsAnHourAtMost() {
        ann.away.add(PUSH);
        line(OMEMO2 + sign("1"));
        ann.pass(1_800_000);
        line(OMEMO2);
        ann.pass(1_801_000);
        ann.away.clear();
        ann.pass(2_000);
        assertEquals(List.of("unknown g2"), went());
    }

    @Test
    void aClockSetBackDelaysAndDropsNothing() {
        line(OMEMO2);
        line(OMEMO2);
        went();
        ann.now -= 3_600_000;
        ann.pass(61_000);
        assertEquals(List.of("unknown g2"), went());
        Event queued = queuedLine("q1", OMEMO2 + sign("1"));
        ann.pass(5_000);
        ann.decider.queued("ann", "phone", queued, false);
        assertEquals(List.of("signed q1"), went());
        ann.reads("laptop", ROOM);
        ann.now -= 3_600_000;
        ann.pass(1_000);
        line(OMEMO2 + sign("1"));
        assertEquals(List.of("signed g3"), went());
    }

    @Test
    void whatFailsForOnePhoneCostsNoOtherIts() {
        String bad = "bad@conference.example.com";
        ann.decider.disable("ann", PUSH, "tok");
        for (int d = 0; d < 4; d++) { // two phones each: one whose room fails, one that is fine
            assertNull(ann.decider.enable("ann", "d" + d, PUSH, "n" + d, manyRooms(List.of(d % 2 == 0 ? bad : ROOM))));
        }
        ann.away.add(PUSH);
        line(bad, "bob", OMEMO2 + sign("1"));
        line(ROOM, "bob", OMEMO2 + sign("1"));
        ann.broken.add(bad);
        ann.away.clear();
        ann.pass(2_000);
        assertEquals(List.of("n1", "n3"), ann.pushes.stream().filter(p -> p.kind().equals("sealed")).map(Push::node).sorted().toList());
        ann.pushes.clear();
        ann.broken.clear();
        ann.broken.add("n0"); // its push cannot be sent
        ann.pass(10_000);
        for (String room : List.of(bad, ROOM)) {
            line(room, "bob", OMEMO2 + sign("1"));
        }
        assertEquals(List.of("n1", "n2", "n3"), ann.pushes.stream().filter(p -> p.kind().equals("sealed")).map(Push::node).sorted().toList());
    }
}
