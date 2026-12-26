/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;

/** What an App Server's error says. */
class XmlTest {
    private static Element error(String children) throws Exception {
        return Xml.own(DocumentHelper.parseText("<iq xmlns='jabber:client' type='error'><error type='cancel'>" + children
            + "</error></iq>").getRootElement(), "error");
    }

    @Test
    void anyConditionIsRead() throws Exception {
        for (String condition : new String[] {"policy-violation", "item-not-found", "not-heard-of"}) {
            assertEquals(condition, Xml.condition(error("<text xmlns='" + Xml.STANZAS + "'>why</text><" + condition + " xmlns='"
                + Xml.STANZAS + "'/>")), "The condition is the element that is no text, whatever its name.");
        }
    }

    @Test
    void anErrorWithoutAConditionHasNone() throws Exception {
        assertEquals("", Xml.condition(error("<gone xmlns='urn:example'/>")), "Only the stanza errors' namespace holds conditions.");
    }
}
