/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.dom4j.Element;
import org.junit.jupiter.api.Test;

import java.util.List;

import static im.another.openfire.server.push.Fakes.ANN;
import static im.another.openfire.server.push.Fakes.MUX_ROOM;
import static im.another.openfire.server.push.Fakes.ROOM;
import static im.another.openfire.server.push.Fakes.START;
import static im.another.openfire.server.push.Fakes.body;
import static im.another.openfire.server.push.Fakes.chat;
import static im.another.openfire.server.push.Fakes.event;
import static im.another.openfire.server.push.Fakes.group;
import static im.another.openfire.server.push.Fakes.stanza;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** What a stanza is: mod_apush_tests' event, quiet_kinds, no_push_hint, forged_carbons, room_wrappers_as_xml, forwarded_mentions. */
class EventTest {
    private static final String BOB = "bob@example.com/home";
    private static final String OMEMO = "<encrypted xmlns='eu.siacs.conversations.axolotl'><header/><payload>x</payload></encrypted>";
    private static final String OMEMO2 = "<encrypted xmlns='urn:xmpp:omemo:2'><header/><payload>x</payload></encrypted>";
    private static final String MUC_USER = "<x xmlns='http://jabber.org/protocol/muc#user'/>";
    private static final String CHANNEL = "<mention xmlns='urn:xmpp:mentions:0' mentions='urn:xmpp:mentions:0#channel'/>";
    private static final List<String> HINTS = List.of("https://ns.another.im/hints/0");

    private static String kind(Event e) {
        return e == null || e.kind() == Event.Kind.OTHER ? "skip" : e.kind().name().toLowerCase();
    }

    private static String is(String inner) {
        return kind(chat(BOB, inner));
    }

    private static String carbon(String direction, String inner) {
        return "<" + direction + " xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>" + inner
            + "</forwarded></" + direction + ">";
    }

    private static String message(String from, String type, String inner) {
        return stanza(from, ANN, type, "in", inner).asXML();
    }

    private static String mucsub(String node, String payload) {
        return "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:" + node + "'>"
            + "<item id='1'>" + payload + "</item></items></event>";
    }

    private static String mmn(String payload) {
        return "<mentions xmlns='urn:xmpp:mmn:0'><forwarded xmlns='urn:xmpp:forward:0'>"
            + "<delay xmlns='urn:xmpp:delay' stamp='2026-11-21T10:00:00Z'/>" + payload + "</forwarded></mentions>";
    }

    private static Event wrapped(String from, String inner) {
        return event(stanza(from, ANN, "normal", "w1", inner), START);
    }

    @Test
    void aBodyOrAnOmemo03PayloadIsAMessage() {
        assertEquals("message", is(body("hi")));
        assertEquals("message", is(OMEMO));
        assertEquals("skip", is("<encrypted xmlns='eu.siacs.conversations.axolotl'><header/></encrypted>"));
        assertEquals("skip", is("<body/>"));
        assertEquals("skip", is("<received xmlns='urn:xmpp:receipts' id='x'/>"));
        assertNull(chat(BOB, "<composing xmlns='http://jabber.org/protocol/chatstates'/>"));
        assertNull(event(stanza(BOB, ANN, "error", "m", body("hi")), START));
        assertEquals("message", kind(event(stanza(BOB, ANN, "normal", "m", body("hi")), START)));
    }

    @Test
    void anOmemo2EnvelopeWithNoBodyBesideItIsASealedSignal() {
        assertEquals("message", is(body("This message is encrypted") + OMEMO2));
        assertEquals("skip", is(OMEMO2));
    }

    @Test
    void aProposeIsACallInAChatAlone() {
        String propose = "<propose xmlns='urn:xmpp:jingle-message:0' id='call-1'>"
            + "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='video'/>"
            + "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/>"
            + "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/>"
            + "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='" + "z".repeat(4000) + "'/></propose>";
        Event call = chat(BOB, propose);
        assertEquals("call", kind(call));
        assertEquals("call-1", call.callId());
        assertEquals(List.of("audio", "video"), call.media());
        assertEquals("skip", kind(group("carol", propose)));
        assertNull(chat(BOB, propose.replace("call-1", "p".repeat(129))).callId());
    }

    @Test
    void whatTheAccountSentItselfIsNothing() {
        assertNull(event(stanza(ANN + "/laptop", ANN, "chat", "m", body("note")), START));
        assertNull(event(stanza(ANN, ANN + "/phone", "chat", "m",
            carbon("sent", message(ANN + "/laptop", "chat", body("hi")))), START));
        assertNull(event(stanza(null, ANN, "chat", "m", body("hi")), START));
    }

    @Test
    void aCarbonIsOpenedOnlyWhenItIsTheAccountsOwn() {
        String received = carbon("received", message(BOB, "chat", body("hi")));
        Event e = event(stanza(ANN, ANN + "/phone", "chat", "c", received), START);
        assertEquals("message", kind(e));
        assertEquals("bob@example.com", e.chat());
        assertEquals(e.key(), event(stanza(BOB, ANN, "chat", "in", body("hi")), START).key());
        assertEquals("skip", kind(event(stanza("evil@evil.example", ANN, "chat", "c", received), START)));
        assertEquals("skip", kind(event(stanza("bob@example.com", ANN, "chat", "c", received), START)));
        for (String from : List.of("@/", "a@@b/c")) {
            assertNull(event(stanza(ANN, ANN, "chat", "c", carbon("received", message(from, "chat", body("hi") + MUC_USER))), START));
        }
    }

    @Test
    void whatChangesAMessageAlreadyThereIsNoPush() {
        String attach = "<attach-to xmlns='urn:xmpp:message-attaching:1' id='A'/>";
        String sources = "<sources xmlns='urn:xmpp:sfs:0' id='F'/>";
        assertEquals("message", is("<file-sharing xmlns='urn:xmpp:sfs:0' id='F1'/>"));
        assertEquals("skip", is(body("url") + attach + sources));
        assertEquals("message", is(body("url") + sources));
        assertEquals("skip", is(body("fixed") + "<replace xmlns='urn:xmpp:message-correct:0' id='X'/>"));
        for (int v = 0; v < 2; v++) {
            assertEquals("skip", is(body("gone") + "<retract xmlns='urn:xmpp:message-retract:" + v + "' id='X'/>"));
            assertEquals("skip", is(body("gone") + "<moderated xmlns='urn:xmpp:message-moderate:" + v + "'/>"));
        }
        assertEquals("skip", is(body("gone") + "<apply-to xmlns='urn:xmpp:fasten:0' id='X'>"
            + "<retract xmlns='urn:xmpp:message-retract:0'/></apply-to>"));
        assertEquals("message", is(body("x") + "<apply-to xmlns='urn:xmpp:fasten:0' id='X'><external/></apply-to>"));
        assertEquals("skip", is(body("+1") + "<reactions xmlns='urn:xmpp:reactions:0' id='X'/>"));
        assertEquals("skip", is(OMEMO + "<reactions xmlns='urn:xmpp:reactions:0' id='X'/>"));
        assertEquals("message", is(body("x") + "<retract xmlns='urn:example'/>"));
    }

    @Test
    void theSendersHintIsNoPushUnlessItMayConcernUs() {
        for (String ns : HINTS) {
            String hint = "<no-push xmlns='" + ns + "' kind='caption'/>";
            assertEquals("skip", is(body("x") + hint));
            assertEquals("skip", is(OMEMO + hint));
            assertEquals("skip", is(body("x") + hint + "<reply xmlns='urn:xmpp:reply:0' to='carol@example.com' id='1'/>"));
            assertEquals("message", is(body("x") + hint + "<reply xmlns='urn:xmpp:reply:0' to='" + ANN + "/laptop' id='1'/>"));
            assertEquals("message", kind(group("carol", OMEMO + hint)));
            assertEquals("message", kind(chat(ROOM + "/carol", body("x") + MUC_USER + hint)));
        }
        assertEquals("message", is(body("x") + "<no-push xmlns='https://ns.another.im/push-hint/0'/>"));
        assertEquals("message", is(body("x") + "<no-push xmlns='https://ns.another.im/silent/0'/>"));
        assertTrue(chat(BOB, body("x") + "<silent xmlns='https://ns.another.im/hints/0'/>").silent());
        assertTrue(chat(BOB, body("x") + "<no-notify xmlns='urn:xmpp:hints'/>").silent());
    }

    @Test
    void aRoomsWrapperIsItsMessage() {
        String inner = message(MUX_ROOM + "/carol", "groupchat", body("hi"));
        Event e = wrapped(MUX_ROOM, mucsub("messages", inner));
        assertEquals("message", kind(e));
        assertEquals(MUX_ROOM, e.chat());
        assertEquals("carol", e.nick());
        assertEquals("message", kind(wrapped(MUX_ROOM, mucsub("subject", inner))));
        assertEquals("skip", kind(wrapped(MUX_ROOM, mucsub("affiliations", inner))));
        // not the room's own, not a groupchat message, nothing inside
        assertEquals("skip", kind(wrapped(MUX_ROOM, mucsub("messages", message("other@mux.elsewhere.example/eve", "groupchat", body("hi"))))));
        assertEquals("skip", kind(wrapped(MUX_ROOM, mucsub("messages", message(MUX_ROOM + "/carol", "chat", body("hi"))))));
        assertEquals("skip", kind(wrapped(MUX_ROOM, mucsub("messages", ""))));
        // a sender that is no room: no node part, this server's pubsub, an account's PEP, a full JID
        for (String from : List.of("mux.elsewhere.example", "x@pubsub.example.com", "bob@example.com", MUX_ROOM + "/x")) {
            assertEquals("skip", kind(wrapped(from, mucsub("messages", message(from.replaceAll("/.*", "") + "/x", "groupchat", body("hi"))))), from);
        }
        // the sender's own copy
        for (String ns : HINTS) {
            assertNull(wrapped(MUX_ROOM, mucsub("messages", inner) + "<no-push xmlns='" + ns + "' kind='own'/>"));
            assertEquals("message", kind(wrapped(MUX_ROOM, mucsub("messages", inner) + "<no-push xmlns='" + ns + "' kind='caption'/>")));
        }
    }

    @Test
    void aXep0452NotificationSaysTheRoomNamedUs() {
        Event e = wrapped(MUX_ROOM, mmn(message(MUX_ROOM + "/carol", "groupchat", body("look"))));
        assertTrue(e.forwarded());
        assertEquals("message", kind(e));
        assertEquals("skip", kind(wrapped(MUX_ROOM, mmn(message(MUX_ROOM, "groupchat", body("look"))))));
        assertEquals("skip", kind(wrapped(MUX_ROOM, mmn(message("other@mux.elsewhere.example/x", "groupchat", body("x"))))));
        assertEquals("skip", kind(wrapped(MUX_ROOM, "<mentions xmlns='urn:xmpp:mmn:0'/>")));
        assertEquals("skip", kind(wrapped("bob@example.com", mmn(message("bob@example.com/x", "groupchat", body("x"))))));
    }

    @Test
    void whatASenderChoosesHasALimit() {
        String nick = "<nick xmlns='http://jabber.org/protocol/nick'>" + "я".repeat(200) + "</nick>";
        assertEquals("я".repeat(128), chat(BOB, body("x") + nick).name());
        assertEquals("Mom (work)", Event.capped("\u200F Mom\n\u202E(wo\u200Brk)\u2069\u0085", 128));
        assertNull(Event.capped("\u2066\t\u2028", 128));
        assertEquals("😀".repeat(128), Event.capped("😀".repeat(200), 128));
        assertNull(event(stanza(BOB, ANN, "chat", "i".repeat(129), body("x")), START).id());
        assertEquals("i".repeat(128), event(stanza(BOB, ANN, "chat", "i".repeat(128), body("x")), START).id());
        assertEquals(Event.TEXT_MAX, group("carol", body("x".repeat(100_000))).text().length());
        assertEquals("", chat(BOB, body("x")).text());
        assertTrue(group("carol", body("x") + CHANNEL.repeat(5000)).mentions().size() <= Event.MENTIONS_MAX + 1);
        String spans = "<markup xmlns='urn:xmpp:markup:0'><span>"
            + "<mention xmlns='urn:xmpp:mentions:0' type='urn:xmpp:mentions:0#channel'/>".repeat(5000) + "</span></markup>";
        assertTrue(group("carol", body("x") + spans).mentions().size() <= Event.MENTIONS_MAX);
    }

    @Test
    void oneMessageHasOneKeyAndAnotherHasAnother() {
        assertEquals(chat(BOB, body("x")).key(), chat(BOB, body("x")).key());
        assertNotEquals(chat(BOB, body("x")).key(), chat(BOB, body("y")).key(), "an id used again");
        assertNotEquals(chat(BOB, body("x")).key(), chat("eve@example.com/a", body("x")).key());
        // without an id: the same again within its second only, as a session's end routes it
        Event first = event(stanza(BOB, ANN, "chat", null, body("ok")), START);
        assertNotEquals(first.key(), event(stanza(BOB, ANN, "chat", null, body("ok")), START + 5000).key());
        assertEquals(first.key(), event(stanza(BOB, ANN, "chat", null, body("ok")
            + "<delay xmlns='urn:xmpp:delay' from='example.com' stamp='" + java.time.Instant.ofEpochMilli(START) + "'/>"), START + 5000).key());
    }

    @Test
    void aSendersOldDelayIsNoArrivalThisServersMarkIs() {
        String delay = body("hi") + "<delay xmlns='urn:xmpp:delay' from='%s' stamp='2023-11-14T21:13:20Z'/>";
        assertEquals(START, chat(BOB, delay.formatted("gateway.test")).at());
        assertEquals(START, group("carol", delay.formatted("example.com")).at());
        assertEquals(START - 3_600_000, chat(BOB, delay.formatted("example.com")).at());
        assertEquals(START, chat(BOB, delay.formatted("example.com").replace("2023", "2033")).at());
        assertTrue(group("carol", delay.formatted(ROOM)).history() && group("carol", delay.formatted(ROOM + "/bob")).history());
        Event person = group("carol", delay.formatted("bob@openfire.example/phone"));
        assertTrue(person.dated() && !person.history());
        for (String from : List.of("bob@example.com", "conference.elsewhere.example")) {
            assertTrue(group("carol", delay.formatted(from)).dated(), from);
        }
        assertTrue(group("carol", body("hi") + "<delay xmlns='urn:xmpp:delay' stamp='2023-11-14T21:13:20Z'/>").dated());
        assertFalse(group("carol", body("hi")).dated());
        assertFalse(group("carol", delay.formatted("gateway.test")).history());
        assertFalse(group("carol", body("hi") + "<delay xmlns='urn:xmpp:delay' stamp='2023-11-14T21:13:20Z'/>").history());
    }

    @Test
    void aStampIsReadByTheClockItWasMadeWith() {
        Element e = stanza(BOB, ANN, "chat", "m", body("x") + "<delay xmlns='urn:xmpp:delay' from='example.com' stamp='"
            + java.time.Instant.ofEpochMilli(START - 1000) + "'/>");
        assertEquals(START + 59_000, Event.of(e, ANN, "example.com", d -> false, false, START + 60_000, START).at());
    }

    @Test
    void theClockGoesOnWhenTheComputersIsSetBack() {
        long[] wall = {START};
        Clock clock = new Clock(() -> wall[0]);
        wall[0] += 5_000;
        assertEquals(START + 5_000, clock.now());
        wall[0] -= 3_600_000;
        assertEquals(START + 5_000, clock.now());
        wall[0] += 1_000;
        assertEquals(START + 6_000, clock.now());
    }

    @Test
    void aNickInWhatStandsBesideAnEncryptedEventIsNoMention() {
        assertEquals("", group("carol", "<event xmlns='https://ns.another.im/megolm/0' type='m.room.encrypted'/>" + body("ann: hi")).text());
        assertEquals("ann: hi", group("carol", body("ann: hi")).text());
    }

    @Test
    void anArchiveIdIsTheRoomsOrOnceItIsStampedTheAccounts() {
        String sid = "<stanza-id xmlns='urn:xmpp:sid:0' by='%s' id='A1'/>";
        assertEquals("A1", group("carol", body("x") + sid.formatted(ROOM)).archiveId());
        assertNull(group("carol", body("x") + sid.formatted(ANN)).archiveId());
        assertNull(chat(BOB, body("x") + sid.formatted(ANN)).archiveId());
        assertEquals("A1", Event.of(stanza(BOB, ANN, "chat", "m", body("x") + sid.formatted(ANN)), ANN, "example.com",
            d -> false, true, START, START).archiveId());
    }

    @Test
    void aPrivateMessageOfARoomIsItsOwnChat() {
        Event e = chat(ROOM + "/Bob", body("psst") + MUC_USER);
        assertEquals(ROOM + "/Bob", e.chat());
        assertEquals(ROOM, e.bare());
        assertEquals("gw.test/res", chat("gw.test/res", body("x") + MUC_USER).chat());
        assertEquals(ROOM, chat(ROOM, body("x") + MUC_USER).chat());
    }

    @Test
    void whatTheUserDoes() {
        java.util.function.BiFunction<String, String, Activity> a =
            (to, inner) -> Activity.of(stanza(null, to, "chat", "s1", inner), ANN);
        assertEquals(List.of(new Activity.Read("bob@example.com", null)), a.apply(BOB, body("x")).reads());
        assertEquals(List.of(new Activity.Read("bob@example.com", "x")),
            a.apply(BOB, "<displayed xmlns='urn:xmpp:chat-markers:0' id='x'/>").reads());
        assertEquals(List.of(new Activity.Read("bob@example.com", null)),
            a.apply(BOB, "<displayed xmlns='urn:xmpp:chat-markers:0'/>").reads());
        assertEquals("bob@example.com", a.apply(BOB, "<composing xmlns='http://jabber.org/protocol/chatstates'/>").busy());
        assertEquals("bob@example.com", a.apply(BOB, "<reactions xmlns='urn:xmpp:reactions:0' id='x'/>").busy());
        // what a client sends by itself
        assertNull(a.apply(BOB, "<gone xmlns='http://jabber.org/protocol/chatstates'/>"));
        assertNull(a.apply(BOB, "<received xmlns='urn:xmpp:receipts' id='x'/>"));
        assertNull(a.apply(BOB, OMEMO2));
        assertNull(a.apply(ANN, body("note to self")));
        for (String end : List.of("proceed", "accept", "reject")) {
            assertEquals("c1", a.apply(BOB, "<" + end + " xmlns='urn:xmpp:jingle-message:0' id='c1'/>").call());
        }
        Activity mds = Activity.ofIq(Fakes.parse("<iq xmlns='jabber:client' type='set'><pubsub xmlns='http://jabber.org/protocol/pubsub'>"
            + "<publish node='urn:xmpp:mds:displayed:0'><item id='Bob@example.com'><displayed xmlns='urn:xmpp:mds:displayed:0'>"
            + "<stanza-id xmlns='urn:xmpp:sid:0' by='ann@example.com' id='S1'/></displayed></item><item id='@@'/></publish></pubsub></iq>"));
        assertEquals(List.of(new Activity.Read("bob@example.com", "S1")), mds.reads());
        assertNull(Activity.ofIq(Fakes.parse("<iq xmlns='jabber:client' type='set'><pubsub xmlns='http://jabber.org/protocol/pubsub'>"
            + "<publish node='urn:xmpp:bookmarks:1'><item id='bob@example.com'/></publish></pubsub></iq>")));
    }
}
