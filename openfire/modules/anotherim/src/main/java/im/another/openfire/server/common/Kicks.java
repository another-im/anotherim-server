/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.dom4j.Element;
import org.dom4j.QName;
import org.xmpp.packet.Presence;

/** Who was put out of a room by somebody. */
public final class Kicks {
    private static final String MUC_USER = "http://jabber.org/protocol/muc#user";

    private Kicks() {
    }

    /** The room tells an occupant that somebody put him out. */
    public static boolean isKick(Presence presence) {
        Element x = presence.getElement().element(QName.get("x", MUC_USER));
        Element item = x == null ? null : x.element("item");
        if (item == null || item.element("actor") == null) {
            return false; // Openfire puts out who no longer answers with the same code, and names nobody
        }
        boolean self = false;
        boolean put = false;
        for (Element status : x.elements("status")) {
            self |= "110".equals(status.attributeValue("code"));
            put |= "307".equals(status.attributeValue("code")) || "301".equals(status.attributeValue("code"));
        }
        return self && put;
    }
}
