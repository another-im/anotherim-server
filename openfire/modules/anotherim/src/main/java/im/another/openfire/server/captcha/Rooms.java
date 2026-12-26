/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import org.xmpp.packet.JID;
import org.xmpp.packet.Packet;

/** What the CAPTCHA needs of Openfire's rooms. */
interface Rooms {
    enum Standing {
        /** The room lets them in, or refuses them, by its own rules: members, admins, owners, banned, a password. */
        NOT_ASKED,
        NICK_TAKEN,
        FULL,
        ASKED
    }

    /** Whether ADDRESS is of one of this server's rooms. */
    boolean isRoom(JID address);

    boolean isOwner(JID room, JID user);

    /** Whether USER has no affiliation with ROOM. */
    boolean isStranger(JID room, JID user);

    /** What becomes of USER's join as NICK; for the rooms that are behind a CAPTCHA. */
    Standing standing(JID room, JID user, String nick);

    /** Whether USER is of this server's domain. */
    boolean isHere(JID user);

    /** Whether USER can still be reached: a session of this server's is there; true for another server's user. */
    boolean reachable(JID user);

    /** Hands PACKET to the server's router, as if it had just come. */
    void route(Packet packet);
}
