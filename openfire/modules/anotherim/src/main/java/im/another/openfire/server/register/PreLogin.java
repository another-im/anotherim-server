/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.register;

import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.Session;
import org.xmpp.packet.IQ;
import org.xmpp.packet.Packet;

/**
 * Before a login IQRouter lets through only requests of three namespaces, jabber:iq:register among them. An
 * invitation's preauth (XEP-0445), and a ping (XEP-0199) once the registration form is open, are renamed into it in
 * place, for RegisterHandler: the router holds the same element. A request for more than its answer is refused.
 */
class PreLogin implements PacketInterceptor {
    static final String PARS = "urn:xmpp:pars:0";
    static final String PING = "urn:xmpp:ping";

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed)
            throws PacketRejectedException {
        if (!incoming || processed || !(packet instanceof IQ iq) || !(session instanceof LocalClientSession local)
                || local.isAuthenticated()) {
            return;
        }
        Element child = iq.getChildElement();
        if (child == null) {
            return;
        }
        if (child.element("addresses") != null) {
            throw new PacketRejectedException("Not before the login");
        }
        String namespace = child.getNamespaceURI();
        boolean preauth = PARS.equals(namespace) && "preauth".equals(child.getName());
        boolean ping = PING.equals(namespace) && "ping".equals(child.getName())
            && local.getSessionData(RegisterHandler.FORM_OPEN) != null;
        if (preauth || ping) {
            child.setQName(QName.get(child.getName(), RegisterHandler.NAMESPACE));
        }
    }
}
