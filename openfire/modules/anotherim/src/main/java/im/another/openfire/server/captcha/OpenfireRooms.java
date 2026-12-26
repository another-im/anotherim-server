/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.muc.Affiliation;
import org.jivesoftware.openfire.muc.MUCRoom;
import org.jivesoftware.openfire.muc.MultiUserChatService;
import org.jivesoftware.openfire.user.UserNotFoundException;
import org.xmpp.packet.JID;
import org.xmpp.packet.Packet;

import java.util.Map;

/** Openfire's rooms, of SERVICES, by their domain. */
final class OpenfireRooms implements Rooms {
    private final Map<String, MultiUserChatService> services;

    OpenfireRooms(Map<String, MultiUserChatService> services) {
        this.services = services;
    }

    private MUCRoom room(JID address) {
        MultiUserChatService service = services.get(address.getDomain());
        return service == null || address.getNode() == null ? null : service.getChatRoom(address.getNode());
    }

    @Override
    public boolean isRoom(JID address) {
        return address.getNode() != null && services.containsKey(address.getDomain());
    }

    @Override
    public boolean isOwner(JID address, JID user) {
        MUCRoom room = room(address);
        return room != null && room.getAffiliation(user) == Affiliation.owner;
    }

    @Override
    public boolean isStranger(JID address, JID user) {
        MUCRoom room = room(address);
        return room != null && room.getAffiliation(user) == Affiliation.none;
    }

    /** The order is ejabberd's: a password or a list of members is the room's own question and stands alone. */
    @Override
    public Standing standing(JID address, JID user, String nick) {
        MUCRoom room = room(address);
        if (room == null || room.getAffiliation(user) != Affiliation.none || room.getOccupantByFullJID(user) != null
                || room.isMembersOnly() || room.isPasswordProtected() || room.isLocked()) {
            return Standing.NOT_ASKED;
        }
        if (nick != null && taken(room, user, nick)) {
            return Standing.NICK_TAKEN;
        }
        return room.getMaxUsers() > 0 && room.getOccupantsCount() >= room.getMaxUsers() ? Standing.FULL : Standing.ASKED;
    }

    private static boolean taken(MUCRoom room, JID user, String nick) {
        try {
            return room.getOccupantsByNickname(nick).stream().anyMatch(o -> !o.getUserAddress().asBareJID().equals(user.asBareJID()));
        } catch (UserNotFoundException e) {
            return false;
        }
    }

    @Override
    public boolean isHere(JID user) {
        return XMPPServer.getInstance().getServerInfo().getXMPPDomain().equals(user.getDomain());
    }

    @Override
    public boolean reachable(JID user) {
        return !isHere(user) || XMPPServer.getInstance().getSessionManager().getSession(user) != null;
    }

    @Override
    public void route(Packet packet) {
        XMPPServer.getInstance().getPacketRouter().route(packet);
    }
}
