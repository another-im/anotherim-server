/*
 * Copyright (C) 2026 Paavel A.
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package im.another.openfire.server.push;

import org.dom4j.Element;
import org.dom4j.QName;

import java.util.List;

/** The namespaces read, and small questions to an element. */
final class Xml {
    static final String CLIENT = "jabber:client";
    static final String CARBONS = "urn:xmpp:carbons:2";
    static final String FORWARD = "urn:xmpp:forward:0";
    static final String JMI = "urn:xmpp:jingle-message:0";
    static final String RTP = "urn:xmpp:jingle:apps:rtp:1";
    static final String OMEMO_LEGACY = "eu.siacs.conversations.axolotl";
    static final String MARKERS = "urn:xmpp:chat-markers:0";
    static final String MDS = "urn:xmpp:mds:displayed:0";
    static final String BOOKMARKS = "urn:xmpp:bookmarks:1";
    static final String REFERENCE = "urn:xmpp:reference:0";
    static final String MENTIONS = "urn:xmpp:mentions:0";
    static final String MARKUP = "urn:xmpp:markup:0";
    static final String SFS = "urn:xmpp:sfs:0";
    static final String ATTACHING = "urn:xmpp:message-attaching:1";
    static final String FALLBACK = "urn:xmpp:fallback:0";
    static final String CORRECT = "urn:xmpp:message-correct:0";
    static final String FASTEN = "urn:xmpp:fasten:0";
    static final String REACTIONS = "urn:xmpp:reactions:0";
    static final String REPLY = "urn:xmpp:reply:0";
    static final String MMN = "urn:xmpp:mmn:0";
    static final String MUCSUB = "urn:xmpp:mucsub:nodes:";
    static final String STANZAS = "urn:ietf:params:xml:ns:xmpp-stanzas";
    static final String PUBSUB = "http://jabber.org/protocol/pubsub";
    static final String PUBSUB_EVENT = "http://jabber.org/protocol/pubsub#event";
    static final String MUC_USER = "http://jabber.org/protocol/muc#user";
    static final String NICK = "http://jabber.org/protocol/nick";
    static final String STANZA_ID = "urn:xmpp:sid:0";
    static final String OCCUPANT_ID = "urn:xmpp:occupant-id:0";
    static final String CHATSTATES = "http://jabber.org/protocol/chatstates";
    static final String DELAY = "urn:xmpp:delay";
    static final String XEP0334 = "urn:xmpp:hints";
    static final String PUSH = "urn:xmpp:push:0";
    static final List<String> RETRACT = List.of("urn:xmpp:message-retract:1", "urn:xmpp:message-retract:0");
    static final List<String> MODERATE = List.of("urn:xmpp:message-moderate:1", "urn:xmpp:message-moderate:0");
    /** The notification hints; their old names are read as long as ejabberd's mod_apush reads them. */
    static final String HINTS = "https://ns.another.im/hints/0";
    static final List<String> SILENT = List.of(HINTS, "https://ns.another.im/silent/0");
    static final List<String> NO_PUSH = List.of(HINTS, "https://ns.another.im/push-hint/0");
    static final List<String> SEALED_SIGNALS =
        List.of(HINTS + "#sealed-signals", "https://ns.another.im/push/sealed-signals/0");
    static final String APUSH_FEATURE = "https://ns.another.im/push/apush/0";

    private Xml() {
    }

    static Element child(Element e, String name, String ns) {
        return e == null ? null : e.element(QName.get(name, ns));
    }

    static boolean has(Element e, String name, String ns) {
        return child(e, name, ns) != null;
    }

    static boolean hasAny(Element e, String name, List<String> namespaces) {
        return namespaces.stream().anyMatch(ns -> has(e, name, ns));
    }

    /** A child of a stanza in the stanza's own namespace. */
    static Element own(Element stanza, String name) {
        return stanza.element(QName.get(name, stanza.getNamespace()));
    }

    /** The defined condition of a stanza's error (RFC 6120 section 8.3.2), or an empty string. */
    static String condition(Element error) {
        return error.elements().stream()
            .filter(e -> STANZAS.equals(e.getNamespaceURI()) && !"text".equals(e.getName()))
            .map(Element::getName).findFirst().orElse("");
    }

    static String attr(Element e, String name) {
        String v = e == null ? null : e.attributeValue(name);
        return v == null || v.isEmpty() ? null : v;
    }
}
