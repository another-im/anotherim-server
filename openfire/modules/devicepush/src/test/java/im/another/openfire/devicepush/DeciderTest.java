/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import im.another.openfire.devicepush.Server.Device;
import org.json.JSONObject;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.List;
import java.util.Map;

import static im.another.openfire.devicepush.Fakes.ANN;
import static im.another.openfire.devicepush.Fakes.PUSH;
import static im.another.openfire.devicepush.Fakes.ROOM;
import static im.another.openfire.devicepush.Fakes.body;
import static im.another.openfire.devicepush.Fakes.event;
import static im.another.openfire.devicepush.Fakes.form;
import static im.another.openfire.devicepush.Fakes.stanza;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Every path of a push, each test named for the behaviour, most after a case of mod_apush_tests or test_module.lua. */
class DeciderTest {
    private static final String BOB = "bob@example.com/home";
    private static final String CAROL = "carol@example.com/x";
    private static final String TYPING = "<composing xmlns='http://jabber.org/protocol/chatstates'/>";

    private Fakes ann;

    @BeforeEach
    void ann() {
        ann = new Fakes();
        ann.enable("phone", "tok", "apushCalls=also", "apushRead=1");
    }

    private static String jmi(String name, String id) {
        return "<" + name + " xmlns='urn:xmpp:jingle-message:0' id='" + id + "'>"
            + (name.equals("propose") ? "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/>" : "") + "</" + name + ">";
    }

    private Event from(String jid, String id) {
        return event(stanza(jid, ANN, "chat", id, body("hi " + id)), ann.now);
    }

    // ---- registrations ------------------------------------------------------

    @Test
    void anEnableAtThisServersPushServiceWithoutOurFieldsIsRefused() {
        assertTrue(ann.decider.enable("ann", "old", PUSH, "t", form("secret=s")).contains("apush"));
        assertTrue(ann.decider.enable("ann", "old", PUSH, "t", null).contains("apush"));
        assertNull(ann.decider.enable("ann", "old", "push.elsewhere.example", "t", null));
    }

    @Test
    void anAddressOfThisServerIsNoAppServerUnlessItIsAConnectedComponent() {
        for (String service : List.of("example.com", "bob@example.com", "pubsub.example.com", "conference.example.com",
            "x@push.example.com", "push.example.com/x", "@@")) {
            assertTrue(ann.decider.enable("ann", "phone", service, "t", form("secret=s")) != null, service);
        }
        assertNull(ann.decider.enable("ann", "phone", "other.example.com", "t", form("secret=s")));
    }

    @Test
    void aNewTokenOfTheSameInstallReplacesTheOld() {
        ann.enable("tablet", "a1", "pushModule=fcm");
        ann.enable("tablet", "voip", "pushModule=pushkit", "apushCalls=only");
        ann.enable("laptop", "b1", "pushModule=fcm");
        ann.enable("tablet", "a2", "pushModule=fcm");
        assertEquals(List.of("a2", "b1", "tok", "voip"), ann.nodes());
    }

    @Test
    void anAccountHasSoManyRegistrationsTheOldestGoes() {
        for (int i = 10; i < 40; i++) {
            ann.now += 1000;
            assertNull(ann.decider.enable("ann", "r" + i, "push.elsewhere.example", "n" + i, null));
        }
        assertEquals(20, ann.nodes().size());
        assertEquals("n20", ann.nodes().get(0));
        assertFalse(ann.held.contains("phone"));
    }

    @Test
    void aFloodOfEnablesIsToldToWait() {
        for (int i = 0; i < 100; i++) {
            ann.decider.enable("ann", "phone", PUSH, "tok", form("apushCalls=also", "apushMuted=u" + i + "@x.test"));
        }
        assertEquals(Decider.BUSY, ann.decider.enable("ann", "phone", PUSH, "tok", form("apushCalls=also")));
        ann.now += 2_000;
        assertNull(ann.decider.enable("ann", "phone", PUSH, "tok", form("apushCalls=also")));
    }

    @Test
    void aDisableByNodeAndByService() {
        ann.enable("phone", "tok2");
        ann.enable("phone", "tok3");
        ann.decider.disable("ann", PUSH, "tok");
        assertEquals(List.of("tok2", "tok3"), ann.nodes());
        assertTrue(ann.held.contains("phone"));
        ann.decider.disable("ann", PUSH, null);
        assertEquals(List.of(), ann.nodes());
        assertFalse(ann.held.contains("phone"));
    }

    @Test
    void onlyAFinalRefusalOfTheAppServerItselfDropsARegistration() {
        Registration r = ann.of("ann").get(0);
        ann.decider.answered(r, PUSH, "wait", "resource-constraint");
        ann.decider.answered(r, PUSH, "wait", "policy-violation");
        ann.decider.answered(r, PUSH, "cancel", "remote-server-not-found");
        ann.decider.answered(r, PUSH, "cancel", "service-unavailable");
        ann.decider.answered(r, "evil.test", "auth", "forbidden");
        ann.decider.answered(r, PUSH, "", "");
        assertEquals(List.of("tok"), ann.nodes());
        ann.decider.answered(r, PUSH, "cancel", "policy-violation");
        assertEquals(List.of(), ann.nodes());
    }

    // ---- a message ----------------------------------------------------------

    @Test
    void aMessageIsNamedFromTheRosterAndTheSendersNickIsOnlyClaimed() {
        ann.roster.put("bob@example.com", "Bob");
        ann.comes(BOB);
        JSONObject s = ann.only();
        assertEquals(Map.of("v", 2, "kind", "message", "account", ANN, "chat", "bob@example.com", "name", "Bob", "count", 1,
            "id", "m1", "t", ann.now), s.toMap());
        String nick = "<nick xmlns='http://jabber.org/protocol/nick'>Caz</nick>";
        ann.comes(CAROL, body("x") + nick);
        s = ann.only();
        assertEquals("carol@example.com Caz", s.getString("name") + " " + s.getString("claimed"));
        ann.comes("dave@example.com/x");
        s = ann.only();
        assertEquals("dave@example.com", s.getString("name"));
        assertFalse(s.has("claimed"));
        ann.roster.put("erin@example.com", "Erin");
        ann.comes("erin@example.com/x", body("y") + nick);
        s = ann.only();
        assertEquals("Erin", s.getString("name"));
        assertFalse(s.has("claimed"));
        ann.comes("d".repeat(200) + "@example.com/x");
        assertEquals("d".repeat(115) + "…@example.com", ann.only().getString("name"));
    }

    @Test
    void aRoomIsNamedByItsBookmark() {
        ann.bookmarks.put(ROOM, "Talk");
        ann.inRoom("carol", body("x") + "<stanza-id xmlns='urn:xmpp:sid:0' by='" + ROOM + "' id='A1'/>");
        JSONObject s = ann.only();
        assertEquals("Talk carol A1", s.getString("name") + " " + s.getString("nick") + " " + s.getString("archive_id"));
    }

    @Test
    void nothingInTheClearSaysWhoOrWhat() {
        ann.roster.put("bob@example.com", "Bob");
        ann.comes(BOB, body("secret words"));
        Map<String, String> fields = ann.pushes.get(0).fields();
        assertEquals(java.util.Set.of("FORM_TYPE", "apushEncrypted", "apushCollapse", "last-message-body"), fields.keySet());
        assertEquals("New message", fields.get("last-message-body"));
        assertEquals(22, fields.get("apushCollapse").length());
    }

    @Test
    void aSessionThatIsThereAndAnsweringIsNotPushed() {
        ann.devices.put("phone", Device.ACTIVE);
        ann.comes(BOB);
        assertEquals(List.of(), ann.pushed());
        ann.devices.put("phone", Device.HELD);
        ann.comes(BOB);
        assertEquals(List.of(), ann.pushed(), "its session's queue has it");
        ann.decider.queued("ann", "phone", from(BOB, "q1"));
        ann.decider.queued("ann", "laptop", from(BOB, "q2"));
        assertEquals(List.of("tok message bob@example.com 1"), ann.pushed());
    }

    @Test
    void aMessageIsPushedOnceWhicheverWayItComes() {
        ann.devices.put("phone", Device.AWAY);
        ann.decider.queued("ann", "phone", from(BOB, "m1"));
        assertEquals(1, ann.pushed().size());
        ann.devices.put("phone", Device.HELD);
        ann.decider.queued("ann", "phone", from(BOB, "m1"));
        ann.devices.remove("phone");
        ann.decider.arrived("ann", from(BOB, "m1"));
        ann.pass(30_000);
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void aBlockedSenderRingsNoPhone() {
        ann.blocked.add("bob@example.com");
        ann.comes(BOB);
        ann.comes(BOB, jmi("propose", "c1"));
        ann.decider.asked("ann", BOB, null, null);
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void aSilentMessageAndAQuietChatSayso() {
        ann.enable("phone", "tok", "apushQuiet=carol@example.com");
        ann.comes(BOB, body("x") + "<silent xmlns='https://ns.another.im/hints/0'/>");
        JSONObject s = ann.only();
        assertTrue(s.getBoolean("silent") && !s.has("quiet"));
        ann.comes(CAROL);
        s = ann.only();
        assertTrue(s.getBoolean("silent") && s.getBoolean("quiet"));
    }

    @Test
    void theUsersOwnRoomMessageIsNoPush() {
        ann.devices.put("laptop", Device.NONE); // gone at once: no grace period hides the case
        ann.sends("laptop", ROOM, body("mine"));
        String id = "a1";
        ann.decider.arrived("ann", event(stanza(ROOM + "/Ann", ANN + "/laptop", "groupchat", id, body("mine")), ann.now + 5));
        ann.inRoom("Ann", body("x") + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-ann'/>");
        assertEquals(List.of(), ann.pushed());
        ann.now += 10;
        ann.inRoom("carol", body("theirs"));
        assertEquals(List.of("tok message " + ROOM + " 1"), ann.pushed());
    }

    @Test
    void aRoomsHistoryToADeviceThatJoinsWakesNoOther() {
        ann.inRoom("carol", body("old") + "<delay xmlns='urn:xmpp:delay' from='" + ROOM + "' stamp='2023-11-14T21:13:20Z'/>");
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void longNamesAndIdsStillMakeAnEnvelopeTheAppServerTakes() {
        String quote = "&quot;"; // two bytes in JSON
        String domain = ("x".repeat(60) + ".").repeat(4) + "test";
        String contact = "b".repeat(1000) + "@" + domain;
        ann.roster.put(contact, "😀".repeat(128));
        String nick = "<nick xmlns='http://jabber.org/protocol/nick'>" + "😀".repeat(200) + "</nick>";
        ann.decider.arrived("ann", event(stanza(contact + "/r", ANN, "chat", quote.repeat(128), body("hi") + nick), ann.now));
        ann.decider.arrived("ann", event(stanza("r".repeat(1023) + "@muc.test/" + "n".repeat(1023), ANN, "groupchat",
            quote.repeat(128), body("hi")), ann.now));
        ann.decider.arrived("ann", event(stanza("r".repeat(1023) + "@" + domain + "/" + "n".repeat(1023), ANN, "chat", "x",
            body("hi") + "<x xmlns='http://jabber.org/protocol/muc#user'/>"), ann.now));
        assertEquals(3, ann.pushes.size());
        for (Fakes.Push p : ann.pushes) {
            assertTrue(p.fields().get("apushEncrypted").length() <= 3072, p.fields().get("apushEncrypted").length() + "");
        }
        assertEquals(contact, ann.pushes.get(0).summary().getString("chat"));
        assertEquals("message", ann.pushes.get(1).kind());
        assertEquals("n".repeat(128), ann.pushes.get(1).summary().getString("nick"));
    }

    @Test
    void whatIsPastTheLimitWithItsChatAloneIsAWake() {
        JSONObject wake = Summary.fitted(Summary.of("message", ANN).put("chat", "x".repeat(3000)).put("name", "n"));
        assertEquals(Map.of("v", 2, "kind", "wake", "account", ANN), wake.toMap());
        JSONObject less = Summary.fitted(Summary.of("message", ANN).put("chat", "x".repeat(1900)).put("name", "n".repeat(400)).put("id", "i"));
        assertFalse(less.has("name"));
        assertEquals("i", less.getString("id"));
    }

    // ---- the window ---------------------------------------------------------

    @Test
    void aBurstIsOnePushAndOneMoreWithTheCount() {
        ann.comes(BOB);
        ann.comes(BOB);
        ann.comes(BOB);
        assertEquals(List.of("tok message bob@example.com 1"), ann.pushed());
        ann.pass(19_000);
        assertEquals(List.of(), ann.pushed());
        ann.pass(2_000);
        assertEquals(List.of("tok message bob@example.com 3"), ann.pushed());
        ann.comes(BOB);
        assertEquals(List.of("tok message bob@example.com 4"), ann.pushed(), "the trailing push opens no window");
    }

    @Test
    void aWindowIsOneChatsAtOneRegistration() {
        ann.enable("tablet", "tab");
        ann.comes(BOB);
        ann.comes(CAROL);
        assertEquals(List.of("tok message bob@example.com 1", "tab message bob@example.com 1",
            "tok message carol@example.com 1", "tab message carol@example.com 1"), ann.pushed());
    }

    @Test
    void aMentionIsNeverHeldAndStandsForWhatWas() {
        String all = "<mention xmlns='urn:xmpp:mentions:0' mentions='urn:xmpp:mentions:0#channel'/>";
        ann.inRoom("carol", body("1"));
        ann.inRoom("carol", body("2"));
        ann.pushed();
        ann.inRoom("carol", body("3") + all);
        JSONObject s = ann.only();
        assertTrue(s.getBoolean("mention"));
        assertEquals(3, s.getInt("count"));
        ann.pass(25_000);
        assertEquals(List.of(), ann.pushed());
        ann.inRoom("carol", body("4") + all);
        ann.inRoom("carol", body("5"));
        ann.pushed();
        ann.pass(25_000);
        s = ann.only();
        assertFalse(s.has("mention"));
        assertEquals(5, s.getInt("count"));
    }

    @Test
    void readingTheChatCancelsTheTrailingPush() {
        ann.comes(BOB);
        ann.comes(BOB);
        ann.pushed();
        ann.reads("laptop", "bob@example.com");
        assertEquals(List.of("tok read bob@example.com"), ann.pushed());
        ann.pass(30_000);
        assertEquals(List.of(), ann.pushed());
        ann.comes(BOB);
        assertEquals(List.of("tok message bob@example.com 1"), ann.pushed());
    }

    @Test
    void aTrailingPushIsDecidedAsTheRegistrationIsThen() {
        ann.comes(BOB);
        ann.comes(BOB);
        ann.comes(CAROL);
        ann.comes(CAROL);
        ann.pushed();
        ann.enable("phone", "tok", "apushMuted=bob@example.com");
        ann.pass(25_000);
        assertEquals(List.of("tok message carol@example.com 2"), ann.pushed());
        ann.comes(CAROL);
        ann.comes(CAROL);
        ann.pushed();
        ann.decider.disable("ann", PUSH, "tok");
        ann.pass(25_000);
        assertEquals(List.of(), ann.pushed());
    }

    // ---- the grace period -----------------------------------------------------

    @Test
    void theChatTheUserIsInOnAnotherDeviceIsHeldAndSentAtItsEnd() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", BOB, TYPING);
        ann.pass(10_000);
        ann.comes(BOB);
        ann.comes(CAROL);
        assertEquals(List.of("tok message carol@example.com 1"), ann.pushed(), "only that chat");
        ann.comes(BOB);
        ann.pass(100_000);
        assertEquals(List.of(), ann.pushed());
        ann.pass(12_000);
        assertEquals(List.of("tok message bob@example.com 2"), ann.pushed());
    }

    @Test
    void theHeldPushGoesWhenTheBusyDeviceGoes() {
        for (Device gone : List.of(Device.NONE, Device.HELD, Device.AWAY)) {
            ann.now += 200_000;
            ann.devices.put("laptop", Device.ACTIVE);
            ann.sends("laptop", BOB, TYPING);
            ann.comes(BOB);
            ann.pass(5_000);
            assertEquals(List.of(), ann.pushed());
            ann.devices.put("laptop", gone);
            ann.pass(2_000);
            assertEquals(1, ann.pushed().size(), gone.name());
        }
    }

    @Test
    void theHeldPushIsDroppedWhenReadOrWhenItsAppIsOpenOrWhenOld() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", BOB, TYPING);
        ann.now += 1000;
        ann.comes(BOB);
        ann.reads("laptop", "bob@example.com");
        ann.pass(200_000);
        assertEquals(List.of(), ann.pushes.stream().filter(p -> p.kind().equals("message")).toList(), "read");
        ann.pushes.clear();

        ann.sends("laptop", CAROL, TYPING);
        ann.comes(CAROL);
        ann.devices.put("phone", Device.ACTIVE);
        ann.pass(130_000);
        assertEquals(List.of(), ann.pushed(), "its app has it");
        ann.devices.remove("phone");

        ann.sends("laptop", BOB, TYPING);
        ann.comes(BOB);
        ann.pass(60_000);
        ann.sends("laptop", BOB, TYPING);
        ann.pass(130_000);
        assertEquals(List.of(), ann.pushed(), "older than deferredMax");
    }

    @Test
    void aDeviceDoesNotHoldItself() {
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("phone", BOB, TYPING);
        ann.comes(BOB);
        assertEquals(1, ann.pushed().size());
        ann.sends("laptop", CAROL, TYPING);
        ann.sends("phone", CAROL, TYPING);
        ann.comes(CAROL);
        assertEquals(List.of(), ann.pushed(), "each resource keeps its own time");
    }

    // ---- reads --------------------------------------------------------------

    @Test
    void aReadPushGoesOnceToWhoWasPushedAndAsked() {
        ann.enable("tablet", "tab"); // did not ask
        ann.enable("desk", "desk", "apushRead=1");
        ann.enable("phone", "kit", "apushRead=1", "apushCalls=only");
        ann.comes(BOB);
        ann.pushed();
        ann.reads("desk", "bob@example.com");
        assertEquals(1, ann.pushes.size());
        assertEquals("read", ann.pushes.get(0).fields().get("apushKind"));
        assertFalse(ann.pushes.get(0).fields().containsKey("apushCollapse"));
        assertEquals(Map.of("v", 2, "kind", "read", "account", ANN, "chat", "bob@example.com", "t", ann.now), ann.only().toMap());
        ann.reads("desk", "bob@example.com");
        ann.reads("desk", "carol@example.com");
        assertEquals(List.of(), ann.pushed());
        ann.now += 130_000;
        ann.comes(BOB);
        ann.pushed();
        ann.devices.put("phone", Device.ACTIVE);
        ann.reads("laptop", "bob@example.com");
        assertEquals(List.of("desk read bob@example.com"), ann.pushed(), "an active app hears the read itself");
    }

    @Test
    void aReadOfAnOlderMessageReadsNoFurther() {
        String sid = "<stanza-id xmlns='urn:xmpp:sid:0' by='" + ROOM + "' id='%s'/>";
        ann.inRoom("carol", body("1") + sid.formatted("A1"));
        ann.pass(25_000);
        ann.inRoom("carol", body("2") + sid.formatted("A2"));
        ann.pushed();
        Activity.Read older = new Activity.Read(ROOM, "A1");
        ann.decider.active("ann", "laptop", new Activity(List.of(older), null, null, null));
        assertEquals(List.of(), ann.pushed());
        ann.pass(25_000);
        ann.inRoom("carol", body("3") + sid.formatted("A3"));
        assertEquals(List.of("tok message " + ROOM + " 3"), ann.pushed(), "the count stays");
        ann.decider.active("ann", "laptop", new Activity(List.of(new Activity.Read(ROOM, "A3")), null, null, null));
        assertEquals(List.of("tok read " + ROOM), ann.pushed());
        ann.now += 200_000;
        ann.inRoom("carol", body("4") + sid.formatted("A4"));
        ann.pushed();
        ann.decider.active("ann", "laptop", new Activity(List.of(new Activity.Read(ROOM, "unknown")), null, null, null));
        assertEquals(List.of("tok read " + ROOM), ann.pushed(), "one never pushed is a read as any");
    }

    @Test
    void aLatePushForAMessageReadSinceIsNone() {
        ann.devices.put("phone", Device.AWAY);
        Event e = from(BOB, "late");
        ann.now += 1000;
        ann.reads("laptop", "bob@example.com");
        ann.now += 4000;
        ann.decider.queued("ann", "phone", e);
        assertEquals(List.of(), ann.pushed());
        ann.now += 200_000;
        ann.decider.queued("ann", "phone", from(BOB, "after"));
        assertEquals(1, ann.pushed().size());
    }

    // ---- calls --------------------------------------------------------------

    @Test
    void aCallRingsWhoTakesCallsAndIsNeverHeld() {
        ann.enable("tablet", "tab");
        ann.enable("phone", "kit", "apushCalls=only");
        ann.comes(BOB);
        ann.pushed();
        ann.comes(BOB, jmi("propose", "c1"));
        assertEquals("voip", ann.pushes.get(0).fields().get("apushKind"));
        assertFalse(ann.pushes.get(0).fields().containsKey("last-message-body"));
        JSONObject s = ann.pushes.get(0).summary();
        assertEquals("c1 [\"audio\"]", s.getString("id") + " " + s.getJSONArray("media"));
        assertEquals(List.of("tok call bob@example.com", "kit call bob@example.com"), ann.pushed());
        ann.comes(CAROL);
        assertEquals(List.of("tok message carol@example.com 1", "tab message carol@example.com 1"), ann.pushed(), "nothing but calls to PushKit");
    }

    @Test
    void aCallAnsweredElsewhereOrGivenUpIsOverOnce() {
        ann.enable("tablet", "tab", "apushCalls=also");
        ann.comes(BOB, jmi("propose", "c1"));
        ann.pushed();
        ann.sends("tablet", BOB, jmi("proceed", "c1"));
        assertEquals(1, ann.pushes.size());
        assertEquals("callend", ann.pushes.get(0).fields().get("apushKind"));
        JSONObject s = ann.only();
        assertEquals("c1 elsewhere bob@example.com", s.getString("id") + " " + s.getString("reason") + " " + s.getString("chat"));
        ann.decider.retracted("ann", "bob@example.com", "c1", false);
        assertEquals(List.of(), ann.pushed());

        ann.comes(BOB, jmi("propose", "c2"));
        ann.pushed();
        ann.decider.retracted("ann", "eve@example.com", "c2", false);
        assertEquals(List.of(), ann.pushed(), "not the caller's word");
        ann.decider.retracted("ann", "bob@example.com", "c2", false);
        assertEquals(List.of("tok callend bob@example.com", "tab callend bob@example.com"), ann.pushed());
    }

    @Test
    void aCallOverBeforeItsPushRingsNothing() {
        ann.devices.put("phone", Device.AWAY);
        Event call = event(stanza(BOB, ANN, "chat", "m", jmi("propose", "c1")), ann.now);
        ann.decider.retracted("ann", "eve@example.com", "c1", false);
        ann.decider.retracted("ann", "bob@example.com", "c1", false);
        ann.decider.queued("ann", "phone", call);
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void pushKitIsToldOfACallsEndOnlyWhileItsAppIsNot() {
        ann.enable("phone", "kit", "apushCalls=only");
        ann.comes(BOB, jmi("propose", "c1"));
        ann.pushed();
        ann.devices.put("phone", Device.ACTIVE);
        ann.decider.retracted("ann", "bob@example.com", "c1", false);
        assertEquals(List.of("tok callend bob@example.com"), ann.pushed());
    }

    @Test
    void aFloodOfCallsOrSendersIsNoFloodOfPushes() {
        for (int i = 0; i < 500; i++) {
            ann.comes(BOB, jmi("propose", "c" + i));
            ann.comes("u" + i + "@evil.example/x");
        }
        assertEquals(20, ann.pushes.stream().filter(p -> p.kind().equals("call")).count());
        assertEquals(60, ann.pushes.stream().filter(p -> p.kind().equals("message")).count());
        ann.pushed();
        ann.now += 10_000;
        ann.comes(CAROL);
        assertEquals(1, ann.pushed().size());
    }

    // ---- without a key --------------------------------------------------------

    @Test
    void withoutAKeyAPushSaysOnlyThatSomethingCame() {
        assertNull(ann.decider.enable("ann", "phone", PUSH, "tok", form("apushCalls=also", "apushRead=1")));
        ann.comes(BOB);
        ann.comes(BOB, jmi("propose", "c1"));
        assertEquals(2, ann.pushes.size());
        assertFalse(ann.pushes.get(0).fields().containsKey("apushEncrypted"));
        assertEquals("New message", ann.pushes.get(0).fields().get("last-message-body"));
        assertEquals("voip New message", ann.pushes.get(1).fields().get("apushKind") + " " + ann.pushes.get(1).fields().get("last-message-body"));
        ann.pushes.clear();
        ann.reads("laptop", "bob@example.com");
        ann.decider.retracted("ann", "bob@example.com", "c1", false);
        assertEquals(List.of(), ann.pushed(), "a read or a call's end says nothing without a key");
    }

    // ---- an App Server away -----------------------------------------------------

    @Test
    void whileTheAppServerIsAwayTheLatestOfAChatAndACallWait() {
        ann.away.add(PUSH);
        ann.comes(BOB);
        ann.comes(BOB);
        ann.comes(CAROL);
        ann.comes(BOB, jmi("propose", "c1"));
        ann.pass(20_000);
        assertEquals(List.of(), ann.pushed());
        ann.away.clear();
        ann.pass(1_000);
        assertEquals(List.of("tok message bob@example.com 2", "tok message carol@example.com 1", "tok call bob@example.com"), ann.pushed());
        ann.pass(30_000);
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void whatWaitedIsDecidedAgain() {
        ann.away.add(PUSH);
        ann.comes(BOB);
        ann.comes(CAROL);
        ann.comes(BOB, jmi("propose", "c1"));
        ann.comes(BOB, jmi("propose", "c2"));
        ann.now += 1000;
        ann.reads("laptop", "bob@example.com");
        ann.decider.retracted("ann", "bob@example.com", "c1", false);
        ann.enable("phone", "tok", "apushMuted=carol@example.com", "apushCalls=also");
        ann.away.clear();
        ann.pass(1_000);
        assertEquals(List.of("tok call bob@example.com"), ann.pushed());
    }

    @Test
    void aHeldPushThatFailsTakesNoOtherWithIt() {
        ann.away.add(PUSH);
        ann.decider.stands("ann", event(stanza("bad@conference.example.com/x", ANN, "groupchat", "b1", body("hi")), ann.now()));
        ann.comes(BOB);
        ann.broken.add("bad@conference.example.com");
        ann.away.clear();
        ann.pass(1_000);
        assertEquals(List.of("tok message bob@example.com 1"), ann.pushed());
        ann.comes("carol@example.com/x");
        assertEquals(1, ann.pushed().size());
    }

    @Test
    void whatWaitedTooLongIsDropped() {
        ann.away.add(PUSH);
        ann.comes(BOB);
        ann.comes(BOB, jmi("propose", "c1"));
        ann.pass(61_000);
        assertEquals(1, ann.decider.parked(), "the call");
        ann.pass(61_000);
        assertEquals(0, ann.decider.parked());
        ann.away.clear();
        ann.pass(1_000);
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void manyThatWaitedGoPacedAndNoMoreWaitThanFit() {
        ann.away.add(PUSH);
        for (int i = 0; i < 40; i++) {
            ann.comes("u" + i + "@example.com/x");
        }
        ann.away.clear();
        ann.pass(250);
        assertEquals(Decider.PACE, ann.pushed().size());
        ann.pass(1_000);
        assertEquals(40 - Decider.PACE, ann.pushed().size());
        ann.away.add(PUSH);
        for (int i = 0; i < Decider.PARKED_MAX + 100; i++) {
            ann.comes("w" + i + "@example.com/x");
        }
        assertEquals(Decider.PARKED_MAX, ann.decider.parked());
    }

    @Test
    void aWindowThatClosesWhileTheAppServerIsAwayWaitsToo() {
        ann.comes(BOB);
        ann.comes(BOB);
        ann.pushed();
        ann.away.add(PUSH);
        ann.pass(25_000);
        assertEquals(List.of(), ann.pushed());
        ann.away.clear();
        ann.pass(500);
        assertEquals(List.of("tok message bob@example.com 2"), ann.pushed());
    }

    // ---- other clients --------------------------------------------------------

    @Test
    void anotherClientsRegistrationIsToldThatAMessageCameAndNoMore() {
        ann = new Fakes();
        assertNull(ann.decider.enable("ann", "conv", "push.elsewhere.example", "x", form("secret=s")));
        ann.devices.put("laptop", Device.ACTIVE);
        ann.sends("laptop", BOB, TYPING);
        ann.comes(BOB);
        ann.comes(BOB);
        ann.comes(BOB, jmi("propose", "c1"));
        ann.comes(BOB, "<received xmlns='urn:xmpp:receipts' id='x'/>");
        // two messages; a call and a receipt say nothing
        assertEquals(List.of(true, true, false, false), ann.pushes.stream().map(p -> p.xml().equals(Summary.placeholder().asXML())).toList());
        assertEquals(List.of(4, 4, 0, 0), ann.pushes.stream().map(p -> p.fields().size()).toList());
        assertEquals(List.of(true, true, true, false), ann.pushes.stream().map(Fakes.Push::told).toList());
        assertEquals(List.of("x contentless", "x contentless", "x contentless", "x contentless"), ann.pushed());
        ann.comes(BOB, TYPING);
        ann.devices.put("conv", Device.ACTIVE);
        ann.comes(BOB);
        assertEquals(List.of(), ann.pushed(), "its session took it");
        ann.decider.queued("ann", "conv", from(BOB, "slow"));
        assertEquals(1, ann.pushed().size(), "and did not say so in time");
        ann.devices.put("conv", Device.HELD);
        ann.decider.queued("ann", "conv", from(BOB, "held"));
        assertEquals(1, ann.pushed().size());
    }

    @Test
    void anotherClientsPushHasNeitherTextNorSender() {
        ann = new Fakes();
        assertNull(ann.decider.enable("ann", "conv", "push.elsewhere.example", "x", form("secret=s")));
        ann.comes(BOB, body("a secret word"));
        ann.inRoom("carol", body("another secret"));
        ann.comes(BOB, body("a mended secret") + "<replace xmlns='urn:xmpp:message-correct:0' id='m1'/>");
        assertEquals(3, ann.pushes.size());
        for (Fakes.Push p : ann.pushes) {
            assertEquals(Summary.placeholder().asXML(), p.xml());
            for (String never : List.of("secret", "word", "bob", "carol", "lounge", "conference")) {
                assertFalse(p.xml().contains(never), never);
            }
        }
        ann.pushed();
        ann.comes(BOB, "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'/><payload>AAAA</payload></encrypted>");
        assertEquals(Summary.placeholder().asXML(), ann.pushes.remove(0).xml(), "encrypted, with no text beside it");
        // no body, or one marked as nothing to push
        ann.comes(BOB, "<body/>");
        ann.comes(BOB, body("a hint") + "<no-push xmlns='https://ns.another.im/hints/0'/>");
        assertTrue(ann.pushes.stream().allMatch(p -> p.xml().isEmpty()), "" + ann.pushes);
    }

    // ---- requests, wakes ------------------------------------------------------

    @Test
    void aSubscriptionRequestIsPushedOnceUntilAnswered() {
        ann.enable("tablet", "tab");
        ann.enable("phone", "kit", "apushCalls=only");
        ann.devices.put("tablet", Device.ACTIVE);
        ann.decider.asked("ann", "carol@example.net", "Caz", "Hi");
        assertFalse(ann.pushes.get(0).fields().containsKey("apushKind"));
        assertFalse(ann.pushes.get(0).fields().containsKey("apushCollapse"));
        assertEquals(Map.of("v", 2, "kind", "subscribe", "account", ANN, "chat", "carol@example.net",
            "name", "carol@example.net", "claimed", "Caz", "status", "Hi"),
            ann.only().toMap());
        ann.decider.asked("ann", "carol@example.net", "Caz", "Hi");
        assertEquals(List.of(), ann.pushed());
        ann.decider.answeredRequest("ann", "carol@example.net");
        ann.decider.asked("ann", "carol@example.net", null, null);
        assertEquals(1, ann.pushed().size());
    }

    @Test
    void aRequestNotPushedIsPushedNextTime() {
        ann.devices.put("phone", Device.ACTIVE);
        ann.decider.asked("ann", "carol@example.net", null, null);
        ann.devices.clear();
        ann.decider.asked("ann", "carol@example.net", null, null);
        assertEquals(1, ann.pushed().size());
        ann.enable("phone", "tok", "apushMuted=dave@example.net");
        ann.decider.asked("ann", "dave@example.net", null, null);
        assertEquals(List.of(), ann.pushed());
    }

    @Test
    void aHeldSessionsDeviceIsWokenButNotPushKit() {
        ann.enable("phone", "kit", "apushCalls=only");
        ann.decider.wake("ann", "phone");
        assertEquals("wake", ann.pushes.get(0).fields().get("apushKind"));
        assertFalse(ann.pushes.get(0).told());
        assertEquals(List.of("tok wake"), ann.pushed());
    }
}
