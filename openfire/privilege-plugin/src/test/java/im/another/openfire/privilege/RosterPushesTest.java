/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.privilege;

import org.dom4j.Element;
import org.jivesoftware.openfire.roster.RosterItem;
import org.junit.jupiter.api.Test;
import org.xmpp.packet.JID;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class RosterPushesTest {

    private static final RosterItem ITEM = new RosterItem(1, new JID("friend@far.example"), RosterItem.SUB_TO, RosterItem.ASK_SUBSCRIBE,
        RosterItem.RECV_NONE, "Friend", List.of("Friends"));

    @Test
    void aChangeIsPushedToWhomItIsGranted() {
        final Fakes s = new Fakes("roster get");
        final RosterPushes pushes = new RosterPushes(s, s.grants);
        pushes.push("ann", ITEM, false);
        final Element push = s.gateway.last();
        assertEquals("set ann@example.org gw.example.org", push.attributeValue("type") + " " + push.attributeValue("from") + " " + push.attributeValue("to"));
        final Element item = push.element("query").element("item");
        assertEquals("friend@far.example Friend to subscribe Friends", item.attributeValue("jid") + " " + item.attributeValue("name") + " "
            + item.attributeValue("subscription") + " " + item.attributeValue("ask") + " " + item.elementText("group"));
        pushes.push("ann", ITEM, true);
        assertEquals("remove", s.gateway.last().element("query").element("item").attributeValue("subscription"));
        assertTrue(s.other.sent.isEmpty());
        // the component's answer ends here
        assertTrue(s.comes(s.gateway, "<iq type='result' from='gw.example.org' to='ann@example.org' id='" + push.attributeValue("id") + "'/>"));
        assertFalse(s.comes(null, "<iq type='result' from='far.example' to='ann@example.org' id='" + push.attributeValue("id") + "'/>"));
    }

    @Test
    void notWithoutIt() {
        for (final String grant : new String[] {"roster set", "roster both nopush", "message outgoing"}) {
            final Fakes s = new Fakes(grant);
            new RosterPushes(s, s.grants).push("ann", ITEM, false);
            assertTrue(s.gateway.sent.isEmpty());
        }
    }
}
