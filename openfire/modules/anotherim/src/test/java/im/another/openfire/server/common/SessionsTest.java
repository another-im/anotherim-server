/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;

class SessionsTest {
    @Test
    void resetIsRfc6120s() throws Exception {
        Element error = DocumentHelper.parseText(Sessions.reset("The password was changed").toXML()).getRootElement();
        assertEquals("http://etherx.jabber.org/streams", error.getNamespaceURI());
        assertEquals("error", error.getName());
        assertEquals("urn:ietf:params:xml:ns:xmpp-streams", error.elements().get(0).getNamespaceURI());
        assertEquals("reset", error.elements().get(0).getName());
        assertEquals("The password was changed", error.elementText("text"));
    }
}
