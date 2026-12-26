/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.bounds;

import im.another.openfire.server.common.Settings;
import org.dom4j.Element;

import java.nio.charset.StandardCharsets;

/**
 * The most bytes, elements (and as many attributes) and levels of a message or a presence; 0 is no limit. Every
 * element counts, the stanza too, which is level 1. The size is the stanza's as XML, whatever wraps the message; but a
 * pubsub event is held to what is published, twice the elements and no size (a sticker pack), where it is the content
 * (no body and nothing encrypted beside it), the size
 * of MUC/Sub's event and of a carbon is that of the message inside, and in these the rest, what is beside the content,
 * is held to the size too.
 */
record Bounds(int size, int elements, int published, int depth) {
    private static final String EVENT = "http://jabber.org/protocol/pubsub#event";
    private static final String CARBONS = "urn:xmpp:carbons:2";

    static Bounds current() {
        return of(Settings.number("bounds.size", 262144), Settings.number("bounds.elements", 4096), Settings.number("bounds.depth", 64));
    }

    static Bounds of(int size, int elements, int depth) {
        return new Bounds(size, elements, (int) Math.min(Integer.MAX_VALUE - 64, 2L * elements), depth);
    }

    /** What another server and a component may send: a room there adds its own to a member's message. */
    Bounds withMargin() {
        return new Bounds(size == 0 ? 0 : size + 4096, elements == 0 ? 0 : elements + 64, elements == 0 ? 0 : published + 64,
            depth == 0 ? 0 : depth + 8);
    }

    /** Which bound STANZA is past, or null. */
    String past(Element stanza) {
        String past = new Count(elements, null).past(stanza, 1);
        Element event = past == null ? null : event(stanza);
        if (event != null) {
            // twice the elements, and beside it no more than any message has
            past = new Count(elements, event).past(stanza, 1);
            past = past != null ? past : new Count(published, null).past(stanza, 1);
        }
        return past != null || size == 0 || fits(stanza) ? past : "too large";
    }

    /** The same of an iq that publishes to a node: twice the elements, any size. */
    String pastPublishing(Element iq) {
        return new Count(published, null).past(iq, 1);
    }

    /** Whether STANZA is nested too deeply, whatever else it is. */
    boolean tooDeep(Element stanza) {
        return new Count(0, null).past(stanza, 1) != null;
    }

    /** The pubsub event a message is about, or null. */
    private static Element event(Element stanza) {
        if (!"message".equals(stanza.getName()) || isPlain(stanza) || carbon(stanza) != null) {
            return null;
        }
        Element event = child(stanza, "event", EVENT);
        return event == null || delivered(event) != null ? null : event;
    }

    /** One pass over the elements, which ends at the bound. */
    private final class Count {
        private final int most;
        private final Element left;
        private int counted;
        private int attributes;

        /** At most MOST elements, LEFT out. */
        Count(int most, Element left) {
            this.most = most;
            this.left = left;
        }

        String past(Element element, int level) {
            if (depth > 0 && level > depth) {
                return "nested too deeply";
            }
            if (most > 0 && ++counted > most) {
                return "too many elements";
            }
            attributes += element.attributeCount() + element.additionalNamespaces().size();
            if (most > 0 && attributes > most) {
                return "too many attributes";
            }
            for (Element child : element.elements()) {
                String past = child == left ? null : past(child, level + 1);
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
