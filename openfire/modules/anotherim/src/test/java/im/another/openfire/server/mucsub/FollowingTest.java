/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import im.another.openfire.server.common.Kicks;
import im.another.openfire.server.mucsub.Followers.Follower;
import org.dom4j.DocumentException;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.jivesoftware.openfire.muc.Affiliation;
import org.jivesoftware.openfire.muc.ForbiddenException;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;

import java.sql.SQLException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.*;

/** What prosody/modules/mod_muc_sub/test has, by the same rules. */
class FollowingTest {
    private static final String ANN = "ann@example.com";
    private static final String SID = "<stanza-id xmlns='urn:xmpp:sid:0' by='%s' id='A1'/>";

    private static final class FakeRoom implements Room {
        final String address;
        final Map<String, Affiliation> affiliations = new HashMap<>(Map.of("owner@example.com", Affiliation.owner));
        final Set<String> in = new HashSet<>();
        final Map<String, String> reserved = new HashMap<>();
        final Map<String, String> nicks = new HashMap<>();
        final List<String> said = new ArrayList<>();
        final Set<String> barred = new HashSet<>();
        boolean membersOnly;
        boolean locked;
        boolean asks;
        boolean archived = true;
        boolean moderated;
        String password;

        FakeRoom(String name) {
            address = name + "@conference.example.com";
        }

        @Override
        public String address() {
            return address;
        }

        @Override
        public Affiliation affiliation(JID user) {
            return affiliations.getOrDefault(user.toBareJID(), Affiliation.none);
        }

        @Override
        public boolean isMembersOnly() {
            return membersOnly;
        }

        @Override
        public boolean isLocked() {
            return locked;
        }

        @Override
        public String password() {
            return password;
        }

        @Override
        public boolean asks(JID user) {
            return asks;
        }

        @Override
        public boolean isArchived() {
            return archived;
        }

        @Override
        public Set<String> here() {
            return in.stream().map(a -> new JID(a).toBareJID()).collect(Collectors.toSet());
        }

        @Override
        public boolean isIn(JID user) {
            return in.contains(user.toString());
        }

        @Override
        public boolean isModerator(JID user) {
            return affiliation(user) == Affiliation.owner;
        }

        @Override
        public boolean isReserved(String nick, JID user) {
            return reserved.containsKey(nick) && !reserved.get(nick).equals(user.toBareJID());
        }

        @Override
        public boolean isBarred(String nick, JID user) {
            return barred.contains(nick);
        }

        @Override
        public boolean isTaken(String nick, JID user) {
            return nicks.containsKey(nick) && !nicks.get(nick).equals(user.toBareJID());
        }

        @Override
        public void say(Message message, String nick, JID user) throws ForbiddenException {
            if (moderated && affiliation(user) == Affiliation.none) {
                throw new ForbiddenException();
            }
            said.add(nick + ": " + message.getBody());
        }
    }

    private final Set<String> table = new HashSet<>();
    private boolean down;
    private final Followers followers = new Followers() {
        @Override
        void store(String room, String person, Follower f) throws SQLException {
            if (down) {
                throw new SQLException("away", "08006");
            }
            table.add(room + " " + person);
        }

        @Override
        void erase(String which, Object... args) throws SQLException {
            if (down) {
                throw new SQLException("away", "08006");
            }
            table.removeIf(row -> which.startsWith("room = ? AND") ? row.equals(args[0] + " " + args[1])
                : which.startsWith("room") ? row.startsWith(args[0] + " ") : row.endsWith(" " + args[0]));
        }
    };
    private final List<Packet> sent = new ArrayList<>();
    private final Set<String> online = new HashSet<>();
    private final Set<String> faulty = new HashSet<>();
    private JID sender;
    private int failed;
    private long now = 1_000_000;
    private final Set<String> accounts = new HashSet<>(Set.of(ANN, "bob@example.com", "owner@example.com"));
    private final Following following = new Following(followers, u -> u.getDomain().equals("example.com"),
        u -> accounts.contains(u.toBareJID()), u -> online.contains(u.toBareJID()), this::route, () -> now);
    private final FakeRoom room = new FakeRoom("hall");

    private void route(Packet packet) {
        if (faulty.contains(packet.getTo().toString())) {
            throw new IllegalStateException("some interceptor's fault");
        }
        sent.add(packet);
    }

    private static Element parse(String xml) {
        try {
            return DocumentHelper.parseText(xml).getRootElement();
        } catch (DocumentException e) {
            throw new IllegalArgumentException(xml, e);
        }
    }

    private IQ ask(FakeRoom room, String to, String from, String type, String xml) {
        return following.handle(new IQ(parse("<iq xmlns='jabber:client' type='" + type + "' id='1' from='" + from + "' to='" + to + "'>" + xml + "</iq>")), room);
    }

    private static String result(IQ iq) {
        return iq.getError() == null ? "result" : iq.getError().getCondition().toXMPP();
    }

    private String subscribe(FakeRoom room, String from, String attributes, String... nodes) {
        return result(ask(room, room.address, from, "set", "<subscribe xmlns='urn:xmpp:mucsub:0' " + attributes + ">"
            + List.of(nodes).stream().map(n -> "<event node='urn:xmpp:mucsub:nodes:" + n + "'/>").collect(Collectors.joining()) + "</subscribe>"));
    }

    private String subscribe(FakeRoom room, String from) {
        return subscribe(room, from, "nick='" + new JID(from).getNode() + "'", "messages");
    }

    private String unsubscribe(FakeRoom room, String from, String attributes) {
        return result(ask(room, room.address, from, "set", "<unsubscribe xmlns='urn:xmpp:mucsub:0' " + attributes + "/>"));
    }

    private String list(FakeRoom room, String from) {
        IQ answer = ask(room, room == null ? "conference.example.com" : room.address, from, "get", "<subscriptions xmlns='urn:xmpp:mucsub:0'/>");
        return answer.getError() != null ? result(answer) : answer.getChildElement().elements("subscription").stream()
            .map(e -> e.attributeValue("jid") + "=" + e.attributeValue("nick")).collect(Collectors.joining(" "));
    }

    private Message line(String inner) {
        return new Message(parse("<message type='groupchat' id='m' from='" + room.address + "/bob' to='" + room.address + "'>" + inner + "</message>"));
    }

    /** To whom a line goes. */
    private String out(FakeRoom room, String inner) {
        sent.clear();
        failed = following.out(room, line(inner), room.here(), sender);
        return sent.stream().map(p -> p.getTo().toString()).collect(Collectors.joining(" "));
    }

    // ---- following ------------------------------------------------------------

    @Test
    void anOpenRoomIsFollowedFromOutside() {
        IQ answer = ask(room, room.address, ANN + "/phone", "set", "<subscribe xmlns='urn:xmpp:mucsub:0' nick='ann'>"
            + "<event node='urn:xmpp:mucsub:nodes:presence'/><event node='urn:xmpp:mucsub:nodes:messages'/></subscribe>");
        assertEquals("<subscribe xmlns=\"urn:xmpp:mucsub:0\" nick=\"ann\"><event node=\"urn:xmpp:mucsub:nodes:messages\"/></subscribe>",
            answer.getChildElement().asXML());
        assertEquals(IQ.Type.result, answer.getType());
        assertEquals(room.address + "=ann", list(null, ANN + "/desk"));
        assertEquals("", list(null, "bob@example.com/x"));
        assertEquals("result", subscribe(room, ANN + "/desk", "nick='anna'"));
        assertEquals(room.address + "=anna", list(null, ANN + "/desk"));
        assertEquals(Set.of(room.address + " " + ANN), table);
    }

    @Test
    void whatIsRefused() {
        assertEquals("feature-not-implemented", subscribe(room, ANN + "/a", "nick='ann'", "presence"));
        for (String nick : List.of("", " ", "a".repeat(256))) {
            assertEquals("jid-malformed", subscribe(room, ANN + "/a", "nick='" + nick + "'"));
        }
        assertEquals("jid-malformed", subscribe(room, ANN + "/a", ""));
        assertEquals("not-allowed", subscribe(room, "owner@example.com/a", "nick='ann' jid='" + ANN + "'"));
        assertEquals("not-allowed", subscribe(room, "guest@example.com/a"));
        assertEquals("item-not-found", result(ask(null, "none@conference.example.com", ANN + "/a", "set", "<subscribe xmlns='urn:xmpp:mucsub:0' nick='a'/>")));
        room.reserved.put("dan", "dan@example.com");
        assertEquals("conflict", subscribe(room, ANN + "/a", "nick='dan'"));
        room.barred.add("ann");
        assertEquals("not-acceptable", subscribe(room, ANN + "/a"));
        room.barred.clear();
        room.nicks.put("ann", "bob@example.com");
        assertEquals("conflict", subscribe(room, ANN + "/a"));
        room.nicks.clear();
        room.locked = true;
        assertEquals("item-not-found", subscribe(room, ANN + "/a"));
        assertEquals(Set.of(), table);
        room.locked = false;
        down = true;
        assertEquals("internal-server-error", subscribe(room, ANN + "/a"));
        assertFalse(followers.any(room.address));
    }

    @Test
    void noTwoFollowUnderOneNick() {
        assertEquals("result", subscribe(room, ANN + "/a"));
        assertEquals("conflict", subscribe(room, "bob@example.com/a", "nick='Ann'"));
        assertEquals("result", subscribe(room, "bob@example.com/a"));
        assertEquals("conflict", subscribe(room, "bob@example.com/a", "nick='ann'"));
        room.affiliations.put(ANN, Affiliation.outcast);
        assertEquals("result", subscribe(room, "bob@example.com/a", "nick='ann'")); // who may no longer holds none
    }

    @Test
    void theListIsForModerators() {
        subscribe(room, ANN + "/a");
        assertEquals("forbidden", list(room, ANN + "/a"));
        assertEquals(ANN + "=ann", list(room, "owner@example.com/a"));
        assertEquals("forbidden", unsubscribe(room, "bob@example.com/a", "jid='" + ANN + "'"));
        assertEquals("jid-malformed", unsubscribe(room, ANN + "/a", "jid='a@b@c'"));
        assertEquals(ANN + "=ann", list(room, "owner@example.com/a"));
        assertEquals("result", unsubscribe(room, "owner@example.com/a", "jid='" + ANN + "'"));
        assertEquals("result", unsubscribe(room, ANN + "/a", ""));
        assertEquals(Set.of(), table);
        assertEquals("", list(null, ANN + "/a"));
    }

    @Test
    void behindAProofOfWorkOneComesInFirst() {
        room.asks = true;
        assertEquals("not-authorized", subscribe(room, ANN + "/a"));
        room.in.add(ANN + "/a");
        assertEquals("result", subscribe(room, ANN + "/a"));
        room.in.clear();
        assertEquals("result", subscribe(room, ANN + "/a", "nick='anna'"));
    }

    // ---- the lines ------------------------------------------------------------

    @Test
    void aLineGoesToWhoFollowsAndHasNoDeviceThere() throws Exception {
        subscribe(room, ANN + "/a");
        subscribe(room, "bob@example.com/a");
        room.in.add("bob@example.com/desk");
        assertEquals(ANN, out(room, "<body>hi</body>" + SID.formatted("else@where") + SID.formatted(room.address)));
        Message wrapper = (Message) sent.get(0);
        assertEquals(room.address, wrapper.getFrom().toString());
        assertEquals("A1", wrapper.getID());
        assertNotNull(wrapper.getChildElement("store", "urn:xmpp:hints"));
        Element items = wrapper.getChildElement("event", "http://jabber.org/protocol/pubsub#event").element("items");
        assertEquals("urn:xmpp:mucsub:nodes:messages", items.attributeValue("node"));
        assertEquals("A1", items.element("item").attributeValue("id"));
        Element line = items.element("item").elements().get(0);
        assertEquals("jabber:client message groupchat " + room.address + "/bob " + ANN + " jabber:client",
            line.getNamespaceURI() + " " + line.getName() + " " + line.attributeValue("type") + " " + line.attributeValue("from") + " "
                + line.attributeValue("to") + " " + line.elements().get(0).getNamespaceURI());
        assertFalse(wrapper.toXML().contains("xmlns=\"\""), wrapper.toXML());
        room.in.add(ANN + "/desk");
        assertEquals("", out(room, "<body>hi</body>"));
    }

    @Test
    void oneThatFailsKeepsItFromNoOther() throws Exception {
        String[] people = {"ann@example.com", "bob@example.com", "owner@example.com"};
        for (String who : people) {
            subscribe(room, who + "/a");
        }
        for (String who : people) {
            faulty.clear();
            faulty.add(who);
            String others = java.util.Arrays.stream(people).filter(p -> !p.equals(who)).collect(Collectors.joining(" "));
            assertEquals(others, out(room, "<body>hi</body>"));
            assertEquals(1, failed);
        }
        faulty.clear();
        assertEquals(String.join(" ", people), out(room, "<body>hi</body>"));
        sender = new JID("owner@example.com/phone"); // his own comes back first
        assertEquals("owner@example.com ann@example.com bob@example.com", out(room, "<body>hi</body>"));
    }

    @Test
    void anEndThatCannotBeWrittenIsAnEnd() throws Exception {
        subscribe(room, ANN + "/a");
        subscribe(room, "bob@example.com/a");
        room.affiliations.put(ANN, Affiliation.outcast);
        down = true;
        assertEquals("bob@example.com", out(room, "<body>hi</body>"));
        assertEquals("false []", in(ANN + "/a"));
        assertEquals("internal-server-error", unsubscribe(room, "bob@example.com/a", ""));
        down = false;
        assertEquals("bob@example.com", out(room, "<body>hi</body>"));
        assertEquals(Set.of(room.address + " bob@example.com"), table);
    }

    @Test
    void whatTheArchiveHasIsNotStoredOfflineToo() throws Exception {
        String ns = "http://jabber.org/protocol/offline";
        subscribe(room, ANN + "/a");
        out(room, "<body>hi</body>");
        assertNotNull(((Message) sent.get(0)).getChildElement("offline", ns));
        online.add(ANN);
        out(room, "<body>hi</body>");
        assertNull(((Message) sent.get(0)).getChildElement("offline", ns));
        online.clear();
        room.archived = false;
        out(room, "<body>hi</body>");
        assertNull(((Message) sent.get(0)).getChildElement("offline", ns));
    }

    @Test
    void whatIsNotArchivedAsksForNoArchive() throws Exception {
        subscribe(room, ANN + "/a");
        assertEquals(ANN, out(room, "<body>hi</body><no-store xmlns='urn:xmpp:hints'/>"));
        assertNull(((Message) sent.get(0)).getChildElement("store", "urn:xmpp:hints"));
        room.archived = false;
        assertEquals(ANN, out(room, "<body>hi</body>"));
        assertNull(((Message) sent.get(0)).getChildElement("store", "urn:xmpp:hints"));
    }

    @Test
    void typingAndASubjectSayNothing() {
        assertFalse(Following.saysSomething(line("<composing xmlns='http://jabber.org/protocol/chatstates'/><thread>t</thread>"
            + SID.formatted(room.address) + "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='o'/><no-store xmlns='urn:xmpp:hints'/>")));
        assertFalse(Following.saysSomething(line("<subject>s</subject>")));
        assertFalse(Following.saysSomething(line("<displayed xmlns='urn:xmpp:chat-markers:0' id='m'/><store xmlns='urn:xmpp:hints'/>")));
        assertFalse(Following.saysSomething(line("<received xmlns='urn:xmpp:receipts' id='m'/>")));
        for (String some : List.of("<body>hi</body>", "<reactions xmlns='urn:xmpp:reactions:0' id='m'/>",
            "<encrypted xmlns='urn:xmpp:omemo:2'/>", "<retract xmlns='urn:xmpp:message-retract:1' id='m'/>")) {
            assertTrue(Following.saysSomething(line(some)), some);
        }
    }

    private String in(String from) {
        sent.clear();
        room.said.clear();
        Message m = new Message(parse("<message type='groupchat' id='m' from='" + from + "' to='" + room.address + "'><body>hi</body></message>"));
        boolean taken = following.in(room, m);
        return taken + " " + room.said + sent.stream().map(p -> " " + p.getTo() + " " + p.getError().getCondition().toXMPP()).collect(Collectors.joining());
    }

    @Test
    void aFollowerWritesFromOutside() throws Exception {
        assertEquals("false []", in(ANN + "/a"));
        subscribe(room, ANN + "/a");
        assertEquals("true [ann: hi]", in(ANN + "/a"));
        room.nicks.put("ann", ANN); // her other device
        assertEquals("true [ann: hi]", in(ANN + "/a"));
        room.nicks.put("ann", "bob@example.com");
        assertEquals("true [] " + ANN + "/a conflict", in(ANN + "/a"));
        room.nicks.clear();
        room.moderated = true;
        assertEquals("true [] " + ANN + "/a forbidden", in(ANN + "/a"));
        room.in.add(ANN + "/a");
        assertEquals("false []", in(ANN + "/a")); // the room's own
        room.in.clear();
        room.affiliations.put(ANN, Affiliation.outcast);
        assertEquals("false []", in(ANN + "/a"));
        assertEquals(Set.of(), table);
    }

    // ---- the ends -------------------------------------------------------------

    @Test
    void whoLosesTheRightFollowsNoMore() throws Exception {
        for (Runnable change : List.<Runnable>of(() -> room.affiliations.put(ANN, Affiliation.outcast), () -> room.membersOnly = true,
            () -> room.password = "sesame")) {
            assertEquals("result", subscribe(room, ANN + "/a"));
            subscribe(room, "owner@example.com/a");
            assertEquals(ANN + " owner@example.com", out(room, "<body>hi</body>"));
            change.run();
            assertEquals("owner@example.com", out(room, "<body>hi</body>"));
            assertEquals(Set.of(room.address + " owner@example.com"), table);
            assertNotEquals("result", subscribe(room, ANN + "/a"));
            room.affiliations.remove(ANN);
            room.membersOnly = false;
            room.password = null;
        }
        room.password = "sesame";
        assertEquals("not-authorized", subscribe(room, ANN + "/a", "nick='ann' password='x'"));
        assertEquals("result", subscribe(room, ANN + "/a", "nick='ann' password='sesame'"));
        assertEquals(ANN + " owner@example.com", out(room, "<body>hi</body>"));
        assertFalse(followers.get(room.address, ANN).password().contains("sesame"));
    }

    @Test
    void aRoomOrAnAccountThatIsGoneLeavesNothing() throws Exception {
        FakeRoom other = new FakeRoom("other");
        for (FakeRoom r : List.of(room, other)) {
            subscribe(r, ANN + "/a");
            subscribe(r, "bob@example.com/a");
        }
        followers.removeRoom(room.address);
        assertEquals(other.address + "=ann", list(null, ANN + "/a"));
        followers.removePerson(ANN);
        assertEquals("", list(null, ANN + "/a"));
        assertEquals(Set.of(other.address + " bob@example.com"), table);
        assertEquals("bob@example.com", out(other, "<body>hi</body>"));
    }

    @Test
    void aModeratorsKickIsToldFromTheServersOwn() {
        String x = "<presence type='unavailable' from='hall@conference.example.com/ann' to='" + ANN + "/a'><x xmlns='http://jabber.org/protocol/muc#user'>"
            + "<item affiliation='none' role='none'>%s</item><status code='110'/><status code='%s'/></x></presence>";
        assertTrue(Kicks.isKick(new Presence(parse(x.formatted("<actor nick='mod'/>", "307")))));
        assertFalse(Kicks.isKick(new Presence(parse(x.formatted("", "307"))))); // who no longer answers
        assertFalse(Kicks.isKick(new Presence(parse(x.formatted("", "333")))));
        assertFalse(Kicks.isKick(new Presence(parse(x.formatted("<actor nick='mod'/>", "307").replace("<status code='110'/>", ""))))); // told of another
    }

    private void days(int n, String... refusing) {
        for (int day = 0; day < n; day++) {
            for (int i = 0; i < 3; i++) {
                out(room, "<body>hi</body>");
                for (String who : refusing) {
                    following.refused(new JID(room.address), new JID(who));
                }
            }
            now += Refusals.DAY;
        }
    }

    @Test
    void anAccountElsewhereThatIsGoneFollowsNoMore() throws Exception {
        subscribe(room, ANN + "/a");
        subscribe(room, "gone@far.example/a");
        subscribe(room, "alive@far.example/a");
        days(5, "gone@far.example", "alive@far.example", ANN);
        days(1, "gone@far.example", ANN);
        assertEquals("alive@far.example " + ANN + " gone@far.example", out(room, "<body>hi</body>"));
        days(1, "gone@far.example", "alive@far.example", ANN);
        assertEquals("alive@far.example " + ANN, out(room, "<body>hi</body>"));
        assertEquals(Set.of(room.address + " " + ANN, room.address + " alive@far.example"), table);
    }

    @Test
    void oneRefusalInAQuietRoomTakesNobodyForGone() throws Exception {
        subscribe(room, "calm@far.example/a");
        out(room, "<body>hi</body>");
        following.refused(new JID(room.address), new JID("calm@far.example"));
        for (int day = 0; day < 10; day++) {
            now += Refusals.DAY;
            assertEquals("calm@far.example", out(room, "<body>hi</body>"));
        }
        for (int day = 0; day < 7; day++) {
            assertEquals("calm@far.example", out(room, "<body>hi</body>"));
            following.refused(new JID(room.address), new JID("calm@far.example"));
            now += Refusals.DAY;
        }
        assertEquals("", out(room, "<body>hi</body>"));
    }

    // ---- bounds ---------------------------------------------------------------

    @Test
    void aStrangerCanMakeARoomKeepSoMuch() {
        for (int i = 0; i < Following.MAX_FOREIGN; i++) {
            followers.found(room.address, "u" + i + "@far.example", new Follower("u", null));
        }
        assertEquals("resource-constraint", subscribe(room, "more@far.example/a"));
        assertEquals("result", subscribe(room, "one@other.example/a"));
        for (int i = 0; i < Following.MAX_FOLLOWERS - Following.MAX_FOREIGN - 1; i++) {
            followers.found(room.address, "u" + i + "@example.com", new Follower("u", null));
        }
        assertEquals("resource-constraint", subscribe(room, ANN + "/a"));
        assertEquals("result", subscribe(room, "owner@example.com/a"));
        for (int i = 0; i < Following.MAX_ROOMS; i++) {
            followers.found("r" + i + "@conference.example.com", "bob@example.com", new Follower("bob", null));
        }
        assertEquals("resource-constraint", subscribe(new FakeRoom("another"), "bob@example.com/a"));
    }
}
