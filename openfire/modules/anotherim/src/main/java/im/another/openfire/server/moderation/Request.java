/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.moderation;

import org.dom4j.Element;
import org.xmpp.packet.IQ;

import java.util.regex.Pattern;

/** What a moderator asks for (XEP-0425): the message with this stanza id of the room is to go, and why. */
record Request(String id, String reason) {
    static final String NAMESPACE = "urn:xmpp:message-moderate:1";
    static final String RETRACT = "urn:xmpp:message-retract:1";
    static final int REASON_MAX = 1000;
    /** A room's stanza ids are UUIDs; others that are no pattern to a database are let through. */
    private static final Pattern ID = Pattern.compile("[A-Za-z0-9.:_-]{1,128}");

    /** Null when it is no such request, or one that cannot be done. */
    static Request of(IQ iq) {
        Element moderate = iq.getChildElement();
        if (iq.getType() != IQ.Type.set || moderate == null || !"moderate".equals(moderate.getName())
            || !NAMESPACE.equals(moderate.getNamespaceURI()) || Stanzas.child(moderate, "retract", RETRACT) == null) {
            return null;
        }
        String id = moderate.attributeValue("id");
        Element reason = Stanzas.child(moderate, "reason", NAMESPACE);
        String why = reason == null ? "" : reason.getText().strip();
        return id == null || !ID.matcher(id).matches() || why.length() > REASON_MAX ? null : new Request(id, why);
    }
}
