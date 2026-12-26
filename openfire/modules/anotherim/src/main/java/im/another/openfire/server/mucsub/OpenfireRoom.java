/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.muc.Affiliation;
import org.jivesoftware.openfire.muc.ForbiddenException;
import org.jivesoftware.openfire.muc.MUCOccupant;
import org.jivesoftware.openfire.muc.MUCRoom;
import org.jivesoftware.openfire.muc.Role;
import org.jivesoftware.openfire.stanzaid.StanzaIDUtil;
import org.jivesoftware.openfire.user.UserNotFoundException;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Presence;

import java.util.List;
import java.util.Set;
import java.util.function.BiPredicate;
import java.util.stream.Collectors;

/** ROOM of Openfire's; ASKS: whether the room (the first) wants a proof of work from somebody. */
record OpenfireRoom(MUCRoom room, BiPredicate<JID, JID> asks) implements Room {
    private static final QName OCCUPANT_ID = QName.get("occupant-id", "urn:xmpp:occupant-id:0");

    @Override
    public String address() {
        return room.getJID().toBareJID();
    }

    @Override
    public Affiliation affiliation(JID user) {
        return room.getAffiliation(user);
    }

    @Override
    public boolean isMembersOnly() {
        return room.isMembersOnly();
    }

    @Override
    public boolean isLocked() {
        return room.isLocked();
    }

    @Override
    public String password() {
        return room.isPasswordProtected() ? room.getPassword() : null;
    }

    @Override
    public boolean asks(JID user) {
        return asks.test(room.getJID(), user);
    }

    @Override
    public boolean isArchived() {
        return room.isLogEnabled();
    }

    @Override
    public Set<String> here() {
        return room.getOccupants().stream().map(MUCOccupant::getUserAddress).filter(a -> a != null).map(JID::toBareJID)
            .collect(Collectors.toSet());
    }

    @Override
    public boolean isIn(JID user) {
        return room.getOccupantByFullJID(user) != null;
    }

    @Override
    public boolean isModerator(JID user) {
        Affiliation affiliation = room.getAffiliation(user);
        MUCOccupant occupant = room.getOccupantByFullJID(user);
        return affiliation == Affiliation.owner || affiliation == Affiliation.admin
            || occupant != null && occupant.getRole() == Role.moderator;
    }

    @Override
    public boolean isReserved(String nick, JID user) {
        JID member = room.getMemberForReservedNickname(nick);
        return member != null && !member.asBareJID().equals(user.asBareJID());
    }

    @Override
    public boolean isBarred(String nick, JID user) {
        String own = room.isLoginRestrictedToNickname() ? room.getReservedNickname(user) : null;
        return own != null && !own.equalsIgnoreCase(nick);
    }

    @Override
    public boolean isTaken(String nick, JID user) {
        try {
            return room.getOccupantsByNickname(nick).stream().anyMatch(o -> !o.getUserAddress().asBareJID().equals(user.asBareJID()));
        } catch (UserNotFoundException e) {
            return false;
        }
    }

    /** The least of the roles his devices have in the room: a moderator may have taken his voice. */
    private Role role(JID user) {
        try {
            return room.getOccupantsByBareJID(user.asBareJID()).stream().map(MUCOccupant::getRole).max(Role::compareTo).orElseGet(() -> room.getRole(user));
        } catch (UserNotFoundException e) {
            return room.getRole(user);
        }
    }

    /** What Openfire does with the line of somebody in the room (MultiUserChatServiceImpl.processRegularStanza). */
    @Override
    public void say(Message message, String nick, JID user) throws ForbiddenException {
        MUCOccupant sender = new MUCOccupant(room, nick, role(user), room.getAffiliation(user), user, new Presence());
        StanzaIDUtil.ensureUniqueAndStableStanzaID(message, room.getJID());
        Element element = message.getElement();
        List.copyOf(element.elements(OCCUPANT_ID)).forEach(element::remove);
        element.addElement(OCCUPANT_ID).addAttribute("id", sender.getOccupantId());
        room.sendPublicMessage(message, sender);
    }
}
