/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.dom4j.Element;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.pep.PEPService;
import org.jivesoftware.openfire.pubsub.LeafNode;
import org.jivesoftware.openfire.pubsub.PublishedItem;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;

/** The rooms a user keeps (XEP-0402). Openfire asks its database unless it remembers them. */
public final class Bookmarks {
    public static final String NODE = "urn:xmpp:bookmarks:1";
    private static final Logger Log = LoggerFactory.getLogger(Bookmarks.class);

    private Bookmarks() {
    }

    /** The user's bookmarks; null when they have none yet or it cannot be told. */
    public static LeafNode of(String username) {
        XMPPServer server = XMPPServer.getInstance();
        try {
            PEPService pep = server.getIQPEPHandler().getServiceManager()
                .getPEPService(new JID(username, server.getServerInfo().getXMPPDomain(), null, true), false);
            return pep != null && pep.getNode(NODE) instanceof LeafNode node ? node : null;
        } catch (RuntimeException e) {
            Log.debug("No bookmarks read", e);
            return null;
        }
    }

    /** The bookmark of ROOM, its <conference/>; null for none, or one that cannot be read. */
    public static Element of(String username, String room) {
        LeafNode node = of(username);
        try {
            PublishedItem item = node == null ? null : node.getPublishedItem(room);
            return item == null ? null : item.getPayload();
        } catch (RuntimeException e) {
            Log.debug("No bookmark read", e);
            return null;
        }
    }

    /** Whether the room is one to be entered by itself. */
    public static boolean isEntered(Element conference) {
        String autojoin = conference == null ? null : conference.attributeValue("autojoin");
        return "1".equals(autojoin) || "true".equals(autojoin);
    }
}
