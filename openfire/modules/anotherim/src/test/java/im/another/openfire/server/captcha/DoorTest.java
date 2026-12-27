/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.Props;
import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.HashcashTest;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.ClientSession;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.Presence;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.mock;

class DoorTest {
    private static final String ROOM = "room@conference.example.com";
    private static final JID ANN = new JID("ann@example.com/phone");

    private final List<Packet> routed = new ArrayList<>();
    private final Set<String> gone = new HashSet<>();
    private Rooms.Standing standing = Rooms.Standing.ASKED;
    private final Props props = new Props().set("plugin.anotherim.register.pow", 2);
    private final long now = Hashcash.now();
    private String page = "https://example.com:5443/captcha/";
    private final Protected chosen = new Protected() {
        @Override
        void store(String room, boolean on) {
        }
    };
    private final Rooms rooms = new Rooms() {
        @Override
        public boolean isRoom(JID address) {
            return address.getNode() != null && address.getDomain().equals("conference.example.com");
        }

        @Override
        public boolean isOwner(JID room, JID user) {
            return "owner".equals(user.getNode());
        }

        @Override
        public boolean isStranger(JID room, JID user) {
            return !isOwner(room, user);
        }

        @Override
        public Standing standing(JID room, JID user, String nick) {
            return isOwner(room, user) ? Standing.NOT_ASKED : standing;
        }

        @Override
        public boolean isHere(JID user) {
            return user.getDomain().equals("example.com");
        }

        @Override
        public boolean reachable(JID user) {
            return !gone.contains(user.toString());
        }

        @Override
        public void route(Packet packet) {
            routed.add(packet);
        }
    };
    private final Challenges challenges = new Challenges();
    private final Door door = new Door(challenges, chosen, rooms, id -> page == null ? null : page + id, user -> null, new Asker(() -> now), () -> now);
    private final AnswerHandler answers = new AnswerHandler(challenges, rooms);

    DoorTest() throws Exception {
        chosen.set(ROOM, true);
    }

    @AfterEach
    void tearDown() {
        props.close();
    }

    @Test
    void aPictureInPlaceOfTheProof() throws Exception {
        props.set("plugin.anotherim.captcha.image", true).set("plugin.anotherim.captcha.image.program", PictureTest.program(PictureTest.DRAWS));
        come(ANN, "ann");
        Packet message = routed.get(0);
        Element form = form(message);
        Element data = message.getElement().element(QName.get("data", "urn:xmpp:bob"));
        assertEquals("cid:" + data.attributeValue("cid"), field(form, "ocr").element(QName.get("media", "urn:xmpp:media-element")).elementText("uri"));
        assertThrows(java.util.NoSuchElementException.class, () -> field(form, "SHA-256"));
        assertFalse(message.toXML().contains("ACEF37"));
        IQ iq = new IQ(IQ.Type.set, "a1");
        iq.setFrom(ANN);
        iq.setTo(ROOM);
        Element x = iq.setChildElement("captcha", "urn:xmpp:captcha").addElement("x", "jabber:x:data").addAttribute("type", "submit");
        x.addElement("field").addAttribute("var", "challenge").addElement("value").setText(field(form, "challenge").elementText("value"));
        x.addElement("field").addAttribute("var", "ocr").addElement("value").setText("acef37 ");
        assertNull(answers.handleIQ(iq));
        assertEquals(IQ.Type.result, ((IQ) routed.get(1)).getType());
        assertInstanceOf(Presence.class, routed.get(2), "the join goes on");
        assertTrue(door.mayEnter(new JID(ROOM), ANN));
    }

    @Test
    void withoutAPictureNobodyIsLetIn() throws Exception {
        props.set("plugin.anotherim.captcha.image", true).set("plugin.anotherim.captcha.image.program", "/nowhere/captcha-image");
        PacketRejectedException e = assertThrows(PacketRejectedException.class, () -> come(ANN, "ann"));
        assertEquals(PacketError.Condition.internal_server_error, e.getRejectionError().getCondition());
        assertFalse(door.mayEnter(new JID(ROOM), ANN));
    }

    private static Presence join(JID user, String nick) {
        Presence join = new Presence();
        join.setFrom(user);
        join.setTo(new JID(ROOM + "/" + nick));
        join.setID("j1");
        join.getElement().addElement("x", "http://jabber.org/protocol/muc");
        return join;
    }

    /** What a session's join is after the door has seen it. */
    private Presence come(JID user, String nick) throws Exception {
        Presence join = join(user, nick);
        door.interceptPacket(join, mock(ClientSession.class), true, false);
        return join;
    }

    private static Element form(Packet message) {
        return message.getElement().element(QName.get("captcha", "urn:xmpp:captcha")).element(QName.get("x", "jabber:x:data"));
    }

    private static Element field(Element form, String var) {
        return form.elements("field").stream().filter(f -> var.equals(f.attributeValue("var"))).findFirst().orElseThrow();
    }

    private static String solution(Element form) {
        String prefix = field(form, "from").elementText("value");
        return prefix + HashcashTest.solve(prefix, field(form, "SHA-256").attributeValue("label"));
    }

    private void answer(JID user, Element form, String solution) {
        IQ iq = new IQ(IQ.Type.set, "a1");
        iq.setFrom(user);
        iq.setTo(ROOM);
        Element x = iq.setChildElement("captcha", "urn:xmpp:captcha").addElement("x", "jabber:x:data").addAttribute("type", "submit");
        x.addElement("field").addAttribute("var", "challenge").addElement("value").setText(field(form, "challenge").elementText("value"));
        x.addElement("field").addAttribute("var", "SHA-256").addElement("value").setText(solution);
        assertNull(answers.handleIQ(iq));
    }

    private static PacketError.Condition condition(Packet packet) {
        return packet.getError().getCondition();
    }

    @Test
    void theChallenge() throws Exception {
        assertEquals(Presence.Type.unavailable, come(ANN, "ann").getType(), "the join does not reach the room");
        assertFalse(door.mayEnter(new JID(ROOM), ANN));
        Message message = (Message) routed.get(0);
        String id = message.getID();
        assertEquals(ROOM, message.getFrom().toString());
        assertEquals(ANN, message.getTo());
        assertTrue(message.getBody().endsWith("visit " + page + id));
        assertEquals(page + id, message.getElement().element(QName.get("x", "jabber:x:oob")).elementText("url"));
        assertNotNull(message.getElement().element(QName.get("no-store", "urn:xmpp:hints")));
        Element form = form(message);
        assertEquals("If your client cannot solve the proof of work, open " + page + id + " and enter the answer it shows.", form.elementText("instructions"));
        assertEquals(List.of("FORM_TYPE", "from", "challenge", "sid", "SHA-256"), form.elements("field").stream().map(f -> f.attributeValue("var")).toList());
        assertEquals("urn:xmpp:captcha", field(form, "FORM_TYPE").elementText("value"));
        assertEquals(ROOM + "/ann", field(form, "from").elementText("value"));
        assertEquals(id, field(form, "challenge").elementText("value"));
        assertEquals("j1", field(form, "sid").elementText("value"));
    }

    @Test
    void solvedTheJoinGoesOn() throws Exception {
        come(ANN, "ann");
        answer(ANN, form(routed.get(0)), solution(form(routed.get(0))));
        assertEquals(IQ.Type.result, ((IQ) routed.get(1)).getType(), "the answer first");
        Presence goesOn = (Presence) routed.get(2);
        assertEquals(List.of(ANN, new JID(ROOM + "/ann"), "j1"), List.of(goesOn.getFrom(), goesOn.getTo(), goesOn.getID()));
        assertNull(goesOn.getType());
        assertNotNull(goesOn.getChildElement("x", "http://jabber.org/protocol/muc"));
        assertTrue(door.mayEnter(new JID(ROOM), ANN));
        assertNull(come(new JID("ann@example.com/laptop"), "ann").getType(), "for an hour none of the person's devices is asked");
        assertEquals(3, routed.size());
        assertFalse(door.mayEnter(new JID(ROOM), new JID("bob@example.com/x")));
    }

    @Test
    void wrongTheJoinIsRefused() throws Exception {
        come(ANN, "ann");
        answer(ANN, form(routed.get(0)), "nonsense");
        assertEquals(PacketError.Condition.not_allowed, condition(routed.get(1)));
        assertEquals(PacketError.Condition.not_authorized, condition(routed.get(2)));
        assertEquals(new JID(ROOM + "/ann"), routed.get(2).getFrom());
        assertEquals("j1", routed.get(2).getID());
        answer(ANN, form(routed.get(0)), solution(form(routed.get(0))));
        assertEquals(PacketError.Condition.not_allowed, condition(routed.get(3)), "used up");
        assertFalse(door.mayEnter(new JID(ROOM), ANN));
    }

    @Test
    void nobodyElseAnswersIt() throws Exception {
        come(ANN, "ann");
        answer(new JID("bob@example.com/x"), form(routed.get(0)), solution(form(routed.get(0))));
        assertEquals(PacketError.Condition.not_allowed, condition(routed.get(1)));
        answer(ANN, form(routed.get(0)), solution(form(routed.get(0))));
        assertEquals(IQ.Type.result, ((IQ) routed.get(2)).getType());
    }

    @Test
    void aSecondTryIsNotFailedByTheFirst() throws Exception {
        come(ANN, "ann");
        come(ANN, "ann2");
        challenges.expire(now + 119_000);
        assertEquals(2, routed.size());
        assertEquals(1, challenges.size(Challenges.Kind.HERE));
        answer(ANN, form(routed.get(1)), solution(form(routed.get(1))));
        assertEquals(new JID(ROOM + "/ann2"), routed.get(3).getTo());
    }

    @Test
    void tooLateItIsRefused() throws Exception {
        come(ANN, "ann");
        challenges.expire(now + 120_000);
        assertEquals(PacketError.Condition.not_authorized, condition(routed.get(1)));
        come(ANN, "ann");
        gone.add(ANN.toString());
        challenges.expire(now + 120_000);
        assertEquals(3, routed.size(), "nobody is told whose session is gone");
    }

    @Test
    void whoIsNotAsked() throws Exception {
        assertNull(come(new JID("owner@example.com/x"), "o").getType());
        standing = Rooms.Standing.NOT_ASKED;
        assertNull(come(ANN, "ann").getType(), "the room's own rules");
        standing = Rooms.Standing.ASKED;
        chosen.set(ROOM, false);
        assertNull(come(ANN, "ann").getType());
        assertTrue(door.mayEnter(new JID(ROOM), ANN));
        chosen.set(ROOM, true);
        props.set("plugin.anotherim.register.pow", 0);
        assertNull(come(ANN, "ann").getType(), "no proof of work on this server");
        assertTrue(door.mayEnter(new JID(ROOM), ANN));
        assertEquals(List.of(), routed);
    }

    @Test
    void whatTheRoomRefusesAnywayIsRefusedFirst() {
        standing = Rooms.Standing.NICK_TAKEN;
        PacketRejectedException e = assertThrows(PacketRejectedException.class, () -> come(ANN, "bob"));
        assertEquals(PacketError.Condition.conflict, e.getRejectionError().getCondition());
        assertNull(e.getRejectionMessage(), "Openfire would send it as a message beside");
        standing = Rooms.Standing.FULL;
        assertEquals(PacketError.Condition.service_unavailable,
            assertThrows(PacketRejectedException.class, () -> come(ANN, "ann")).getRejectionError().getCondition());
        assertFalse(door.mayEnter(new JID(ROOM), ANN), "the nick may be free by the time the room looks");
        assertEquals(List.of(), routed);
    }

    @Test
    void somebodyFromAnotherServer() {
        JID far = new JID("eve@example.org/x");
        assertThrows(PacketRejectedException.class, () -> door.interceptPacket(join(far, "eve"), null, true, false));
        assertEquals(1, challenges.size(Challenges.Kind.ELSEWHERE));
        answer(far, form(routed.get(0)), solution(form(routed.get(0))));
        assertEquals(far, routed.get(2).getFrom());
        standing = Rooms.Standing.NICK_TAKEN;
        assertThrows(PacketRejectedException.class, () -> door.interceptPacket(join(new JID("mal@example.org/x"), "eve"), null, true, false));
        assertEquals(PacketError.Condition.conflict, condition(routed.get(3)), "Openfire answers no presence from elsewhere");
    }

    @Test
    void aJoinTooLargeIsNotHeld() {
        Presence join = join(ANN, "ann");
        join.setStatus("x".repeat(Door.MAX_JOIN));
        assertThrows(PacketRejectedException.class, () -> door.interceptPacket(join, mock(ClientSession.class), true, false));
        assertEquals(0, challenges.size(Challenges.Kind.HERE));
    }

    @Test
    void aLongNickStillLeavesRoomForTheAnswer() throws Exception {
        come(ANN, "я".repeat(200));
        assertEquals(ROOM, field(form(routed.get(0)), "from").elementText("value"));
        answer(ANN, form(routed.get(0)), solution(form(routed.get(0))));
        assertEquals(IQ.Type.result, ((IQ) routed.get(1)).getType());
    }

    private static Presence put(String actor, String code) throws Exception {
        return new Presence(DocumentHelper.parseText("<presence type='unavailable' from='" + ROOM + "/ann' to='" + ANN + "'>"
            + "<x xmlns='http://jabber.org/protocol/muc#user'><item affiliation='none' role='none'>" + actor + "</item>"
            + "<status code='" + code + "'/><status code='110'/></x></presence>").getRootElement());
    }

    @Test
    void aKickTakesThePassAwayAndAGhostsEndDoesNot() throws Exception {
        come(ANN, "ann");
        answer(ANN, form(routed.get(0)), solution(form(routed.get(0))));
        door.interceptPacket(put("", "307"), null, true, false);
        door.left(new JID(ROOM + "/ann"), ANN);
        assertTrue(door.mayEnter(new JID(ROOM), ANN), "Openfire put out who did not answer");
        door.interceptPacket(put("<actor nick='mod'/>", "307"), null, true, false);
        door.left(new JID(ROOM + "/ann"), ANN);
        assertFalse(door.mayEnter(new JID(ROOM), ANN));
    }

    @Test
    void aRoomMadeAnewIsAnotherRoom() throws Exception {
        come(ANN, "ann");
        answer(ANN, form(routed.get(0)), solution(form(routed.get(0))));
        door.forget(new JID(ROOM));
        assertFalse(chosen.contains(ROOM));
        chosen.set(ROOM, true);
        assertFalse(door.mayEnter(new JID(ROOM), ANN));
    }

    private IQ pass(IQ.Type type, String from, String to, String form) throws Exception {
        IQ iq = new IQ(DocumentHelper.parseText("<iq id='c1' type='" + type + "' from='" + from + "' to='" + to + "'>"
            + "<query xmlns='http://jabber.org/protocol/muc#owner'>" + form + "</query></iq>").getRootElement());
        door.interceptPacket(iq, null, true, false);
        return iq;
    }

    private static String submit(String value) {
        return "<x xmlns='jabber:x:data' type='submit'><field var='" + Option.FIELD + "'><value>" + value + "</value></field></x>";
    }

    @Test
    void theOwnersForm() throws Exception {
        String owner = "owner@example.com/x";
        chosen.set(ROOM, false);
        String empty = "<x xmlns='jabber:x:data' type='form'><field var='FORM_TYPE'><value>f</value></field></x>";
        IQ form = pass(IQ.Type.result, ROOM, owner, empty);
        Element x = form.getChildElement().element(QName.get("x", "jabber:x:data"));
        assertEquals("0", field(x, Option.FIELD).elementText("value"));
        assertEquals("boolean", field(x, Option.FIELD).attributeValue("type"));

        pass(IQ.Type.set, owner, ROOM, submit("1"));
        assertFalse(chosen.contains(ROOM), "not before Openfire has taken the form");
        pass(IQ.Type.error, ROOM, owner, "");
        pass(IQ.Type.result, ROOM, owner, "");
        assertFalse(chosen.contains(ROOM), "nor when it has refused it");
        pass(IQ.Type.set, owner, ROOM, submit("true"));
        pass(IQ.Type.result, ROOM, owner, "");
        assertTrue(chosen.contains(ROOM));
        pass(IQ.Type.set, "ann@example.com/x", ROOM, submit("0"));
        pass(IQ.Type.result, ROOM, "ann@example.com/x", "");
        assertTrue(chosen.contains(ROOM), "an owner's alone");
        props.set("plugin.anotherim.register.pow", 0);
        assertThrows(java.util.NoSuchElementException.class, () -> field(pass(IQ.Type.result, ROOM, owner, empty).getChildElement()
            .element(QName.get("x", "jabber:x:data")), Option.FIELD), "nothing to offer without a proof of work");
    }
}
