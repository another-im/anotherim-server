/*
 * Copyright (C) 2026 Paavel A.
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package im.another.openfire.server.push;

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
import static im.another.openfire.server.push.Fakes.reg;
import static im.another.openfire.server.push.Fakes.stanza;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Mutes and mentions: mod_apush_tests' filter, mentions, captions, nick_in_text, markup_mentions, quiet_chats. */
class RulesTest {
    private static final String OMEMO = "<encrypted xmlns='eu.siacs.conversations.axolotl'><payload>x</payload></encrypted>";
    private static final String MUC_USER = "<x xmlns='http://jabber.org/protocol/muc#user'/>";
    private static final String HINT = "<no-push xmlns='https://ns.another.im/hints/0' kind='caption'/>";
    private static final String CAPTION = "<attach-to xmlns='urn:xmpp:message-attaching:1' id='A'/>"
        + "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'><body/></fallback>";

    private final Fakes server = new Fakes();

    private String is(Registration r, Event e) {
        return Rules.filter(r, e, Rules.mentions(r, e, ANN, server), ANN, START / 1000).name();
    }

    private static String reference(String uri) {
        return "<reference xmlns='urn:xmpp:reference:0' type='mention' uri='" + uri + "'/>";
    }

    private static String reply(String to) {
        return "<reply xmlns='urn:xmpp:reply:0' to='" + to + "' id='r'/>";
    }

    private static String mention(String attrs, String inner) {
        return "<mention xmlns='urn:xmpp:mentions:0' " + attrs + ">" + inner + "</mention>";
    }

    @Test
    void aMutedChatIsNoPushUntilItsTime() {
        Registration r = reg("apushMuted=bob@example.com", "apushMuted=carol@example.com 1800000000",
            "apushMuted=dave@example.com 1600000000", "apushMuted=" + ROOM);
        assertEquals("MUTED", is(r, chat("bob@example.com/x", body("hi"))));
        assertEquals("MUTED", is(r, chat("carol@example.com/x", body("hi"))));
        assertEquals("PUSH", is(r, chat("dave@example.com/x", body("hi"))));
        assertEquals("PUSH", is(r, chat("erin@example.com/x", body("hi"))));
        assertEquals("MUTED", is(r, group("carol", body("hi"))));
        assertEquals("PUSH", is(r, chat(ROOM + "/carol", body("psst") + MUC_USER)));
    }

    @Test
    void aMentionsOnlyRoomPushesExplicitMentions() {
        Registration r = reg("apushMentionsOnly=" + ROOM + " Ann");
        for (String none : List.of(body("hey @ann: look"), body("Ann, hi"), body("Ann") + OMEMO,
            body("x") + reference("xmpp:" + ROOM + "/Bob"), body("x") + reference("xmpp:bob@example.com"),
            body("x") + reference("xmpp:" + ROOM + "/Ann").replace("'mention'", "'data'"),
            body("x") + mention("jid='bob@example.com'", ""), body("x") + mention("jid='@@'", ""),
            body("x") + mention("mentions='urn:xmpp:mentions:0#moderators'", ""),
            body("x") + mention("jid='" + ANN + "'", "<noping/>"),
            body("x") + mention("mentions='urn:xmpp:mentions:0#channel'", "<active/>"),
            body("x") + mention("occupantid='abc'", ""), body("x") + reply(ROOM + "/Bob"), body("x") + reply(""))) {
            assertEquals("NO_MENTION", is(r, group("carol", none)), none);
        }
        for (String ours : List.of(body("x") + reference("xmpp:" + ROOM + "/%41nn?message"), body("x") + reference(ROOM + "/Ann"),
            body("x") + reference("xmpp:" + ANN), OMEMO + reference(ROOM + "/Ann"), body("x") + mention("jid='" + ANN + "'", ""),
            body("x") + mention("jid='" + ANN + "/laptop'", ""), body("x") + mention("mentions='urn:xmpp:mentions:0#channel'", ""),
            body("x") + mention("mentions='urn:xmpp:mentions:0#channel'", "<other/>"),
            body("x") + mention("occupantid='occupant-ann'", ""), body("x") + reply(ROOM + "/Ann"), OMEMO + reply(ANN))) {
            assertEquals("MENTION", is(r, group("carol", ours)), ours);
        }
        // a room on every message has its mentions too
        Registration all = reg();
        assertEquals("PUSH", is(all, group("carol", body("x"))));
        assertEquals("MENTION", is(all, group("carol", body("x") + reference("xmpp:" + ANN))));
        assertEquals("PUSH", is(all, chat("bob@example.com/x", body("x") + mention("mentions='urn:xmpp:mentions:0#channel'", ""))));
    }

    @Test
    void ourOwnMessageBackFromTheRoomIsNoMention() {
        Registration r = reg("apushMentionsOnly=" + ROOM + " Ann");
        String all = body("all") + mention("mentions='urn:xmpp:mentions:0#channel'", "");
        assertEquals("NO_MENTION", is(r, group("Ann", all)));
        assertEquals("NO_MENTION", is(r, group("AnnOther", all + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-ann'/>")));
        assertEquals("MENTION", is(r, group("carol", all + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='occupant-carol'/>")));
    }

    @Test
    void xep0513InAMarkupSpan() {
        Registration r = reg("apushMentionsOnly=" + ROOM + " Ann");
        java.util.function.UnaryOperator<String> span = attrs -> body("@all") + "<markup xmlns='urn:xmpp:markup:0'><span start='0' end='4'>"
            + mention(attrs, "") + "</span></markup>";
        assertEquals("MENTION", is(r, group("carol", span.apply("type='urn:xmpp:mentions:0#channel'"))));
        assertEquals("NO_MENTION", is(r, group("carol", span.apply("type='urn:xmpp:mentions:0#channel' active='true'"))));
        assertEquals("MENTION", is(r, group("carol", span.apply("type='urn:xmpp:mentions:0#occupant' target='occupant-ann'"))));
        assertEquals("NO_MENTION", is(r, group("carol", span.apply("type='urn:xmpp:mentions:0#occupant' target='abc'"))));
        assertEquals("NO_MENTION", is(r, group("carol", span.apply("type='urn:xmpp:mentions:0#moderators'"))));
    }

    @Test
    void aCaptionOrAHintedMessagePushesOnlyWhenItIsForUs() {
        Registration rooms = reg("apushMentionsOnly=" + ROOM + " Ann");
        assertEquals("CAPTION", is(reg(), chat("bob@example.com/x", body("Holidays") + CAPTION)));
        assertEquals("PUSH", is(reg(), chat("bob@example.com/x", body("x") + CAPTION + reply(ANN))));
        assertEquals("CAPTION", is(reg(), group("carol", body("Holidays") + CAPTION)));
        assertEquals("MENTION", is(reg(), group("carol", body("x") + CAPTION + reference("xmpp:" + ANN))));
        assertEquals("NO_PUSH_HINT", is(reg(), group("carol", body("x") + HINT)));
        assertEquals("NO_PUSH_HINT", is(reg(), group("carol", body("x") + HINT + reply(ROOM + "/Ann"))));
        assertEquals("PUSH", is(rooms, chat(ROOM + "/carol", body("x") + MUC_USER + HINT + reply(ROOM + "/Ann"))));
        assertEquals("NO_PUSH_HINT", is(rooms, chat(ROOM + "/carol", body("x") + MUC_USER + HINT + reply(ROOM + "/Bob"))));
        assertEquals("NO_PUSH_HINT", is(rooms, chat(ROOM + "/carol", body("x") + MUC_USER + HINT)));
    }

    @Test
    void aQuietChatIsPushedQuietlyAndRingsForAMention() {
        Registration r = reg("apushQuiet=bob@example.com", "apushQuiet=" + ROOM + " Ann", "apushQuiet=@@");
        assertEquals("QUIET", is(r, chat("bob@example.com/x", body("hi"))));
        assertEquals("PUSH", is(r, chat("erin@example.com/x", body("hi"))));
        assertEquals("QUIET", is(r, group("carol", body("@Ann look"))));
        assertEquals("MENTION", is(r, group("carol", body("x") + reference("xmpp:" + ROOM + "/Ann"))));
        assertEquals("PUSH", is(r, chat(ROOM + "/carol", body("psst") + MUC_USER)));
        assertEquals("MUTED", is(reg("apushQuiet=bob@example.com", "apushMuted=bob@example.com"), chat("bob@example.com/x", body("hi"))));
    }

    @Test
    void aForwardedMentionCountsFromARoomTheUserKnows() {
        Event e = event(stanza(MUX_ROOM, ANN, "normal", "w", "<mentions xmlns='urn:xmpp:mmn:0'><forwarded xmlns='urn:xmpp:forward:0'>"
            + stanza(MUX_ROOM + "/carol", MUX_ROOM, "groupchat", "i", body("look")).asXML() + "</forwarded></mentions>"), START);
        assertEquals("MENTION", is(reg("apushMentionsOnly=" + MUX_ROOM + " Ann"), e));
        assertEquals("PUSH", is(reg(), e));
        server.bookmarks.put(MUX_ROOM, "Project");
        assertEquals("MENTION", is(reg(), e));
        assertEquals("MUTED", is(reg("apushMuted=" + MUX_ROOM), e));
    }

    @Test
    void ourNickInTheTextCountsOnlyForWhoAskedForIt() {
        assertEquals("NO_MENTION", is(reg("apushMentionsOnly=" + ROOM + " Max"), group("carol", body("Privet, Max"))));
        Registration r = reg("apushMentionsOnly=" + ROOM + " Max", "apushNickMentions=1");
        assertEquals("MENTION", is(r, group("carol", body("Privet, Max"))));
        assertEquals("MENTION", is(r, group("carol", body("max, look") + CAPTION)));
        assertEquals("NO_MENTION", is(r, group("carol", body("Max") + OMEMO)));
    }

    private static boolean found(String text, String nick, List<String> present) {
        return NickInText.found(text, nick, () -> present);
    }

    @Test
    void aNickIsAWholeWordOutsideLinksAndCode() {
        for (String text : List.of("Privet, Max", "@max look", "  Max: look", "max, look", "hi MAX!", "ну, Max?", "`code` and max",
            "```\nx\n```\nmax")) {
            assertTrue(found(text, "Max", null), text);
        }
        for (String text : List.of("see https://example.com/max-bridge", "see https://social.example/@max", "www.max.example",
            "xmpp:max@example.com", "mailto:max@example.com", "run `max`", "run ``max -v``", "```\nmax\n```\nok", "```sh\nmax --help",
            "Maximum", "Maxi", "Maximilian: no", "")) {
            assertFalse(found(text, "Max", null), text);
        }
    }

    @Test
    void aLongerNickWrittenWholeIsAnothers() {
        for (String text : List.of("@ann.bee look", "@Ann-Marie look", "ask ann.bee")) {
            assertFalse(found(text, "ann", null), text);
        }
        for (String text : List.of("@Ann Bee look", "@ann, hi", "ann: hi", "@ann. ok", "look, @ann-", "@ann.bee or @ann", "hi ann")) {
            assertTrue(found(text, "ann", null), text);
        }
        List<String> them = List.of("ann", "Ann Bee", "ann.bee", "Ann-Marie", "carol", "a");
        for (String text : List.of("@ann.bee look", "@Ann-Marie look", "@Ann Bee look", "@ANN BEE", "hi Ann Bee", "ann.bee: x")) {
            assertFalse(found(text, "ann", them), text);
        }
        for (String text : List.of("@ann look", "ann: hi", "@Ann Beer", "@ann.bee and @ann", "hi ann")) {
            assertTrue(found(text, "ann", them), text);
        }
        assertFalse(found("hi Lee Ann", "ann", List.of("Lee Ann")));
        assertTrue(found("Lee Ann and ann", "ann", List.of("Lee Ann")));
        assertTrue(found("@ann.bee", "ann", List.of()));
        assertFalse(NickInText.found("hi annabel", "ann", () -> {
            throw new AssertionError("asked");
        }));
        assertTrue(found("@a.(b\\E* hi", "a.(b\\E*", List.of("a.(b\\E*x")));
        assertFalse(found("@aX(b", "a.(b", List.of()));
        assertFalse(found("@a.(b) x", "a.(b", List.of("a.(b)", "[")));
    }

    @Test
    void aHostileTextTakesNoTime() {
        long t0 = System.nanoTime();
        for (String text : List.of("`".repeat(8192), "a`".repeat(4096), "a".repeat(8192), "a.".repeat(4096) + "://",
            "ann ".repeat(2048), "```\n".repeat(2048), "`a``b```c````d".repeat(585))) {
            found(text, "ann", List.of("ann bee", "x ann", "ann ann ann"));
            found(text, "a".repeat(1000) + "b", null);
        }
        assertTrue(System.nanoTime() - t0 < 3_000_000_000L);
    }
}
