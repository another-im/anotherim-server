/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.bounds;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.Session;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;

import java.util.List;
import java.util.Set;

/**
 * Refuses a message past the bounds where it comes in, from a client, another server or an external component; those
 * two have a margin. Its sender gets policy-violation with nothing of the message in it; an error is dropped without an
 * answer. The same holds for a presence, which is dropped (Openfire tells a client of its own), and, with twice the
 * elements and any size, for an iq that publishes to a node, since it becomes a message to others. Any other iq is held
 * to the depth alone; an answer of a client's that is past it goes on emptied, as an error, since Openfire would answer
 * its refusal, and one from elsewhere is dropped.
 *
 * What the server makes itself (its rooms' messages, personal events, archive results) is not looked at. What an
 * archive elsewhere sends to who asked it (XEP-0313) is not refused: a result, alone or with hints not to keep it, from
 * an address without a resource to a session that is there, or to one of another server. Past a bound it is passed on
 * with no-store and no-copy (XEP-0334), so that it is kept nowhere and copied to nobody. Its depth is held to the bound
 * all the same.
 */
class Gate implements PacketInterceptor {
    private static final Logger Log = LoggerFactory.getLogger(Gate.class);
    static final String TEXT = "The message is too large";
    private static final String STANZAS = "urn:ietf:params:xml:ns:xmpp-stanzas";
    private static final String HINTS = "urn:xmpp:hints";
    private static final Set<String> NOT_KEPT = Set.of("no-store", "no-copy", "no-permanent-store");
    /** The most lines a minute in the log. */
    private static final int LINES = 5;

    private long minute;
    private int lines;

    enum Source { CLIENT, ELSEWHERE, OURS }

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed)
            throws PacketRejectedException {
        if (!incoming || processed) {
            return;
        }
        Source source = source(packet.getFrom());
        if (source == Source.OURS) {
            return;
        }
        Bounds bounds = source == Source.CLIENT ? Bounds.current() : Bounds.current().withMargin();
        String past;
        boolean deep = true;
        try {
            past = past(packet, bounds);
            deep = past != null && bounds.tooDeep(packet.getElement());
        } catch (RuntimeException | StackOverflowError e) {
            // caught here: Openfire would log the stanza with it, and let it through
            past = "it cannot be read (" + e.getClass().getSimpleName() + ")";
        }
        if (past == null) {
            return;
        }
        if (!deep && source == Source.ELSEWHERE && packet instanceof Message message && isArchiveResult(message)) {
            for (String hint : List.of("no-store", "no-copy")) {
                if (message.getElement().element(QName.get(hint, HINTS)) == null) {
                    message.getElement().addElement(hint, HINTS);
                }
            }
            return;
        }
        log(packet, past);
        if (session != null && packet instanceof IQ iq && iq.isResponse()) {
            iq.getElement().clearContent();
            iq.setError(error());
            return;
        }
        throw refusal(packet, session);
    }

    private static String past(Packet packet, Bounds bounds) {
        if (!(packet instanceof IQ iq)) {
            return bounds.past(packet.getElement());
        }
        if (iq.getType() == IQ.Type.set && publishes(iq.getElement())) {
            return bounds.pastPublishing(iq.getElement());
        }
        return bounds.tooDeep(iq.getElement()) ? "nested too deeply" : null;
    }

    private void log(Packet packet, String past) {
        int more = line(System.currentTimeMillis() / 60000);
        if (more > 0) {
            Log.info("{} more were refused, not in this log", more);
        }
        if (more >= 0) {
            Log.info("A {} from {} to {} is refused: {}", packet.getElement().getName(), packet.getFrom(), packet.getTo(), past);
        }
    }

    /** -1 for a line too many in this MINUTE; else how many were left out in the one before. */
    synchronized int line(long now) {
        int more = 0;
        if (now != minute) {
            more = Math.max(0, lines - LINES);
            minute = now;
            lines = 0;
        }
        return ++lines <= LINES ? more : -1;
    }

    /** Who sent it. Openfire hands a plugin no stream, so it is told by the address, which the server has checked. */
    static Source source(JID from) {
        XMPPServer server = XMPPServer.getInstance();
        if (from == null) {
            return Source.OURS;
        }
        if (server.getServerInfo().getXMPPDomain().equals(from.getDomain())) {
            // the server writes as an account by its bare address (personal events)
            return from.getNode() != null && from.getResource() != null ? Source.CLIENT : Source.OURS;
        }
        if (server.getSessionManager().getComponentSession(from.getDomain()) != null) {
            return Source.ELSEWHERE;
        }
        return server.matchesComponent(from) ? Source.OURS : Source.ELSEWHERE;
    }

    /** An iq that publishes to a node, or holds one that does (XEP-0356). */
    private static boolean publishes(Element iq) {
        for (Element child : iq.elements()) {
            if ("pubsub".equals(child.getName()) && Bounds.named(child, "publish") != null
                    || "privileged_iq".equals(child.getName()) && child.elements().stream().anyMatch(Gate::publishes)) {
                return true;
            }
        }
        return false;
    }

    private static boolean isArchiveResult(Message message) {
        JID to = message.getTo();
        if (message.getFrom().getResource() != null || to == null || to.getResource() == null) {
            return false;
        }
        int results = 0;
        for (Element child : message.getElement().elements()) {
            if ("result".equals(child.getName()) && "urn:xmpp:mam:2".equals(child.getNamespaceURI())) {
                results++;
            } else if (!HINTS.equals(child.getNamespaceURI()) || !NOT_KEPT.contains(child.getName())) {
                return false;
            }
        }
        return results == 1 && mayHaveAsked(to);
    }

    /**
     * A session here, or an address elsewhere, of which its own server knows. To a resource that is not there the
     * message would go to the account's others, to a room here to an occupant.
     */
    private static boolean mayHaveAsked(JID to) {
        XMPPServer server = XMPPServer.getInstance();
        if (server.getServerInfo().getXMPPDomain().equals(to.getDomain())) {
            return server.getSessionManager().getSession(to) != null;
        }
        return server.getSessionManager().getComponentSession(to.getDomain()) == null && !server.matchesComponent(to);
    }

    /**
     * The exception to throw, the sender told. Openfire answers a message with its thread in it, and neither a message
     * nor an iq from elsewhere at all: those are answered here. An iq or a presence of a client's it answers itself.
     */
    private static PacketRejectedException refusal(Packet packet, Session session) {
        PacketRejectedException refusal = new PacketRejectedException(TEXT);
        if (packet instanceof Message message) {
            if (message.getType() != Message.Type.error) {
                Message error = addressed(new Message(), message);
                if (session != null) {
                    session.process(error);
                } else {
                    XMPPServer.getInstance().getMessageRouter().route(error);
                }
            }
            return refusal;
        }
        refusal.setRejectionError(error());
        if (packet instanceof IQ iq) {
            if (session == null && !iq.isResponse()) {
                XMPPServer.getInstance().getIQRouter().route(addressed(new IQ(IQ.Type.error), iq));
            } else if (session != null && iq.getChildElement() != null) {
                iq.getChildElement().clearContent(); // Openfire's answer repeats it
            }
        }
        return refusal;
    }

    private static <T extends Packet> T addressed(T error, Packet refused) {
        error.setID(refused.getID());
        error.setTo(refused.getFrom());
        error.setFrom(refused.getTo() == null ? refused.getFrom().asBareJID() : refused.getTo());
        error.setError(error());
        return error;
    }

    /** Not not-acceptable, which a room answers who is not in it (XEP-0045). Tinder has no name for this condition. */
    private static PacketError error() {
        Element error = DocumentHelper.createElement("error");
        error.addAttribute("type", "modify");
        error.addElement("policy-violation", STANZAS);
        error.addElement("text", STANZAS).addText(TEXT);
        return new PacketError(error);
    }
}
