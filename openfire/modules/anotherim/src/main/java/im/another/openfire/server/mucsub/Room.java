/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import org.jivesoftware.openfire.muc.Affiliation;
import org.jivesoftware.openfire.muc.ForbiddenException;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import java.util.Set;

/** One of Openfire's rooms, as MUC/Sub sees it. */
interface Room {
    String address();

    Affiliation affiliation(JID user);

    boolean isMembersOnly();

    boolean isLocked();

    /** Null without one. */
    String password();

    /** Whether it would ask USER for a proof of work first. */
    boolean asks(JID user);

    /** Whether it has an archive. */
    boolean isArchived();

    /** The bare addresses of those in it. */
    Set<String> here();

    boolean isIn(JID user);

    boolean isModerator(JID user);

    /** Whether somebody else has NICK reserved. */
    boolean isReserved(String nick, JID user);

    /** Whether the room takes USER under the nick he has reserved alone, and NICK is another. */
    boolean isBarred(String nick, JID user);

    /** Whether somebody else is in the room as NICK. */
    boolean isTaken(String nick, JID user);

    /** Says MESSAGE to all as USER under NICK, who is not in the room, with the role he would have there, or has with another device. */
    void say(Message message, String nick, JID user) throws ForbiddenException;
}
