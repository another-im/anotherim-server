/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.bounds;

import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.Session;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;

/**
 * Refuses a message past the bounds where it comes in, from a client, another server or an external component. Its
 * sender gets not-acceptable with nothing of the message in it; an error is dropped without an answer. What the server
 * makes itself (its rooms' messages, personal events, archive results) is not looked at, and neither is an archive's
 * result (XEP-0313) from another server or a component, when it comes from an address without a resource, as an
 * archive's does, with no body and nothing encrypted beside it.
 */
class Gate implements PacketInterceptor {
    private static final Logger Log = LoggerFactory.getLogger(Gate.class);
    static final String TEXT = "The message is too large";

    enum Source { CLIENT, ELSEWHERE, OURS }

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed)
            throws PacketRejectedException {
        if (!incoming || processed || !(packet instanceof Message message)) {
            return;
        }
        Source source = source(message.getFrom());
        if (source == Source.OURS || source == Source.ELSEWHERE && isArchiveResult(message)) {
            return;
        }
        String past;
        try {
            past = Bounds.current().past(message.getElement());
        } catch (RuntimeException | StackOverflowError e) {
            // caught here: Openfire would log the stanza with it, and let it through
            past = "it cannot be read (" + e.getClass().getSimpleName() + ")";
        }
        if (past != null) {
            Log.info("Message from {} to {} refused: {}", message.getFrom(), message.getTo(), past);
            if (message.getType() != Message.Type.error) {
                answer(message, session);
            }
            throw new PacketRejectedException(TEXT); // with no answer of Openfire's own, which repeats the thread
        }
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

    private static boolean isArchiveResult(Message message) {
        return message.getFrom().getResource() == null && !Bounds.isPlain(message.getElement())
            && Bounds.child(message.getElement(), "result", "urn:xmpp:mam:2") != null;
    }

    static Message error(Message message) {
        Message error = new Message();
        error.setID(message.getID());
        error.setTo(message.getFrom());
        error.setFrom(message.getTo() == null ? message.getFrom().asBareJID() : message.getTo());
        error.setError(new PacketError(PacketError.Condition.not_acceptable, PacketError.Type.modify, TEXT, "en"));
        return error;
    }

    private static void answer(Message message, Session session) {
        if (session != null) {
            session.process(error(message));
        } else {
            XMPPServer.getInstance().getMessageRouter().route(error(message));
        }
    }
}
