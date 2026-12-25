/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.bounds;

import im.another.openfire.server.common.Settings;
import org.dom4j.Element;

import java.nio.charset.StandardCharsets;

/**
 * The most bytes, elements and levels of a message; 0 is no limit. Every element counts, the message too, which is
 * level 1. The size is the stanza's as XML, whatever wraps the message; but a pubsub event is held to the elements and
 * the depth alone where it is the content (no body and nothing encrypted beside it), MUC/Sub's event and a carbon are
 * judged by the message inside, and in these the rest, what is beside the content, is held to the size too.
 */
record Bounds(int size, int elements, int depth) {
    private static final String EVENT = "http://jabber.org/protocol/pubsub#event";
    private static final String CARBONS = "urn:xmpp:carbons:2";

    static Bounds current() {
        return new Bounds(Settings.number("bounds.size", 262144), Settings.number("bounds.elements", 4096),
            Settings.number("bounds.depth", 64));
    }

    /** Which bound MESSAGE is past, or null. */
    String past(Element message) {
        int counted = count(message, 1, 0);
        if (counted < 0) {
            return counted == DEEP ? "nested too deeply" : "too many elements";
        }
        return size == 0 || fits(message) ? null : "too large";
    }

    private static final int DEEP = -1;
    private static final int MANY = -2;

    /** One pass over the elements, which ends at the bound: their number, or DEEP or MANY. */
    private int count(Element element, int level, int before) {
        if (depth > 0 && level > depth) {
            return DEEP;
        }
        int counted = before + 1;
        if (elements > 0 && counted > elements) {
            return MANY;
        }
        for (Element child : element.elements()) {
            counted = count(child, level + 1, counted);
            if (counted < 0) {
                return counted;
            }
        }
        return counted;
    }

    private boolean fits(Element message) {
        int whole = bytes(message);
        if (whole <= size) {
            return true;
        }
        if (isPlain(message)) {
            return false;
        }
        Element event = child(message, "event", EVENT);
        Element inner = carbon(message);
        if (inner == null && event != null) {
            inner = delivered(event);
        }
        if (inner != null) {
            return whole - bytes(inner) <= size && fits(inner);
        }
        return event != null && whole - bytes(event) <= size;
    }

    static int bytes(Element element) {
        return element.asXML().getBytes(StandardCharsets.UTF_8).length;
    }

    static boolean isPlain(Element message) {
        return named(message, "body") != null || named(message, "encrypted") != null;
    }

    /** The message a carbon holds, or null. */
    private static Element carbon(Element message) {
        Element carbon = child(message, "received", CARBONS);
        if (carbon == null) {
            carbon = child(message, "sent", CARBONS);
        }
        Element forwarded = carbon == null ? null : named(carbon, "forwarded");
        return forwarded == null ? null : named(forwarded, "message");
    }

    /** The message MUC/Sub's event holds, or null. */
    private static Element delivered(Element event) {
        for (Element items : event.elements()) {
            for (Element item : items.elements()) {
                Element message = "items".equals(items.getName()) && "item".equals(item.getName()) ? named(item, "message") : null;
                if (message != null) {
                    return message;
                }
            }
        }
        return null;
    }

    static Element child(Element element, String name, String namespace) {
        for (Element child : element.elements()) {
            if (name.equals(child.getName()) && namespace.equals(child.getNamespaceURI())) {
                return child;
            }
        }
        return null;
    }

    /** A child by its name alone, whatever its namespace. */
    private static Element named(Element element, String name) {
        for (Element child : element.elements()) {
            if (name.equals(child.getName())) {
                return child;
            }
        }
        return null;
    }
}
