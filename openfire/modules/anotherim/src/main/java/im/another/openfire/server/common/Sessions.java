/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.SessionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.util.TaskEngine;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;
import org.xmpp.packet.StreamError;

import java.time.Duration;
import java.util.Collection;
import java.util.TimerTask;

/** An account's sessions, and ending one for good. */
public final class Sessions {
    private static final Logger Log = LoggerFactory.getLogger(Sessions.class);

    private static final String STREAMS = "urn:ietf:params:xml:ns:xmpp-streams";

    private Sessions() {
    }

    /** Every session of an account, those waiting to be resumed (XEP-0198) too. */
    public static Collection<ClientSession> of(String username) {
        return SessionManager.getInstance().getSessions(
            new JID(username, XMPPServer.getInstance().getServerInfo().getXMPPDomain(), null, true));
    }

    /**
     * Ends SESSION so that it cannot be resumed. close() does nothing on a session that waits to be resumed, so that
     * one is terminated; one whose connection broke just now, and which waits only after the close, is looked at again.
     * Runs on Openfire's task threads: terminating routes presence.
     */
    public static void end(ClientSession session, StreamError.Condition condition, String text, Duration delay) {
        end(session, new StreamError(condition, text), delay);
    }

    /** The same, by RFC 6120's `reset`, which the library does not know: the client is to log in anew. */
    public static void reset(ClientSession session, String text, Duration delay) {
        end(session, reset(text), delay);
    }

    static StreamError reset(String text) {
        Element error = DocumentHelper.createElement(QName.get("error", "stream", "http://etherx.jabber.org/streams"));
        error.addElement("reset", STREAMS);
        error.addElement("text", STREAMS).setText(text);
        return new StreamError(error);
    }

    private static void end(ClientSession session, StreamError error, Duration delay) {
        session.markNonResumable();
        later(delay, () -> {
            session.close(error);
            terminateDetached(session);
        });
        later(delay.plusSeconds(2), () -> terminateDetached(session));
    }

    private static void terminateDetached(ClientSession session) {
        if (session instanceof LocalClientSession local && local.isDetached()) {
            SessionManager.getInstance().terminateDetached(local);
        }
    }

    public static void later(Duration delay, Runnable task) {
        TaskEngine.getInstance().schedule(new TimerTask() {
            @Override
            public void run() {
                try {
                    task.run();
                } catch (RuntimeException e) {
                    Log.warn("A session's end failed", e);
                }
            }
        }, delay);
    }
}
