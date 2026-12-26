/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import org.dom4j.Element;
import org.dom4j.QName;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;

import java.sql.SQLException;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * The option in a room's form for its owner, by the name ejabberd has for it: the standard has none. Openfire's handler knows nothing of it: the field is put into the form it
 * hands out, and the value of one sent back is kept once that handler has taken the form.
 */
final class Option {
    static final String FIELD = "captcha_protected";
    private static final String OWNER = "http://jabber.org/protocol/muc#owner";
    private static final QName FORM = QName.get("x", "jabber:x:data");
    private static final int WAITING = 1000;
    private static final Logger Log = LoggerFactory.getLogger(Option.class);

    private record Sent(String owner, String room, String id) {
    }

    private final Rooms rooms;
    private final Protected chosen;
    /** The value an owner has sent, until Openfire's answer: that is routed within the same request. */
    private final Map<Sent, Boolean> waiting = new LinkedHashMap<>() {
        @Override
        protected boolean removeEldestEntry(Map.Entry<Sent, Boolean> eldest) {
            return size() > WAITING;
        }
    };

    Option(Rooms rooms, Protected chosen) {
        this.rooms = rooms;
        this.chosen = chosen;
    }

    /** Looks at an iq on its way in; ACTIVE: there is a proof of work to ask for. */
    void look(IQ iq, boolean active) {
        JID from = iq.getFrom();
        JID to = iq.getTo();
        if (from == null || to == null) {
            return;
        }
        if (iq.getType() == IQ.Type.set) {
            Boolean value = value(iq);
            if (value != null && rooms.isRoom(to) && rooms.isOwner(to, from)) {
                synchronized (waiting) {
                    waiting.put(new Sent(from.toString(), to.toBareJID(), iq.getID()), value);
                }
            }
        } else if (iq.isResponse() && from.getNode() != null && from.getResource() == null && rooms.isRoom(from)) {
            Boolean value;
            synchronized (waiting) {
                value = waiting.remove(new Sent(to.toString(), from.toBareJID(), iq.getID()));
            }
            if (iq.getType() == IQ.Type.result) {
                if (value != null) {
                    keep(from.toBareJID(), value);
                } else if (active) {
                    offer(iq, from.toBareJID());
                }
            }
        }
    }

    private void keep(String room, boolean value) {
        try {
            chosen.set(room, value);
        } catch (SQLException e) {
            Log.error("That {} is {} a CAPTCHA is not written down: it holds until the next start", room, value ? "behind" : "without", e);
        }
    }

    private void offer(IQ iq, String room) {
        Element form = form(iq);
        if (form == null || !"form".equals(form.attributeValue("type")) || value(form) != null) {
            return;
        }
        Element field = form.addElement("field");
        field.addAttribute("var", FIELD).addAttribute("type", "boolean").addAttribute("label", "Make room CAPTCHA protected");
        field.addElement("value").setText(chosen.contains(room) ? "1" : "0");
    }

    private static Element form(IQ iq) {
        Element query = iq.getElement().element(QName.get("query", OWNER));
        return query == null ? null : query.element(FORM);
    }

    private static Boolean value(IQ iq) {
        Element form = form(iq);
        return form == null || !"submit".equals(form.attributeValue("type")) ? null : value(form);
    }

    private static Boolean value(Element form) {
        for (Element field : form.elements("field")) {
            if (FIELD.equals(field.attributeValue("var"))) {
                String value = field.elementTextTrim("value");
                return "1".equals(value) || "true".equals(value) ? Boolean.TRUE
                    : "0".equals(value) || "false".equals(value) ? Boolean.FALSE : null;
            }
        }
        return null;
    }
}
