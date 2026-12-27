/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.IQHandlerInfo;
import org.jivesoftware.openfire.handler.IQHandler;
import org.xmpp.packet.IQ;
import org.xmpp.packet.PacketError;

/** The answers to the rooms' challenges (XEP-0158), of one service. */
final class AnswerHandler extends IQHandler {
    static final String NAMESPACE = "urn:xmpp:captcha";
    private static final IQHandlerInfo INFO = new IQHandlerInfo("captcha", NAMESPACE);

    private final Challenges challenges;
    private final Rooms rooms;

    AnswerHandler(Challenges challenges, Rooms rooms) {
        super("XEP-0158: CAPTCHA Forms");
        this.challenges = challenges;
        this.rooms = rooms;
    }

    @Override
    public IQHandlerInfo getInfo() {
        return INFO;
    }

    @Override
    public IQ handleIQ(IQ iq) {
        if (iq.isResponse()) {
            return null;
        }
        if (iq.getType() == IQ.Type.get) {
            return error(iq, PacketError.Condition.not_allowed, "Value 'get' of 'type' attribute is not allowed");
        }
        Element form = iq.getChildElement().element(QName.get("x", "jabber:x:data"));
        String id = value(form, "challenge");
        String solution = Form.answer(name -> value(form, name));
        if (iq.getTo().getNode() == null || id == null || solution == null) {
            return error(iq, PacketError.Condition.bad_request, "Incorrect CAPTCHA submit");
        }
        // the answer before the join it lets go on
        challenges.answer(id, Door.holder(iq.getTo(), iq.getFrom()), solution, Hashcash.now(), result ->
            rooms.route(result == Challenges.Result.SOLVED ? IQ.createResultIQ(iq)
                : error(iq, PacketError.Condition.not_allowed, Door.FAILED)));
        return null;
    }

    private static IQ error(IQ iq, PacketError.Condition condition, String text) {
        IQ reply = IQ.createResultIQ(iq);
        reply.setError(new PacketError(condition, condition.getDefaultType(), text, "en"));
        return reply;
    }

    private static String value(Element form, String name) {
        if (form != null) {
            for (Element field : form.elements("field")) {
                if (name.equals(field.attributeValue("var"))) {
                    return field.elementText("value");
                }
            }
        }
        return null;
    }
}
