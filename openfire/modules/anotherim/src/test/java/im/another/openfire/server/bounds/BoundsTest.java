/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.bounds;

import im.another.openfire.server.Props;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.jivesoftware.openfire.IQRouter;
import org.jivesoftware.openfire.MessageRouter;
import org.jivesoftware.openfire.SessionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.XMPPServerInfo;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.ComponentSession;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.mockito.MockedStatic;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.*;

/** mod_message_bounds_tests.erl's cases: just under and just over each bound, and who is asked. */
class BoundsTest {
    private static final Bounds DEFAULT = Bounds.of(262144, 4096, 64);
    private static final String LARGE = "<pack xmlns='test'>" + "a".repeat(300000) + "</pack>";

    private final Props props = new Props();
    private final XMPPServer server = mock(XMPPServer.class);
    private final MessageRouter router = mock(MessageRouter.class);
    private final IQRouter iqs = mock(IQRouter.class);
    private MockedStatic<XMPPServer> servers;

    @BeforeEach
    void setUp() {
        XMPPServerInfo info = mock(XMPPServerInfo.class);
        when(info.getXMPPDomain()).thenReturn("home.test");
        SessionManager sessions = mock(SessionManager.class);
        ComponentSession mux = mock(ComponentSession.class);
        when(sessions.getComponentSession("mux.home.test")).thenReturn(mux);
        LocalClientSession bob = mock(LocalClientSession.class);
        when(sessions.getSession(new JID("bob@home.test/phone"))).thenReturn(bob);
        when(server.getServerInfo()).thenReturn(info);
        when(server.getSessionManager()).thenReturn(sessions);
        when(server.getMessageRouter()).thenReturn(router);
        when(server.getIQRouter()).thenReturn(iqs);
        when(server.matchesComponent(any(JID.class))).thenAnswer(
            call -> call.<JID>getArgument(0).getDomain().endsWith(".home.test"));
        servers = mockStatic(XMPPServer.class);
        servers.when(XMPPServer::getInstance).thenReturn(server);
    }

    @AfterEach
    void tearDown() {
        servers.close();
        props.close();
    }

    private static Element xml(String xml) {
        try {
            return DocumentHelper.parseText(xml).getRootElement();
        } catch (Exception e) {
            throw new IllegalArgumentException(e);
        }
    }

    private static Element message(String children) {
        return xml("<message type='chat' id='m1' from='ann@peer.test/phone' to='bob@home.test'>" + children + "</message>");
    }

    private static Element sized(int bytes) {
        int empty = Bounds.bytes(message("<pack xmlns='test'>a</pack>")) - 1;
        Element message = message("<pack xmlns='test'>" + "a".repeat(bytes - empty) + "</pack>");
        assertEquals(bytes, Bounds.bytes(message));
        return message;
    }

    private static Element many(int elements) {
        return message("<a/>".repeat(elements - 1));
    }

    private static Element deep(int levels) {
        return message("<a>".repeat(levels - 1) + "</a>".repeat(levels - 1));
    }

    private static String event(String payload) {
        return "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='n'><item id='i'>" + payload + "</item></items></event>";
    }

    private static String inner(Element message) {
        return message.asXML().replaceFirst("<message ", "<message xmlns='jabber:client' ");
    }

    private static String carbon(String name, Element message) {
        return "<" + name + " xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>" + inner(message) + "</forwarded></" + name + ">";
    }

    private static void passes(Element message) {
        assertNull(DEFAULT.past(message));
    }

    private static void refused(String why, Element message) {
        assertEquals(why, DEFAULT.past(message));
    }

    @Test
    void theBounds() {
        passes(sized(262144));
        refused("too large", sized(262145));
        passes(many(4096));
        refused("too many elements", many(4097));
        passes(deep(64));
        refused("nested too deeply", deep(65));
    }

    @Test
    void zeroIsNoLimit() {
        Bounds none = Bounds.of(0, 0, 0);
        for (Element message : new Element[] {sized(262200), many(4097), deep(65)}) {
            assertNull(none.past(message));
        }
    }

    @Test
    void theSettings() {
        assertEquals(DEFAULT, Bounds.current());
        props.set("plugin.anotherim.bounds.size", 2000).set("plugin.anotherim.bounds.elements", 0).set("plugin.anotherim.bounds.depth", 5);
        assertEquals(Bounds.of(2000, 0, 5), Bounds.current());
        assertNull(Bounds.current().past(sized(2000)));
        assertNotNull(Bounds.current().past(sized(2001)));
    }

    /** As a client publishes it: nine elements a sticker. */
    private static String pack(int stickers) {
        return "<pack xmlns='urn:xmpp:stickers:0'>" + ("<item><file xmlns='urn:xmpp:file:metadata:0'><media-type>image/webp</media-type>"
            + "<desc>d</desc><size>1</size><dimensions>1x1</dimensions><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>h</hash></file>"
            + "<sources xmlns='urn:xmpp:sfs:0'><url-data xmlns='http://jabber.org/protocol/url-data' target='u'/></sources></item>").repeat(stickers)
            + "</pack>";
    }

    @Test
    void aPubsubEventThatIsTheContent() {
        passes(message(event(LARGE)));
        refused("too large", message(event(LARGE) + "<body>hi</body>"));
        refused("too large", message(event(LARGE) + "<encrypted xmlns='urn:xmpp:omemo:2'/>"));
        refused("too large", message(event("") + LARGE));
        refused("too large", message("<event xmlns='test'>" + LARGE + "</event>"));
        // twice the elements, a pack of 512 stickers and more: message, event, items and item, and the rest
        passes(message(event(pack(512))));
        passes(message(event("<a/>".repeat(8188))));
        refused("too many elements", message(event("<a/>".repeat(8189))));
        assertNull(DEFAULT.withMargin().past(message(event("<a/>".repeat(8252)))));
        assertNotNull(DEFAULT.withMargin().past(message(event("<a/>".repeat(8253)))));
        refused("too many elements", message(event("<a/>".repeat(4200)) + "<body/>"));
        refused("too many elements", message(event(inner(many(4200)))));
        // beside it no more than any message has
        passes(message(event(pack(300)) + "<a/>".repeat(4095)));
        refused("too many elements", message(event("") + "<a/>".repeat(4096)));
        refused("nested too deeply", message(event("<a>".repeat(61) + "</a>".repeat(61))));
    }

    @Test
    void mucSubAndCarbonsByTheMessageInside() {
        for (String way : new String[] {"mucsub", "received", "sent"}) {
            java.util.function.Function<Element, String> wrap = m -> way.equals("mucsub") ? event(inner(m)) : carbon(way, m);
            passes(message(wrap.apply(sized(262000))));
            refused("too large", message(wrap.apply(sized(262200))));
            passes(message(wrap.apply(message(event(LARGE)))));
            refused("too large", message(wrap.apply(sized(1000)) + LARGE));
        }
        refused("too large", message("<sent xmlns='urn:xmpp:carbons:2'/>" + LARGE));
        refused("too large", message("<privilege xmlns='urn:xmpp:privilege:2'><forwarded xmlns='urn:xmpp:forward:0'>"
            + inner(sized(262000)) + "</forwarded></privilege>"));
    }

    @Test
    void asManyAttributesAsElements() {
        StringBuilder attributes = new StringBuilder();
        for (int i = 0; i < 4000; i++) {
            attributes.append(" a").append(i).append("='1'");
        }
        passes(message("<a" + attributes + "/>"));
        refused("too many attributes", message("<a" + attributes + "/><b" + attributes + "/>"));
        refused("too many attributes", message("<a" + attributes.toString().replace("a", "xmlns:a") + attributes + "/>"));
    }

    @Test
    void theMarginOfAnotherServerAndAComponent() {
        Bounds more = DEFAULT.withMargin();
        assertEquals(new Bounds(262144 + 4096, 4096 + 64, 8192 + 64, 64 + 8), more);
        assertEquals(Bounds.of(0, 0, 0), Bounds.of(0, 0, 0).withMargin());
        assertNull(more.past(many(4160)));
        assertNotNull(more.past(many(4161)));
        assertNull(more.past(deep(72)));
        assertNotNull(more.past(deep(73)));
        assertNull(more.past(sized(262144 + 4096)));
        assertNotNull(more.past(sized(262144 + 4097)));
    }

    // --- who is asked, and the answer

    private static Message from(String from, Element element) {
        Message message = new Message(element);
        message.setFrom(from);
        return message;
    }

    private static boolean taken(Packet packet, LocalClientSession session) {
        try {
            new Gate().interceptPacket(packet, session, true, false);
            return true;
        } catch (PacketRejectedException e) {
            assertNull(e.getRejectionMessage());
            assertEquals(packet instanceof Message, e.getRejectionError() == null);
            return false;
        }
    }

    @Test
    void whoIsAsked() {
        assertFalse(taken(from("ann@home.test/gone", many(4097)), null)); // a client whose session has just ended
        for (String other : new String[] {"ann@peer.test/phone", "hall@mux.home.test/ann"}) {
            assertTrue(taken(from(other, many(4160)), null));
            assertFalse(taken(from(other, many(4161)), null));
        }
        assertTrue(taken(from("ann@home.test", many(4200)), null)); // personal events
        assertTrue(taken(from("home.test", many(4200)), null));
        assertTrue(taken(from("room@conference.home.test/ann", many(4200)), null)); // a room of the server's
    }

    @Test
    void onlyWhatComesInAndOnce() throws Exception {
        Message message = from("ann@peer.test/phone", many(4200));
        new Gate().interceptPacket(message, null, true, true);
        new Gate().interceptPacket(message, null, false, false);
        verifyNoInteractions(router);
    }

    /** Passed on, past a bound with a hint not to keep it; null when refused. */
    private static Message passedOn(String from, String to, String children) {
        Message message = from(from, message(children));
        message.setTo(to);
        return taken(message, null) ? message : null;
    }

    /** 1: both hints, once each; 0: none. */
    private static int hints(Message message) {
        int store = message.getElement().elements(org.dom4j.QName.get("no-store", "urn:xmpp:hints")).size();
        assertEquals(store, message.getElement().elements(org.dom4j.QName.get("no-copy", "urn:xmpp:hints")).size());
        return store;
    }

    @Test
    void anArchivesResult() {
        String result = "<result xmlns='urn:xmpp:mam:2' id='1'>" + "<a/>".repeat(4200) + "</result>";
        String room = "room@peer.test", bob = "bob@home.test/phone";
        assertEquals(1, hints(passedOn(room, bob, result)));
        assertEquals(1, hints(passedOn("hall@mux.home.test", bob, result + "<no-copy xmlns='urn:xmpp:hints'/>")));
        assertEquals(1, hints(passedOn(room, bob, result + "<no-store xmlns='urn:xmpp:hints'/>")));
        assertEquals(0, hints(passedOn(room, bob, "<result xmlns='urn:xmpp:mam:2' id='1'/>")));
        assertEquals(1, hints(passedOn("hall@mux.home.test", "eve@peer.test/r", result))); // to another server
        assertNull(passedOn(room, "bob@home.test", result)); // nobody asked from there
        assertNull(passedOn(room, "bob@home.test/nobody", result)); // there, but not by that resource
        assertNull(passedOn(room, "dan@home.test/phone", result)); // away
        assertNull(passedOn(room, "hall@conference.home.test/bob", result)); // a room here would pass it on
        assertNull(passedOn(room, "hall@mux.home.test/bob", result));
        assertNull(passedOn(room + "/x", bob, result));
        assertNull(passedOn(room, bob, result + "<store xmlns='urn:xmpp:hints'/>"));
        assertNull(passedOn(room, bob, result + "<no-store xmlns='test'/>"));
        assertNull(passedOn(room, bob, result + "<subject>s</subject>"));
        assertNull(passedOn(room, bob, result + "<body/>"));
        assertNull(passedOn(room, bob, result + result));
        assertNull(passedOn(room, bob, "<result xmlns='urn:xmpp:mam:2'/>" + LARGE));
        assertNull(passedOn("ann@home.test/phone", bob, result));
        // but for the depth: message, result, forwarded and what is in it
        String open = "<result xmlns='urn:xmpp:mam:2' id='1'><forwarded xmlns='urn:xmpp:forward:0'>", close = "</forwarded></result>";
        assertEquals(0, hints(passedOn(room, bob, open + "<a>".repeat(69) + "</a>".repeat(69) + close)));
        assertNull(passedOn(room, bob, open + "<a>".repeat(70) + "</a>".repeat(70) + close));
    }

    private static IQ publish(String type, String name, String from, String payload) {
        return new IQ(xml("<iq type='" + type + "' id='i1' from='" + from + "' to='ann@home.test'>"
            + "<pubsub xmlns='http://jabber.org/protocol/pubsub'><" + name + " node='n'><item>" + payload + "</item></" + name + "></pubsub></iq>"));
    }

    @Test
    void anIqThatPublishes() {
        String ann = "ann@home.test/phone", eve = "eve@peer.test/x";
        assertTrue(taken(publish("set", "publish", ann, pack(512)), null));
        assertTrue(taken(publish("set", "publish", ann, "<a/>".repeat(8188)), null));
        assertFalse(taken(publish("set", "publish", ann, "<a/>".repeat(8189)), null));
        assertTrue(taken(publish("set", "publish", ann, "<a>".repeat(60) + "</a>".repeat(60)), null));
        assertFalse(taken(publish("set", "publish", ann, "<a>".repeat(61) + "</a>".repeat(61)), null));
        assertTrue(taken(publish("set", "publish", ann, LARGE), null));
        assertTrue(taken(publish("set", "publish", eve, "<a/>".repeat(8252)), null));
        assertFalse(taken(publish("set", "publish", eve, "<a/>".repeat(8253)), null));
        assertTrue(taken(publish("set", "retract", ann, "<a/>".repeat(8300)), null));
        assertTrue(taken(publish("get", "publish", ann, "<a/>".repeat(8300)), null));
        assertFalse(taken(new IQ(xml("<iq type='set' id='1' from='mux.home.test' to='ann@home.test'><privileged_iq xmlns='urn:xmpp:privilege:2'>"
            + publish("set", "publish", ann, "<a/>".repeat(8300)).toXML() + "</privileged_iq></iq>")), null));
    }

    /** With a session Openfire answers with the error and what the iq held, which is emptied; without one the gate does. */
    private static void assertRefusal(Packet error) {
        assertEquals("<error type=\"modify\"><policy-violation xmlns=\"urn:ietf:params:xml:ns:xmpp-stanzas\"/>"
            + "<text xmlns=\"urn:ietf:params:xml:ns:xmpp-stanzas\">" + Gate.TEXT + "</text></error>",
            error.getElement().element("error").asXML());
    }

    @Test
    void theAnswerToAnIq() {
        IQ iq = publish("set", "publish", "ann@home.test/phone", "<a/>".repeat(8300));
        assertFalse(taken(iq, mock(LocalClientSession.class)));
        verifyNoInteractions(iqs);
        assertTrue(iq.getChildElement().elements().isEmpty());
        assertFalse(taken(publish("set", "publish", "eve@peer.test/x", "<a/>".repeat(8300)), null));
        ArgumentCaptor<IQ> sent = ArgumentCaptor.forClass(IQ.class);
        verify(iqs).route(sent.capture());
        IQ error = sent.getValue();
        assertEquals(IQ.Type.error, error.getType());
        assertEquals("i1", error.getID());
        assertEquals("eve@peer.test/x", error.getTo().toString());
        assertEquals(1, error.getElement().elements().size());
        assertRefusal(error);
    }

    private static IQ iq(String type, String from, int levels) {
        return new IQ(xml("<iq type='" + type + "' id='i1' from='" + from + "' to='bob@home.test/phone'>"
            + "<a xmlns='test'>" + "<a>".repeat(levels - 2) + "</a>".repeat(levels - 1) + "</iq>"));
    }

    /** The depth alone; an answer to a request, none to an answer. */
    @Test
    void anyOtherIq() {
        for (String type : new String[] {"get", "set", "result", "error"}) {
            boolean request = type.endsWith("et");
            clearInvocations(iqs);
            assertTrue(taken(iq(type, "ann@home.test/phone", 64), null));
            assertFalse(taken(iq(type, "ann@home.test/gone", 65), null));
            verify(iqs, times(request ? 1 : 0)).route(any(IQ.class));
            assertTrue(taken(iq(type, "eve@peer.test/x", 72), null));
            assertFalse(taken(iq(type, "eve@peer.test/x", 73), null));
            verify(iqs, times(request ? 2 : 0)).route(any(IQ.class));
        }
        assertTrue(taken(new IQ(xml("<iq type='get' id='i1' from='ann@home.test/phone'><q xmlns='test'>" + "<a/>".repeat(8300) + "</q></iq>")), null));
    }

    /** Openfire answers whatever a client's iq is refused for, an answer too: that one goes on as an error, emptied. */
    @Test
    void aClientsAnswerOverTheDepth() {
        LocalClientSession session = mock(LocalClientSession.class);
        for (String type : new String[] {"result", "error"}) {
            IQ iq = iq(type, "ann@home.test/phone", 65);
            assertTrue(taken(iq, session));
            assertEquals(IQ.Type.error, iq.getType());
            assertEquals(1, iq.getElement().elements().size());
            assertRefusal(iq);
        }
        assertFalse(taken(iq("get", "ann@home.test/phone", 65), session));
        verifyNoInteractions(iqs, session);
    }

    @Test
    void aPresence() {
        for (String type : new String[] {" type='subscribe'", ""}) {
            java.util.function.Function<String, Presence> presence =
                children -> new Presence(xml("<presence" + type + " from='eve@peer.test' to='bob@home.test'>" + children + "</presence>"));
            assertTrue(taken(presence.apply("<a/>".repeat(4000)), null));
            assertFalse(taken(presence.apply("<a/>".repeat(4200)), null));
            assertFalse(taken(presence.apply("<a>".repeat(80) + "</a>".repeat(80)), null));
            assertFalse(taken(presence.apply(LARGE), null));
        }
        verifyNoInteractions(router, iqs);
    }

    @Test
    void fiveLinesAMinuteInTheLog() {
        Gate gate = new Gate();
        for (int i = 0; i < 5; i++) {
            assertEquals(0, gate.line(100));
        }
        assertEquals(-1, gate.line(100));
        assertEquals(-1, gate.line(100));
        assertEquals(2, gate.line(101));
        assertEquals(0, gate.line(102));
    }

    @Test
    void theAnswer() {
        assertFalse(taken(from("ann@peer.test/phone", many(4200)), null));
        ArgumentCaptor<Message> sent = ArgumentCaptor.forClass(Message.class);
        verify(router).route(sent.capture());
        Message error = sent.getValue();
        assertEquals(Message.Type.error, error.getType());
        assertEquals("m1", error.getID());
        assertEquals("ann@peer.test/phone", error.getTo().toString());
        assertEquals("bob@home.test", error.getFrom().toString());
        assertEquals(1, error.getElement().elements().size());
        assertRefusal(error);
    }

    @Test
    void aClientsAnswerGoesDownItsSession() {
        LocalClientSession session = mock(LocalClientSession.class);
        Message message = from("ann@home.test/phone", many(4097));
        message.setTo((JID) null);
        assertFalse(taken(message, session));
        ArgumentCaptor<Packet> sent = ArgumentCaptor.forClass(Packet.class);
        verify(session).process(sent.capture());
        assertEquals("ann@home.test", sent.getValue().getFrom().toString());
        verifyNoInteractions(router);
    }

    @Test
    void anErrorIsNotAnswered() {
        Message message = from("ann@peer.test/phone", many(4200));
        message.setType(Message.Type.error);
        assertFalse(taken(message, null));
        verifyNoInteractions(router);
    }

    @Test
    void whatItCosts() {
        Message message = from("ann@peer.test/phone", message("<body>" + "word ".repeat(40)
            + "</body><active xmlns='http://jabber.org/protocol/chatstates'/><request xmlns='urn:xmpp:receipts'/>"));
        for (int i = 0; i < 20000; i++) {
            DEFAULT.past(message.getElement());
        }
        long start = System.nanoTime();
        for (int i = 0; i < 20000; i++) {
            assertNull(DEFAULT.past(message.getElement()));
        }
        System.out.printf("an ordinary message of %d bytes: %.1f us%n", Bounds.bytes(message.getElement()), (System.nanoTime() - start) / 20000 / 1000.0);
    }
}
