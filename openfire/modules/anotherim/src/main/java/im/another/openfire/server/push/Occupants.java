/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.dom4j.Element;
import org.xmpp.packet.JID;
import org.xmpp.packet.Presence;

import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

/**
 * Who a user is in the rooms their sessions are in, as the room itself told
 * them (XEP-0045, status 110): a nick asked for may have been refused, one
 * given up be somebody else's. Of any thread; a day, or so many rooms.
 */
final class Occupants {
    private static final int SESSIONS_MAX = 100;

    private static final class Own {
        final Map<String, String> nicks = new HashMap<>();
        String occupantId;
    }

    private final Bounded<Own> rooms = new Bounded<>(20_000, 86_400_000L);

    /** A room's presence to the user's session; what is not about itself says nothing. */
    void told(String username, String resource, Presence p, long now) {
        JID from = p.getFrom();
        Element user = from == null || from.getResource() == null || p.getType() != null && p.getType() != Presence.Type.unavailable
            ? null : Xml.child(p.getElement(), "x", Xml.MUC_USER);
        if (user == null || user.elements("status").stream().noneMatch(s -> "110".equals(s.attributeValue("code")))) {
            return;
        }
        String key = Bounded.key(username, Jids.key(from));
        synchronized (this) {
            Own own = rooms.get(key, now);
            own = own == null ? new Own() : own;
            if (p.getType() == null) {
                if (own.nicks.size() < SESSIONS_MAX || own.nicks.containsKey(resource)) {
                    own.nicks.put(resource, from.getResource());
                }
                String id = Event.shortId(Xml.attr(Xml.child(p.getElement(), "occupant-id", Xml.OCCUPANT_ID), "id"));
                own.occupantId = id == null ? own.occupantId : id;
            } else {
                own.nicks.remove(resource);
            }
            if (own.nicks.isEmpty()) {
                rooms.remove(key, now);
            } else {
                rooms.put(key, own, now);
            }
        }
    }

    /** The nicks of the user's sessions in the room; null when none is known to be in it. */
    synchronized Set<String> nicks(String room, String username, long now) {
        Own own = rooms.get(Bounded.key(username, room), now);
        return own == null ? null : new HashSet<>(own.nicks.values());
    }

    synchronized String occupantId(String room, String username, long now) {
        Own own = rooms.get(Bounded.key(username, room), now);
        return own == null ? null : own.occupantId;
    }
}
