/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.moderation;

import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import java.util.List;

/** What moderation needs of a room; used with the room locked. */
interface Room {
    JID address();

    /** The number its messages are kept under in Openfire's own log. */
    long number();

    /** The occupant this user is with this very client, if a moderator now; else null. */
    Stanzas.Moderator moderator(JID user);

    /** To everyone in the room and, as the moderator's, to those that keep its archive. */
    void send(Message notice, JID user);

    /** What a newcomer is shown. */
    List<Message> history();

    void history(List<Message> messages);
}
