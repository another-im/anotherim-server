/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import im.another.openfire.server.common.Bookmarks;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.mucsub.Followers.Follower;
import org.dom4j.DocumentException;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;

import java.sql.SQLException;
import java.util.List;

/**
 * Once, after the update from 202612.2, whose plugin rang a closed phone for the rooms it had been in (the table
 * anotherim_seats) while they were bookmarked to be entered by themselves: those the account follows now, so that a phone
 * nobody opens goes on ringing. One room at a time and each in one statement, so it can be broken off and goes on at the
 * next start; whoever leaves a room or is put out meanwhile has no seat there any more. For the releases that can follow
 * 202612.2 directly; then this class goes.
 */
final class FormerSeats {
    private static final Logger Log = LoggerFactory.getLogger(FormerSeats.class);

    record Seat(String username, String room) {
    }

    /** Whether the user may follow the room, as somebody who had been in it. */
    interface Allowed {
        boolean may(String username, String room);
    }

    private final Followers followers;
    private final String domain;
    private final Allowed allowed;

    FormerSeats(Followers followers, String domain, Allowed allowed) {
        this.followers = followers;
        this.domain = domain;
        this.allowed = allowed;
    }

    static boolean any() throws SQLException {
        return Sql.query("SELECT to_regclass('anotherim_seats') IS NOT NULL", rs -> rs.getBoolean(1)).get(0);
    }

    void takeOver() throws SQLException {
        int taken = 0;
        int left = 0;
        List<Seat> seats = Sql.query("SELECT DISTINCT username, room FROM anotherim_seats ORDER BY username, room",
            rs -> new Seat(rs.getString(1), rs.getString(2)));
        for (Seat s : seats) {
            if (Thread.interrupted()) {
                return;
            }
            try {
                taken += takeOver(s) ? 1 : 0;
            } catch (SQLException | RuntimeException e) {
                left++;
                Log.warn("A room a phone was in is looked at again at the next start: {}", e.toString());
            }
        }
        if (left == 0) {
            followers.seatsAreGone();
        }
        Log.info("{} rooms of closed phones are followed now, as their bookmarks say; {} are left for the next start", taken, left);
    }

    private boolean takeOver(Seat s) throws SQLException {
        String person = s.username + "@" + domain;
        if (isAddress(s.room) && isAddress(person)) {
            Element bookmark = bookmark(person, s.room);
            if (Bookmarks.isEntered(bookmark) && allowed.may(s.username, s.room)) {
                String nick = Following.nick(bookmark.elementText("nick"));
                return followers.take(s, person, new Follower(nick == null ? s.username : nick, null));
            }
        }
        followers.leaveSeat(s.username, s.room);
        return false;
    }

    private static boolean isAddress(String text) {
        try {
            return new JID(text).getNode() != null;
        } catch (IllegalArgumentException e) {
            return false;
        }
    }

    /** From the table itself: Openfire's own way tells a bookmark that is gone and a database that does not answer alike. */
    private static Element bookmark(String person, String room) throws SQLException {
        List<String> payload = Sql.query("SELECT payload FROM ofPubsubItem WHERE serviceID = ? AND nodeID = ? AND id = ? AND payload IS NOT NULL",
            rs -> rs.getString(1), person, Bookmarks.NODE, room);
        try {
            return payload.isEmpty() ? null : DocumentHelper.parseText(payload.get(0)).getRootElement();
        } catch (DocumentException e) {
            return null; // nobody's program reads it either
        }
    }
}
