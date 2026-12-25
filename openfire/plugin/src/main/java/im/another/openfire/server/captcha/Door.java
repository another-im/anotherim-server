/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import org.dom4j.DocumentException;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.Session;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.forms.DataForm;
import org.xmpp.forms.FormField;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.Presence;

import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import java.util.function.Function;
import java.util.function.IntSupplier;
import java.util.function.LongSupplier;
import java.util.function.UnaryOperator;

/**
 * The door of the rooms behind a CAPTCHA, as ejabberd's mod_muc_room has it: a join of somebody without an affiliation
 * is held and answered with a proof of work (XEP-0158 in a message); solved, it goes on, and wrong or too late it is
 * refused not-authorized. mayEnter is the gate itself, asked by the room at every join; the rest is there so that an
 * honest client is told what to do.
 */
final class Door implements PacketInterceptor {
    static final String FAILED = "The CAPTCHA verification has failed";
    /** The longest join that is held, in characters of XML. */
    static final int MAX_JOIN = 4096;
    private static final String MUC_USER = "http://jabber.org/protocol/muc#user";
    private static final Logger Log = LoggerFactory.getLogger(Door.class);

    private final Challenges challenges;
    private final Protected chosen;
    private final Rooms rooms;
    private final Option option;
    private final UnaryOperator<String> page;
    private final Function<JID, String> guestKey;
    private final IntSupplier difficulty;
    private final LongSupplier clock;
    private final Passes passes = new Passes();
    /** The challenge of each join that is held, by holder. */
    private final Map<String, String> held = new HashMap<>();

    /** PAGE: the address of a challenge's web page, or null; GUESTKEY: a guest's address, null for anybody else. */
    Door(Challenges challenges, Protected chosen, Rooms rooms, UnaryOperator<String> page, Function<JID, String> guestKey,
            IntSupplier difficulty, LongSupplier clock) {
        this.challenges = challenges;
        this.chosen = chosen;
        this.rooms = rooms;
        this.page = page;
        this.guestKey = guestKey;
        this.difficulty = difficulty;
        this.clock = clock;
        option = new Option(rooms, chosen);
    }

    /** Whether ROOM may let USER in now. */
    boolean mayEnter(JID room, JID user) {
        return !asks(room, user) || rooms.standing(room, user, null) == Rooms.Standing.NOT_ASKED;
    }

    private boolean asks(JID room, JID user) {
        return difficulty.getAsInt() > 0 && chosen.contains(room.toBareJID())
            && !passes.has(room.toBareJID(), user.toBareJID(), clock.getAsLong());
    }

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed)
            throws PacketRejectedException {
        if (!incoming || processed) {
            return;
        }
        try {
            if (packet instanceof IQ iq) {
                option.look(iq, difficulty.getAsInt() > 0);
            } else if (packet instanceof Presence presence && presence.getTo() != null && presence.getFrom() != null) {
                look(presence, session);
            }
        } catch (RuntimeException e) {
            // Openfire would log the stanza with it; a join comes to mayEnter all the same
            Log.error("A stanza is not looked at: {} at {}", e.getClass().getName(), e.getStackTrace().length == 0 ? "" : e.getStackTrace()[0]);
        }
    }

    private void look(Presence presence, Session session) throws PacketRejectedException {
        JID room = presence.getTo();
        JID user = presence.getFrom();
        if (presence.getType() == Presence.Type.unavailable && chosen.contains(user.toBareJID()) && kicked(presence)) {
            passes.kicked(user.toBareJID(), room.toBareJID(), clock.getAsLong()); // the other way round: the room writes
            return;
        }
        if (presence.getType() != null || room.getNode() == null || room.getResource() == null || !asks(room, user)) {
            return;
        }
        switch (rooms.standing(room, user, room.getResource())) {
            case NICK_TAKEN -> refuse(presence, session, PacketError.Condition.conflict, "The nickname that is being used is used by someone else.");
            case FULL -> refuse(presence, session, PacketError.Condition.service_unavailable, "The maximum number of users of the room has been reached.");
            case ASKED -> {
                String join = presence.toXML();
                if (join.length() > MAX_JOIN) {
                    refuse(presence, session, PacketError.Condition.not_acceptable, "The presence is too large");
                }
                ask(room, user, presence.getID(), join);
                if (session == null) {
                    throw new PacketRejectedException("Held for the CAPTCHA");
                }
                // Openfire answers a rejected presence of a session's with an error. Leaving a room one is not in is
                // the one presence nobody hears of.
                presence.setType(Presence.Type.unavailable);
            }
            default -> { }
        }
    }

    /** The room tells an occupant that somebody put him out. */
    private static boolean kicked(Presence presence) {
        Element x = presence.getElement().element(QName.get("x", MUC_USER));
        Element item = x == null ? null : x.element("item");
        if (item == null || item.element("actor") == null) {
            return false; // Openfire puts out who no longer answers with the same code, and names nobody
        }
        boolean self = false;
        boolean put = false;
        for (Element status : x.elements("status")) {
            self |= "110".equals(status.attributeValue("code"));
            put |= "307".equals(status.attributeValue("code")) || "301".equals(status.attributeValue("code"));
        }
        return self && put;
    }

    private void refuse(Presence presence, Session session, PacketError.Condition condition, String text) throws PacketRejectedException {
        PacketRejectedException refusal = new PacketRejectedException(text);
        PacketError error = new PacketError(condition, condition.getDefaultType(), text, "en");
        if (session == null) {
            rooms.route(error(presence.getTo(), presence.getFrom(), presence.getID(), error));
        } else {
            refusal.setRejectionError(error);
        }
        throw refusal;
    }

    private static Presence error(JID from, JID to, String id, PacketError error) {
        Presence answer = new Presence(Presence.Type.error);
        answer.setID(id);
        answer.setFrom(from);
        answer.setTo(to);
        answer.setError(error);
        return answer;
    }

    static String holder(JID room, JID user) {
        return room.toBareJID() + "\n" + user;
    }

    /** A second join to the same room takes the place of the first: its end must not fail the second. */
    private void ask(JID room, JID user, String joinId, String join) {
        String holder = holder(room, user);
        // Hashcash.verify takes 256 bytes: with a long nick the room alone is what is hashed
        String prefix = room.toString().getBytes(StandardCharsets.UTF_8).length > 200 ? room.toBareJID() : room.toString();
        Hashcash.Challenge challenge = new Hashcash.Challenge(Hashcash.randomHex(16), prefix,
            Hashcash.label(difficulty.getAsInt()), clock.getAsLong() + Hashcash.LIFETIME_MS);
        String before;
        synchronized (held) {
            before = held.put(holder, challenge.id());
        }
        if (before != null) {
            challenges.drop(before);
        }
        boolean here = rooms.isHere(user);
        String guest = here ? guestKey.apply(user) : null;
        challenges.add(new Challenges.Open(here ? Challenges.Kind.HERE : Challenges.Kind.ELSEWHERE,
            !here ? user.getDomain() : guest != null ? guest : user.toBareJID(), challenge, holder,
            solved -> end(challenge.id(), holder, room, user, joinId, join, solved)));
        rooms.route(message(room, user, challenge, joinId, page.apply(challenge.id())));
    }

    private void end(String id, String holder, JID room, JID user, String joinId, String join, boolean solved) {
        synchronized (held) {
            held.remove(holder, id);
        }
        if (solved) {
            passes.solved(room.toBareJID(), user.toBareJID(), clock.getAsLong());
        }
        if (!rooms.reachable(user)) {
            return;
        }
        if (!solved) {
            rooms.route(error(room, user, joinId, new PacketError(PacketError.Condition.not_authorized, PacketError.Type.auth, FAILED, "en")));
            return;
        }
        try {
            rooms.route(new Presence(DocumentHelper.parseText(join).getRootElement()));
        } catch (DocumentException e) {
            throw new IllegalStateException("A held join cannot be read"); // it was written by this server
        }
    }

    static Message message(JID room, JID user, Hashcash.Challenge challenge, String joinId, String url) {
        Message message = new Message();
        message.setFrom(room.asBareJID());
        message.setTo(user);
        message.setID(challenge.id());
        message.setBody("Your subscription request and/or messages to " + room.toBareJID() + " have been blocked. To unblock your subscription request, "
            + (url == null ? "solve the proof of work in this message" : "visit " + url));
        message.getElement().addElement("no-store", "urn:xmpp:hints");
        if (url != null) {
            message.getElement().addElement("x", "jabber:x:oob").addElement("url").setText(url);
        }
        DataForm form = new DataForm(DataForm.Type.form);
        if (url != null) {
            form.addInstruction(Page.instruction(url));
        }
        Form.field(form, "FORM_TYPE", FormField.Type.hidden, null, AnswerHandler.NAMESPACE);
        Form.challenge(form, challenge, joinId);
        message.getElement().addElement("captcha", AnswerHandler.NAMESPACE).add(form.getElement());
        return message;
    }

    /** USER is no longer in ROOM: the hour counts from now. */
    void left(JID room, JID user) {
        if (chosen.contains(room.toBareJID()) && rooms.isStranger(room, user)) {
            passes.left(room.toBareJID(), user.toBareJID(), clock.getAsLong());
        }
    }

    void forget(JID room) {
        passes.forget(room.toBareJID());
        try {
            chosen.set(room.toBareJID(), false);
        } catch (java.sql.SQLException e) {
            Log.error("{} is gone, but still in the list of rooms behind a CAPTCHA", room.toBareJID(), e);
        }
    }
}
