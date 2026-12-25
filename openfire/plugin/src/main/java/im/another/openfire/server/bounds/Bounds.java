/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.bounds;

import im.another.openfire.server.common.Settings;
import org.dom4j.Element;

import java.nio.charset.StandardCharsets;

/**
 * The most bytes, elements (and as many attributes) and levels of a message or a presence; 0 is no limit. Every
 * element counts, the stanza too, which is level 1. The size is the stanza's as XML, whatever wraps the message; but a
 * pubsub event is held to all but the size where it is the content (no body and nothing encrypted beside it), the size
 * of MUC/Sub's event and of a carbon is that of the message inside, and in these the rest, what is beside the content,
 * is held to the size too.
 */
record Bounds(int size, int elements, int depth) {
    private static final String EVENT = "http://jabber.org/protocol/pubsub#event";
    private static final String CARBONS = "urn:xmpp:carbons:2";

    static Bounds current() {
        return new Bounds(Settings.number("bounds.size", 262144), Settings.number("bounds.elements", 4096),
            Settings.number("bounds.depth", 64));
    }

    /** What another server and a component may send: a room there adds its own to a member's message. */
    Bounds withMargin() {
        return new Bounds(size == 0 ? 0 : size + 4096, elements == 0 ? 0 : elements + 64, depth == 0 ? 0 : depth + 8);
    }

    /** Which bound STANZA is past, or null. */
    String past(Element stanza) {
        String past = pastStructure(stanza);
        return past != null || size == 0 || fits(stanza) ? past : "too large";
    }

    /** The same but for the size. */
    String pastStructure(Element stanza) {
        return new Count().past(stanza, 1);
    }

    /** One pass over the elements, which ends at the bound. */
    private final class Count {
        private int counted;
        private int attributes;

        String past(Element element, int level) {
            if (depth > 0 && level > depth) {
                return "nested too deeply";
            }
            if (elements > 0 && ++counted > elements) {
                return "too many elements";
            }
            attributes += element.attributeCount();
            if (elements > 0 && attributes > elements) {
                return "too many attributes";
            }
            for (Element child : element.elements()) {
                String past = past(child, level + 1);
                if (past != null) {
                    return past;
                }
            }
            return null;
        }
    }

    private boolean fits(Element message) {
        int whole = bytes(message);
        if (whole <= size) {
            return true;
        }
        if (!"message".equals(message.getName()) || isPlain(message)) {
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

    private static boolean isPlain(Element message) {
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

    private static Element child(Element element, String name, String namespace) {
        for (Element child : element.elements()) {
            if (name.equals(child.getName()) && namespace.equals(child.getNamespaceURI())) {
                return child;
            }
        }
        return null;
    }

    /** A child by its name alone, whatever its namespace. */
    static Element named(Element element, String name) {
        for (Element child : element.elements()) {
            if (name.equals(child.getName())) {
                return child;
            }
        }
        return null;
    }
}
