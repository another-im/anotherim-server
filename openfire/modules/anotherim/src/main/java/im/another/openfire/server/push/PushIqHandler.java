/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.dom4j.Element;
import org.jivesoftware.openfire.IQHandlerInfo;
import org.jivesoftware.openfire.disco.UserFeaturesProvider;
import org.jivesoftware.openfire.handler.IQHandler;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.user.UserManager;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.PacketError;

import java.util.Iterator;
import java.util.List;
import java.util.concurrent.atomic.AtomicInteger;

/** XEP-0357's enable and disable, of the user's own account alone, answered from its lane. */
final class PushIqHandler extends IQHandler implements UserFeaturesProvider {
    private static final int WAITING = 64;

    private final IQHandlerInfo info = new IQHandlerInfo("push", Xml.PUSH);
    private final OpenfireServer server;
    private final Lanes lanes;
    private final boolean plain;
    /** Requests not yet looked at: each may be as large as a stanza. */
    private final AtomicInteger waiting = new AtomicInteger();

    PushIqHandler(OpenfireServer server, Lanes lanes, boolean plain) {
        super("Push notifications (XEP-0357)");
        this.server = server;
        this.lanes = lanes;
        this.plain = plain;
    }

    @Override
    public IQHandlerInfo getInfo() {
        return info;
    }

    /** What the account's disco#info names: push, and that this server does what the apush fields ask for. */
    @Override
    public Iterator<String> getFeatures() {
        if (plain) {
            return List.of(Xml.PUSH).iterator();
        }
        return (Settings.current().sealedWindowMs() == 0 ? List.of(Xml.PUSH, Xml.APUSH_FEATURE)
            : List.of(Xml.PUSH, Xml.APUSH_FEATURE, Xml.SEALED_WAKE)).iterator();
    }

    /** Whether the stanza's address is the account that sent it: none, the server, or its own bare JID. */
    static boolean isOwn(JID from, JID to, String domain) {
        return to == null || to.getResource() == null && domain.equals(Jids.key(to.getDomain()))
            && (to.getNode() == null || Jids.key(to).equals(Jids.key(from)));
    }

    @Override
    public IQ handleIQ(IQ iq) {
        if (!iq.isRequest()) {
            return null;
        }
        JID from = iq.getFrom();
        if (from == null || !(sessionManager.getSession(from) instanceof LocalClientSession session)
            || session.isAnonymousUser() || !session.getAddress().equals(from) || from.getResource() == null
            || !isOwn(from, iq.getTo(), server.domain()) || !UserManager.getInstance().isRegisteredUser(from, false)) {
            return refused(iq, PacketError.Condition.forbidden, null);
        }
        if (waiting.get() >= WAITING) {
            return refused(iq, PacketError.Condition.resource_constraint, null);
        }
        IQ copy = iq.createCopy(); // Openfire's is not kept
        Element request = copy.getChildElement();
        String name = request.getName();
        String service = Xml.attr(request, "jid");
        if (iq.getType() != IQ.Type.set || service == null || !name.equals("enable") && !name.equals("disable")) {
            return refused(iq, PacketError.Condition.bad_request, null);
        }
        String user = from.getNode();
        waiting.incrementAndGet();
        boolean taken = lanes.submit(user, d -> {
            waiting.decrementAndGet();
            String why = null;
            if (name.equals("enable")) {
                why = d.enable(user, from.getResource(), service, request.attributeValue("node", ""),
                    Registration.form(request));
            } else {
                d.disable(user, service, request.attributeValue("node"));
            }
            session.process(why == null ? IQ.createResultIQ(copy) : refused(copy, why.equals(Decider.BUSY)
                ? PacketError.Condition.resource_constraint : PacketError.Condition.bad_request, why));
        });
        if (taken) {
            return null;
        }
        waiting.decrementAndGet();
        return refused(iq, PacketError.Condition.resource_constraint, null);
    }

    private static IQ refused(IQ iq, PacketError.Condition condition, String why) {
        IQ answer = IQ.createResultIQ(iq);
        answer.setError(why == null ? new PacketError(condition)
            : new PacketError(condition, condition.getDefaultType(), why));
        return answer;
    }
}
