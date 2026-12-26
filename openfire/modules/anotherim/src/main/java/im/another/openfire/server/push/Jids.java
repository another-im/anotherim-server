/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.xmpp.packet.JID;

import java.net.IDN;
import java.util.Locale;

/** JIDs as the lists keep them and a sender is compared. */
final class Jids {
    private Jids() {
    }

    /** The JID, or null for text that is none. */
    static JID parse(String text) {
        if (text == null || text.isEmpty() || text.length() > 3071) {
            return null;
        }
        int slash = text.indexOf('/');
        String bare = slash < 0 ? text : text.substring(0, slash);
        int at = bare.indexOf('@');
        if (at == 0 || at == bare.length() - 1 || at != bare.lastIndexOf('@') || bare.isEmpty()
            || slash == text.length() - 1 || bare.chars().anyMatch(Character::isWhitespace)) {
            return null;
        }
        try {
            return new JID(text);
        } catch (RuntimeException e) {
            return null;
        }
    }

    /** The bare JID, lower case, its domain as an A-label: münchen.de and xn--mnchen-3ya.de are one. */
    static String key(JID jid) {
        String domain = jid.getDomain();
        try {
            domain = IDN.toASCII(domain);
        } catch (IllegalArgumentException e) {
            // no IDN: as it is
        }
        domain = domain.toLowerCase(Locale.ROOT);
        return jid.getNode() == null ? domain : jid.getNode().toLowerCase(Locale.ROOT) + "@" + domain;
    }

    /** The key of any JID's bare part, or null. */
    static String key(String text) {
        JID jid = parse(text);
        return jid == null ? null : key(jid);
    }

    /** The key of a JID that is a bare one, or null. */
    static String bareKey(String text) {
        JID jid = parse(text);
        return jid == null || jid.getResource() != null ? null : key(jid);
    }

    /** A nick as a room's occupant JID carries it, or null. */
    static String nick(String text) {
        try {
            String nick = JID.resourceprep(text);
            return nick == null || nick.isEmpty() ? null : nick;
        } catch (RuntimeException e) {
            return null;
        }
    }
}
