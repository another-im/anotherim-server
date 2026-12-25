/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.bounds;

import im.another.openfire.server.Props;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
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
import org.xmpp.packet.PacketError;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.*;

/** mod_message_bounds_tests.erl's cases: just under and just over each bound, and who is asked. */
class BoundsTest {
    private static final Bounds DEFAULT = new Bounds(262144, 4096, 64);
    private static final String LARGE = "<pack xmlns='test'>" + "a".repeat(300000) + "</pack>";

    private final Props props = new Props();
    private final XMPPServer server = mock(XMPPServer.class);
    private final MessageRouter router = mock(MessageRouter.class);
    private MockedStatic<XMPPServer> servers;

    @BeforeEach
    void setUp() {
        XMPPServerInfo info = mock(XMPPServerInfo.class);
        when(info.getXMPPDomain()).thenReturn("home.test");
        SessionManager sessions = mock(SessionManager.class);
        ComponentSession mux = mock(ComponentSession.class);
        when(sessions.getComponentSession("mux.home.test")).thenReturn(mux);
        when(server.getServerInfo()).thenReturn(info);
        when(server.getSessionManager()).thenReturn(sessions);
        when(server.getMessageRouter()).thenReturn(router);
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
        Bounds none = new Bounds(0, 0, 0);
        for (Element message : new Element[] {sized(262200), many(4097), deep(65)}) {
            assertNull(none.past(message));
        }
    }

    @Test
    void theSettings() {
        assertEquals(DEFAULT, Bounds.current());
        props.set("plugin.anotherim.bounds.size", 2000).set("plugin.anotherim.bounds.elements", 0).set("plugin.anotherim.bounds.depth", 5);
        assertEquals(new Bounds(2000, 0, 5), Bounds.current());
        assertNull(Bounds.current().past(sized(2000)));
        assertNotNull(Bounds.current().past(sized(2001)));
    }

    @Test
    void aPubsubEventThatIsTheContent() {
        passes(message(event(LARGE)));
        refused("too large", message(event(LARGE) + "<body>hi</body>"));
        refused("too large", message(event(LARGE) + "<encrypted xmlns='urn:xmpp:omemo:2'/>"));
        refused("too large", message(event("") + LARGE));
        refused("too large", message("<event xmlns='test'>" + LARGE + "</event>"));
        refused("too many elements", message(event("<a/>".repeat(4096))));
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
            assertNull(e.getRejectionError());
            assertNull(e.getRejectionMessage());
            return false;
        }
    }

    @Test
    void whoIsAsked() {
        assertFalse(taken(from("ann@peer.test/phone", many(4097)), null));
        assertFalse(taken(from("hall@mux.home.test/ann", many(4097)), null));
        assertFalse(taken(from("ann@home.test/gone", many(4097)), null)); // a client whose session has just ended
        assertTrue(taken(from("ann@home.test", many(4097)), null)); // personal events
        assertTrue(taken(from("home.test", many(4097)), null));
        assertTrue(taken(from("room@conference.home.test/ann", many(4097)), null)); // a room of the server's
        assertTrue(taken(new IQ(xml("<iq type='set' id='1' from='ann@peer.test/p'>" + LARGE + "</iq>")), null));
    }

    @Test
    void onlyWhatComesInAndOnce() throws Exception {
        Message message = from("ann@peer.test/phone", many(4097));
        new Gate().interceptPacket(message, null, true, true);
        new Gate().interceptPacket(message, null, false, false);
        verifyNoInteractions(router);
    }

    @Test
    void anArchivesResult() {
        String result = "<result xmlns='urn:xmpp:mam:2' id='1'>" + LARGE + "</result>";
        assertTrue(taken(from("room@peer.test", message(result)), null));
        assertTrue(taken(from("hall@mux.home.test", message(result)), null));
        assertFalse(taken(from("ann@peer.test/phone", message(result)), null));
        assertFalse(taken(from("room@peer.test", message(result + "<body/>")), null));
        assertFalse(taken(from("ann@home.test/phone", message(result)), null));
    }

    @Test
    void theAnswer() {
        assertFalse(taken(from("ann@peer.test/phone", many(4097)), null));
        ArgumentCaptor<Message> sent = ArgumentCaptor.forClass(Message.class);
        verify(router).route(sent.capture());
        Message error = sent.getValue();
        assertEquals(Message.Type.error, error.getType());
        assertEquals("m1", error.getID());
        assertEquals("ann@peer.test/phone", error.getTo().toString());
        assertEquals("bob@home.test", error.getFrom().toString());
        assertEquals(1, error.getElement().elements().size());
        assertEquals(PacketError.Condition.not_acceptable, error.getError().getCondition());
        assertEquals(PacketError.Type.modify, error.getError().getType());
        assertEquals(Gate.TEXT, error.getError().getText());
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
        Message message = from("ann@peer.test/phone", many(4097));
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
