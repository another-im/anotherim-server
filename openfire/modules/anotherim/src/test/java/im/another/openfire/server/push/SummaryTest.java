/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.dom4j.Element;
import org.json.JSONObject;
import org.junit.jupiter.api.Test;

import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * What apushd reads of each kind in the clear. It takes a notification without an apush* field for a stock module's: a
 * message when there is a body, else a silent wake, one in ten seconds. So every kind that is something else says it.
 */
class SummaryTest {
    private static Map<String, String> fields(String kind, boolean sealed) throws Exception {
        Registration r = sealed ? Fakes.reg("secret=s", "apushCalls=also")
            : Registration.of("ann", "push.example.com", "tok", "phone", Fakes.form("secret=s", "apushCalls=also"), 1, 1);
        JSONObject summary = Summary.of(kind, "ann@example.com").put("chat", "bob@example.com");
        Map<String, String> fields = new HashMap<>();
        for (Element f : Summary.form(r, summary, new byte[32]).elements("field")) {
            fields.put(f.attributeValue("var"), f.elementText("value"));
        }
        assertEquals("urn:xmpp:push:summary", fields.remove("FORM_TYPE"));
        assertEquals(sealed, fields.remove("apushEncrypted") != null, kind);
        return fields;
    }

    @Test
    void whatIsNoMessageSaysItsKindWithAKeyAndWithout() throws Exception {
        for (boolean sealed : new boolean[] {true, false}) {
            for (String kind : Set.of("wake", "read", "callend")) {
                assertEquals(Map.of("apushKind", kind), fields(kind, sealed), kind + " " + sealed);
            }
        }
        assertEquals(Map.of("apushKind", "voip"), fields("call", true));
        // the body: an apushd that knows no kind shows it, where it would wake in silence
        assertEquals(Map.of("apushKind", "voip", "last-message-body", "New message"), fields("call", false));
    }

    @Test
    void aMessageIsKnownByItsCollapseTag() throws Exception {
        for (boolean sealed : new boolean[] {true, false}) {
            Map<String, String> fields = fields("message", sealed);
            assertEquals(Set.of("apushCollapse", "last-message-body"), fields.keySet());
            assertTrue(fields.get("apushCollapse").matches("[A-Za-z0-9_-]{1,64}"), "apushd takes no other");
        }
    }

    @Test
    void anotherClientsIsTheOfficialPluginsForm() {
        Element form = Summary.placeholder();
        assertEquals("form", form.attributeValue("type"));
        assertEquals(List.of("FORM_TYPE hidden urn:xmpp:push:summary", "message-count text-single 1",
                "last-message-sender text-single null", "last-message-body text-single New Message"),
            form.elements("field").stream().map(f -> f.attributeValue("var") + " " + f.attributeValue("type") + " " + f.elementText("value")).toList());
        assertEquals("jabber:x:data", form.getNamespaceURI());
    }

    @Test
    void aRequestToADeviceWithoutAKeyLooksLikeAStockMessage() throws Exception {
        assertEquals(Map.of("last-message-body", "New message"), fields("subscribe", false));
        assertEquals(Map.of("last-message-body", "New message"), fields("subscribe", true));
    }
}
