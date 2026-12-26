/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import im.another.openfire.server.mucsub.Followers.Follower;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.forward.Forwarded;
import org.jivesoftware.openfire.muc.Affiliation;
import org.jivesoftware.openfire.muc.ForbiddenException;
import org.jivesoftware.util.StringUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;

import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeMap;
import java.util.UUID;
import java.util.function.Consumer;
import java.util.function.LongSupplier;
import java.util.function.Predicate;

/**
 * MUC/Sub (urn:xmpp:mucsub:0) as ejabberd's mod_muc has it and prosody/modules/mod_muc_sub beside this one: an account
 * follows a room and gets its lines while none of its devices is in it, so that a phone whose session is over is rung and
 * finds them in its own archive. The node of messages alone. Whether one still may, may() says, at every line and list:
 * who lost the right is a follower no more. The room's list is for its moderators.
 */
final class Following {
    static final String NAMESPACE = "urn:xmpp:mucsub:0";
    static final String MESSAGES = "urn:xmpp:mucsub:nodes:messages";
    static final int MAX_NICK = 255;
    /** Followers without an affiliation: of a room, and of those of one other server. */
    static final int MAX_FOLLOWERS = 1000;
    static final int MAX_FOREIGN = 100;
    static final int MAX_ROOMS = 1000;
    private static final String HINTS = "urn:xmpp:hints";
    private static final String SID = "urn:xmpp:sid:0";
    /** What a message may hold and yet say nothing to who is not there: typing, who has read or received what, and what stands beside any. */
    private static final Set<String> QUIET = Set.of("http://jabber.org/protocol/chatstates", "urn:xmpp:chat-markers:0", "urn:xmpp:receipts",
        HINTS, SID, "urn:xmpp:occupant-id:0", "http://jabber.org/protocol/address", "http://jabber.org/protocol/muc#user", "urn:xmpp:delay");
    private static final Logger Log = LoggerFactory.getLogger(Following.class);

    private final Followers followers;
    private final Predicate<JID> isHere;
    private final Predicate<JID> isAccount;
    private final Predicate<JID> isOnline;
    private final Consumer<Packet> router;
    private final Refusals refusals;

    /** ISHERE: of this server's domain; ISACCOUNT: one of them has an account; ISONLINE: a session that takes what comes to it. */
    Following(Followers followers, Predicate<JID> isHere, Predicate<JID> isAccount, Predicate<JID> isOnline, Consumer<Packet> router,
            LongSupplier clock) {
        this.isOnline = isOnline;
        refusals = new Refusals(clock);
        this.followers = followers;
        this.isHere = isHere;
        this.isAccount = isAccount;
        this.router = router;
    }

    // ---- who may --------------------------------------------------------------

    static String mark(Room room) {
        return room.password() == null ? null : StringUtils.hash(room.address() + "\0" + room.password(), "SHA-256");
    }

    /** NOW: the room's mark, a hash: made once for all who are asked about. */
    private static boolean may(Room room, JID person, Follower f, String now) {
        Affiliation affiliation = room.affiliation(person);
        return affiliation != Affiliation.outcast && (affiliation != Affiliation.none
            || !room.isMembersOnly() && Objects.equals(f.password(), now));
    }

    /** Those who still may; the others are followers no more, or if that cannot be written, have nothing all the same. */
    private Map<String, Follower> current(Room room) {
        Map<String, Follower> of = new TreeMap<>();
        String now = mark(room);
        followers.of(room.address()).forEach((person, f) -> {
            if (may(room, new JID(person), f, now)) {
                of.put(person, f);
            } else {
                end(room.address(), person);
            }
        });
        return of;
    }

    private void end(String room, String person) {
        try {
            followers.remove(room, person);
        } catch (SQLException e) {
            Log.error("The end of a subscription is not written: {}", e.getSQLState());
        }
    }

    boolean isFull(Room room, JID person) {
        int all = 0;
        int there = 0;
        for (String other : followers.of(room.address()).keySet()) {
            JID jid = new JID(other);
            if (room.affiliation(jid) == Affiliation.none) {
                all++;
                there += jid.getDomain().equals(person.getDomain()) ? 1 : 0;
            }
        }
        return all >= MAX_FOLLOWERS || !isHere.test(person) && there >= MAX_FOREIGN;
    }

    /** Why USER may not begin to follow ROOM, or null. */
    private PacketError refusal(Room room, JID user, String password) {
        Affiliation affiliation = room.affiliation(user);
        if (affiliation == Affiliation.outcast) {
            return error(PacketError.Condition.forbidden, "You have been banned from this room");
        }
        boolean stranger = affiliation == Affiliation.none;
        if (stranger && room.isMembersOnly()) {
            return error(PacketError.Condition.registration_required, "Membership is required to enter this room");
        }
        if (isHere.test(user) && !isAccount.test(user)) {
            return error(PacketError.Condition.not_allowed, "Only an account can subscribe");
        }
        if (affiliation != Affiliation.owner && !room.isIn(user)) {
            if (room.password() != null) {
                if (!room.password().equals(password)) {
                    return error(PacketError.Condition.not_authorized, "A password is required to enter this room");
                }
            } else if (stranger && room.asks(user)) {
                return error(PacketError.Condition.not_authorized, "Join this room before you subscribe to it");
            } else if (stranger && room.isLocked()) {
                return error(PacketError.Condition.item_not_found, null);
            }
        }
        if (stranger && isFull(room, user)) {
            return error(PacketError.Condition.resource_constraint, "Too many people follow this room");
        }
        return followers.by(user.toBareJID()).size() >= MAX_ROOMS
            ? error(PacketError.Condition.resource_constraint, "You follow too many rooms") : null;
    }

    // ---- the requests ---------------------------------------------------------

    /** ROOM, under its lock: null when the request is to the service, or there is none. */
    IQ handle(IQ iq, Room room) {
        IQ answer = IQ.createResultIQ(iq);
        String name = iq.getChildElement().getName();
        boolean set = iq.getType() == IQ.Type.set;
        PacketError error;
        try {
            if (iq.getTo().getNode() == null && !set && name.equals("subscriptions")) {
                Element list = answer.setChildElement(name, NAMESPACE);
                followers.by(iq.getFrom().toBareJID()).forEach((address, nick) -> row(list, address, nick));
                return answer;
            }
            if (iq.getTo().getNode() == null) {
                error = error(PacketError.Condition.feature_not_implemented, null);
            } else if (room == null) {
                if (set && name.equals("unsubscribe") && iq.getChildElement().attribute("jid") == null) {
                    followers.remove(iq.getTo().toBareJID(), iq.getFrom().toBareJID());
                }
                error = error(PacketError.Condition.item_not_found, null);
            } else if (set && name.equals("subscribe")) {
                error = subscribe(iq, room, answer);
            } else if (set && name.equals("unsubscribe")) {
                error = unsubscribe(iq, room);
            } else if (!set && name.equals("subscriptions")) {
                if (room.isModerator(iq.getFrom())) {
                    Element list = answer.setChildElement(name, NAMESPACE);
                    current(room).forEach((person, f) -> row(list, person, f.nick()));
                    return answer;
                }
                error = error(PacketError.Condition.forbidden, "Moderator privileges required");
            } else {
                error = error(PacketError.Condition.bad_request, null);
            }
        } catch (SQLException e) {
            Log.error("A subscription is not read or written: {}", e.getSQLState());
            error = error(PacketError.Condition.internal_server_error, null);
        }
        if (error != null) {
            answer.setError(error);
        }
        return answer;
    }

    private PacketError subscribe(IQ iq, Room room, IQ answer) throws SQLException {
        Element request = iq.getChildElement();
        JID user = iq.getFrom();
        if (request.attribute("jid") != null) {
            return error(PacketError.Condition.not_allowed, "Nobody is subscribed by another");
        }
        String nick = nick(request.attributeValue("nick"));
        if (nick == null) {
            return error(PacketError.Condition.jid_malformed, "Nickname can't be empty, too long or malformed");
        }
        if (!request.elements("event").isEmpty()
            && request.elements("event").stream().noneMatch(e -> MESSAGES.equals(e.attributeValue("node")))) {
            return error(PacketError.Condition.feature_not_implemented, "Only messages can be subscribed to");
        }
        Follower known = followers.get(room.address(), user.toBareJID());
        if (known == null || !may(room, user, known, mark(room))) {
            PacketError entry = refusal(room, user, request.attributeValue("password"));
            if (entry != null) {
                return entry;
            }
            known = null;
        }
        PacketError refusal = refusal(room, nick, user);
        if (refusal != null) {
            return refusal;
        }
        if (known == null || !known.nick().equals(nick)) {
            if (isFollowedAs(room, nick, user)) {
                current(room); // who may no longer holds no nick
                if (isFollowedAs(room, nick, user)) {
                    return error(PacketError.Condition.conflict, "That nickname is already in use by another occupant");
                }
            }
            followers.put(room.address(), user.toBareJID(), new Follower(nick, mark(room)));
        }
        Element took = answer.setChildElement("subscribe", NAMESPACE);
        took.addAttribute("nick", nick);
        took.addElement("event").addAttribute("node", MESSAGES);
        return null;
    }

    /** Why USER may not go by NICK, or null. */
    private static PacketError refusal(Room room, String nick, JID user) {
        return room.isReserved(nick, user) ? error(PacketError.Condition.conflict, "That nickname is registered by another person")
            : room.isBarred(nick, user) ? error(PacketError.Condition.not_acceptable, "This room takes you under your registered nickname alone")
            : room.isTaken(nick, user) ? error(PacketError.Condition.conflict, "That nickname is already in use by another occupant") : null;
    }

    private boolean isFollowedAs(Room room, String nick, JID user) {
        return followers.of(room.address()).entrySet().stream()
            .anyMatch(e -> e.getValue().nick().equalsIgnoreCase(nick) && !e.getKey().equals(user.toBareJID()));
    }

    private PacketError unsubscribe(IQ iq, Room room) throws SQLException {
        String whom = iq.getChildElement().attributeValue("jid");
        String own = iq.getFrom().toBareJID();
        String person;
        try {
            person = whom == null ? own : new JID(whom).toBareJID();
        } catch (IllegalArgumentException e) {
            return error(PacketError.Condition.jid_malformed, null);
        }
        if (!person.equals(own) && !room.isModerator(iq.getFrom())) {
            return error(PacketError.Condition.forbidden, "Moderator privileges required");
        }
        followers.remove(room.address(), person);
        return null;
    }

    private static void row(Element list, String address, String nick) {
        Element row = list.addElement("subscription");
        row.addAttribute("jid", address);
        row.addAttribute("nick", nick);
        row.addElement("event").addAttribute("node", MESSAGES);
    }

    static String nick(String text) {
        try {
            String nick = text == null || text.length() > MAX_NICK ? null : JID.resourceprep(text);
            return nick == null || nick.isBlank() ? null : nick;
        } catch (IllegalArgumentException e) {
            return null;
        }
    }

    private static PacketError error(PacketError.Condition condition, String text) {
        return text == null ? new PacketError(condition) : new PacketError(condition, condition.getDefaultType(), text, "en");
    }

    // ---- the lines ------------------------------------------------------------

    static boolean saysSomething(Message message) {
        return message.getBody() != null || message.getElement().elements().stream()
            .anyMatch(e -> !QUIET.contains(e.getNamespaceURI()) && !e.getName().equals("thread") && !e.getName().equals("subject"));
    }

    /**
     * Sends a line of ROOM's to its followers but those who were in it, HERE; first to SENDER, whose app sends again what it
     * does not find after a reconnect. Whatever becomes of one, the others get it. How many did not.
     */
    int out(Room room, Message message, Set<String> here, JID sender) {
        String archived = message.getElement().elements(QName.get("stanza-id", SID)).stream()
            .filter(e -> room.address().equals(e.attributeValue("by"))).map(e -> e.attributeValue("id")).findFirst().orElse(null);
        String id = archived != null ? archived : UUID.randomUUID().toString();
        boolean store = room.isArchived() && message.getChildElement("no-store", HINTS) == null
            && message.getChildElement("no-permanent-store", HINTS) == null;
        List<String> people = new ArrayList<>(current(room).keySet());
        people.removeAll(here);
        String own = sender == null ? "" : sender.toBareJID();
        if (people.remove(own)) {
            people.add(0, own);
        }
        int failed = 0;
        for (String person : people) {
            try {
                send(room, message, id, store, person);
            } catch (RuntimeException e) {
                if (failed++ == 0) {
                    Log.error("A line does not go to a follower of {}: {} at {}", room.address(), e.getClass().getName(),
                        e.getStackTrace().length == 0 ? "" : e.getStackTrace()[0]);
                }
            }
        }
        return failed;
    }

    private void send(Room room, Message message, String id, boolean store, String person) {
        JID to = new JID(person);
        if (!isHere.test(to) && !refusals.isThere(room.address(), person)) {
            end(room.address(), person);
            Log.info("{} has refused everything for a week and follows {} no more", person, room.address());
            return;
        }
        Message wrapper = new Message();
        wrapper.setID(id);
        wrapper.setFrom(new JID(room.address()));
        wrapper.setTo(to);
        Element items = wrapper.addChildElement("event", "http://jabber.org/protocol/pubsub#event").addElement("items");
        items.addAttribute("node", MESSAGES);
        // as Carbons have it: jabber:client inside another namespace
        Element line = (Element) new Forwarded(message).getElement().elements().get(0).detach();
        line.addAttribute("to", person);
        items.addElement("item").addAttribute("id", id).add(line);
        if (store) {
            wrapper.addChildElement("store", HINTS); // the Monitoring plugin keeps a room's word for no account by itself
            if (isHere.test(to) && !isOnline.test(to)) {
                // XEP-0013's mark of what has been offline, which Openfire does not store: the archive has it, and
                // its offline store is small and other people's messages wait there
                wrapper.addChildElement("offline", "http://jabber.org/protocol/offline");
            }
        }
        router.accept(wrapper);
    }

    /** Whether MESSAGE, to a room from somebody who is not in it, is a follower's: then it is said, or refused. */
    boolean in(Room room, Message message) {
        JID user = message.getFrom();
        Follower f = followers.get(room.address(), user.toBareJID());
        if (f == null || room.isIn(user)) {
            return false;
        }
        if (!may(room, user, f, mark(room))) {
            end(room.address(), user.toBareJID());
            return false;
        }
        PacketError refusal = refusal(room, f.nick(), user);
        if (refusal != null) {
            refuse(message, refusal);
            return true;
        }
        try {
            room.say(message.createCopy(), f.nick(), user);
        } catch (ForbiddenException e) {
            refuse(message, error(PacketError.Condition.forbidden, "You are not allowed to send a public message to the room (you might require 'voice')."));
        }
        return true;
    }

    /** A follower's server did not take a line. */
    void refused(JID room, JID person) {
        if (!isHere.test(person) && followers.get(room.toBareJID(), person.toString()) != null) {
            refusals.refused(room.toBareJID(), person.toString());
        }
    }

    private void refuse(Message message, PacketError error) {
        Message answer = message.createCopy();
        answer.setFrom(message.getTo());
        answer.setTo(message.getFrom());
        answer.setError(error);
        router.accept(answer);
    }
}
