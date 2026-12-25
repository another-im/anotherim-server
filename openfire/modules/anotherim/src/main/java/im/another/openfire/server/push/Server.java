/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.dom4j.Element;

import java.util.List;
import java.util.Set;

/** What the decisions ask of the server around them; the tests stand in for it. */
interface Server {
    enum Device {
        /** No session. */
        NONE,
        /** Connected and answering. */
        ACTIVE,
        /** Its connection is gone, the session held for resumption (XEP-0198). */
        HELD,
        /** Connected, and not acknowledging what was sent. */
        AWAY
    }

    /** A room among the user's bookmarks (XEP-0402). */
    enum Bookmark {
        /** It is none, or none any more. */
        NONE,
        /** It is one, not to be entered by itself. */
        KEPT,
        /** One to be entered by itself. */
        ENTERED,
        /** It could not be read. */
        UNKNOWN
    }

    /** What the decisions compare by, in ms: it is never set back. */
    long now();

    /** The time, in unix ms, as the user and others have it. */
    long wall();

    /** This server's domain, as an A-label. */
    String domain();

    Device device(String username, String resource);

    /** The user's own name for a contact, or null. */
    String rosterName(String username, String contact);

    /** A room's name in the user's bookmarks, or null. */
    String bookmarkName(String username, String room);

    boolean isBookmarked(String username, String room);

    /** Asks the database unless Openfire remembers it. */
    Bookmark bookmark(String username, String room);

    /** Whether a room lets the user in, as it is now; true for one that is not this server's. */
    boolean letsIn(String username, String room);

    /** Who of this server's users is in a room, "username/resource" each; null for a room that is not this server's. */
    Set<String> present(String room);

    /** The devices of another.im's at the resource are in the rooms it is in now. */
    void seat(String username, String resource);

    /** The user's devices are of the room no more, until one comes in again. */
    void unseat(String username, String room);

    /** The nicks the user's sessions have in a room, as it told them; null when none is known to be in it. */
    Set<String> ownNicks(String room, String username);

    /** The user's occupant id in a room: of one elsewhere as it told a session that is in it. Or null. */
    String occupantId(String room, String username);

    /** The nicks present in a room of this server's, or null for another. */
    List<String> occupants(String room);

    /** Whether the user has a privacy or block list at all. */
    boolean blocksAnybody(String username);

    /** Whether the user blocks the sender. */
    boolean isBlocked(String username, String from, boolean presence);

    /** Whether an App Server that is a component here is not connected. */
    boolean isAway(String serviceDomain);

    /** Whether an external component (XEP-0114) of that domain is connected. */
    boolean isComponent(String domain);

    byte[] collapseSecret();

    /**
     * Publishes to the registration's App Server.
     *
     * @param form the notification's, or null for a contentless one
     * @param told whether it tells the user something: a held session then ends its time sooner
     */
    void publish(Registration registration, Element form, boolean told);

    /** The account's session at the resource has, or no longer has, a registration. */
    void registered(String username, String resource, boolean has);
}
