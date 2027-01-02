/*
 * Copyright (C) 2026 Another Foundation MTÜ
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
package im.another.openfire.privilege;

import org.dom4j.Element;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.xmpp.packet.IQ;

import java.util.Set;

import static im.another.openfire.privilege.Fakes.xml;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

class GrantTest {

    private static final String PUBSUB = "http://jabber.org/protocol/pubsub";

    @Test
    void nothingIsNoGrant() {
        assertTrue(Grant.parse(null).isNone());
        assertTrue(Grant.parse("").isNone());
        assertTrue(Grant.parse(" ; \n ;").isNone());
    }

    @Test
    void everyEntryIsRead() {
        final Grant g = Grant.parse("roster both; message outgoing\npresence roster;iq get urn:xmpp:blocking; iq both " + PUBSUB + " node a b");
        assertEquals(Grant.Access.BOTH, g.roster());
        assertTrue(g.push());
        assertTrue(g.message());
        assertEquals(Grant.Presence.ROSTER, g.presence());
        assertEquals(new Grant.Iq(Grant.Access.GET, Set.of()), g.iq().get("urn:xmpp:blocking"));
        assertEquals(new Grant.Iq(Grant.Access.BOTH, Set.of("a", "b")), g.iq().get(PUBSUB));
    }

    @Test
    void pushesComeWithReadingAlone() {
        assertTrue(Grant.parse("roster get").push());
        assertFalse(Grant.parse("roster set").push());
        assertFalse(Grant.parse("roster both nopush").push());
    }

    @ParameterizedTest
    @ValueSource(strings = {"roster", "roster all", "roster both push", "roster both nopush x", "roster get; roster set", "Roster get",
        "message", "message incoming", "message outgoing x", "message outgoing; message outgoing", "presence", "presence all",
        "presence roster", "presence roster; roster set", "iq", "iq both", "iq all urn:xmpp:blocking", "iq both *", "iq both any",
        "iq both urn:xmpp:blocking node x", "iq both " + PUBSUB + " node", "iq both " + PUBSUB + " urn:x:y",
        "iq both " + PUBSUB + " node *", "iq both " + PUBSUB + " node :*", "iq both " + PUBSUB + " node urn:x*", "iq both " + PUBSUB + " node urn:*:y",
        "iq get urn:x:y; iq set urn:x:y", "iq both jabber:iq:roster", "iq both urn:xmpp:privilege:2", "admin", "*",
        "message outgoing, roster get", "roster=both"})
    void aWordNotUnderstoodRefusesTheWholeGrant(final String text) {
        assertThrows(IllegalArgumentException.class, () -> Grant.parse(text));
        assertThrows(IllegalArgumentException.class, () -> Grant.parse("iq get vcard-temp; " + text));
    }

    @Test
    void aLongTextIsRefused() {
        assertThrows(IllegalArgumentException.class, () -> Grant.parse("roster get" + " ".repeat(9000)));
    }

    private static boolean permits(final String grant, final IQ.Type type, final String payload, final boolean own) {
        return Grant.parse(grant).permits(type, xml(payload), own);
    }

    @Test
    void aNamespaceIsGrantedByType() {
        final String block = "<block xmlns='urn:xmpp:blocking'/>";
        assertTrue(permits("iq both urn:xmpp:blocking", IQ.Type.get, block, true));
        assertTrue(permits("iq both urn:xmpp:blocking", IQ.Type.set, block, true));
        assertTrue(permits("iq set urn:xmpp:blocking", IQ.Type.set, block, false));
        assertFalse(permits("iq set urn:xmpp:blocking", IQ.Type.get, block, true));
        assertFalse(permits("iq get urn:xmpp:blocking", IQ.Type.set, block, true));
        assertFalse(permits("iq both urn:xmpp:blocking", IQ.Type.get, "<vCard xmlns='vcard-temp'/>", true));
        assertFalse(permits("roster both; message outgoing", IQ.Type.get, block, true));
        assertFalse(permits("iq both urn:xmpp:blocking", IQ.Type.get, "<block/>", true));
    }

    @Test
    void nodesLimitPubsubToThoseOfTheUsersOwn() {
        final String grant = "iq both " + PUBSUB + " node urn:xmpp:bookmarks:1";
        final String open = "<pubsub xmlns='" + PUBSUB + "'>";
        final String[] good = {"<items node='urn:xmpp:bookmarks:1'/>", "<publish node='urn:xmpp:bookmarks:1'><item id='r'/></publish><publish-options><x xmlns='jabber:x:data' type='submit'>"
            + "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field><field var='pubsub#access_model'><value>whitelist</value></field></x></publish-options>",
            "<retract node='urn:xmpp:bookmarks:1' notify='true'><item id='r'/></retract>"};
        final String[] bad = {"", "<publish-options/>", "<items/>", "<items node='urn:xmpp:omemo:2:devices'/>", "<publish node='urn:xmpp:avatar:data'/>",
            "<subscribe node='urn:xmpp:bookmarks:1' jid='a@b'/>", "<create node='urn:xmpp:bookmarks:1'/>",
            "<items node='urn:xmpp:bookmarks:1'/><publish node='urn:xmpp:avatar:data'/>"};
        for (final String s : good) {
            assertTrue(permits(grant, IQ.Type.set, open + s + "</pubsub>", true), s);
            assertFalse(permits(grant, IQ.Type.set, open + s + "</pubsub>", false), s);
        }
        for (final String s : bad) {
            assertFalse(permits(grant, IQ.Type.set, open + s + "</pubsub>", true), s);
        }
        assertFalse(permits(grant, IQ.Type.set, "<pubsub xmlns='" + PUBSUB + "#owner'><delete node='urn:xmpp:bookmarks:1'/></pubsub>", true));
        assertTrue(permits("iq both " + PUBSUB, IQ.Type.get, open + "<items node='x'/></pubsub>", false));
    }

    @Test
    void theBookmarksAPublishMayCreateArePrivate() {
        final String grant = "iq both " + PUBSUB + " node urn:xmpp:bookmarks:1 urn:x:keys";
        final String open = "<pubsub xmlns='" + PUBSUB + "'><publish node='%s'><item id='r'/></publish>%s</pubsub>";
        final String type = "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>";
        final String form = "<publish-options><x xmlns='jabber:x:data' type='submit'>" + type + "%s</x></publish-options>";
        final String access = "<field var='pubsub#access_model'>%s</field>";
        final String whitelist = access.formatted("<value>whitelist</value>");
        assertTrue(permits(grant, IQ.Type.set, open.formatted("urn:xmpp:bookmarks:1", form.formatted(whitelist)), true));
        final String[] bad = {"", form.formatted(""), "<publish-options/>", form.formatted(access.formatted("<value>open</value>")), form.formatted(access.formatted("<value>presence</value>")),
            form.formatted(access.formatted("")), form.formatted(access.formatted("<value>whitelist</value><value>open</value>")),
            form.formatted(whitelist + access.formatted("<value>open</value>")), form.formatted(whitelist) + form.formatted(access.formatted("<value>open</value>")),
            form.formatted(whitelist + "<field var='pubsub#publish_model'><value>open</value></field>")};
        // the right field where Openfire does not read it
        final String good = form.formatted(whitelist);
        final String other = form.formatted("<field var='pubsub#max_items'><value>max</value></field>");
        final String field = whitelist.replace("<field ", "<field xmlns='jabber:x:data' ");
        final String decoy = "<y xmlns='urn:y'>" + field + "</y>";
        final String[] decoys = {other.replace("</x>", decoy + "</x>"), other.replace("</publish-options>", decoy + "</publish-options>"),
            "<publish-options>" + decoy + "</publish-options>", good + "<publish-options/>", "<publish-options/>" + good,
            good.replace("</publish-options>", "<x xmlns='jabber:x:data' type='submit'/></publish-options>"),
            other.replace("</x>", field.replace("jabber:x:data", "urn:y") + "</x>"), good.replace("submit", "form"),
            good.replace("jabber:x:data", "urn:y"), good.replace("publish-options</value>", "node_config</value>"), good.replace(type, "")};
        for (final String options : decoys) {
            assertFalse(permits(grant, IQ.Type.set, open.formatted("urn:xmpp:bookmarks:1", options), true), options);
        }
        for (final String options : new String[] {"", other}) {
            assertFalse(permits(grant, IQ.Type.set, open.formatted("urn:xmpp:bookmarks:1", options)
                .replace("<item id='r'/>", "<item id='r'>" + field + "</item>"), true), options);
        }
        assertTrue(permits(grant, IQ.Type.set, open.formatted("urn:xmpp:bookmarks:1",
            form.formatted(whitelist + "<field var='pubsub#publish_model'><value>publishers</value></field>")), true));
        for (final String options : bad) {
            assertFalse(permits(grant, IQ.Type.set, open.formatted("urn:xmpp:bookmarks:1", options), true), options);
        }
        assertTrue(permits(grant, IQ.Type.set, open.formatted("urn:x:keys", bad[3]), true));
        assertTrue(permits("iq both " + PUBSUB, IQ.Type.set, open.formatted("urn:xmpp:bookmarks:1", bad[3]), true));
        assertFalse(permits(grant, IQ.Type.set, "<pubsub xmlns='" + PUBSUB + "'><publish xmlns='" + PUBSUB + "#owner' node='urn:x:keys'/></pubsub>", true));
    }

    /** What tackygram needs of a bookmarks node another app made, which keeps too few: its options read, and raised. */
    @Test
    void ofPubsubOwnerANodesOptionsAreReadAndRaisedAlone() {
        final String grant = "iq both " + PUBSUB + " node urn:xmpp:bookmarks:1; iq both " + PUBSUB + "#owner node urn:xmpp:bookmarks:1";
        final String open = "<pubsub xmlns='" + PUBSUB + "#owner'>%s</pubsub>";
        final String type = "<field var='FORM_TYPE' type='hidden'><value>" + PUBSUB + "#node_config</value></field>";
        final String set = "<configure node='urn:xmpp:bookmarks:1'><x xmlns='jabber:x:data' type='submit'>" + type + "%s</x></configure>";
        final String max = "<field var='pubsub#max_items'><value>max</value></field>";
        final String persist = "<field var='pubsub#persist_items'><value>true</value></field>";
        assertTrue(permits(grant, IQ.Type.get, open.formatted("<configure node='urn:xmpp:bookmarks:1'/>"), true));
        assertFalse(permits(grant, IQ.Type.get, open.formatted("<configure node='urn:xmpp:bookmarks:1'/>"), false));
        for (final String fields : new String[] {max, persist, max + persist, persist.replace("true", "1")}) {
            assertTrue(permits(grant, IQ.Type.set, open.formatted(set.formatted(fields)), true), fields);
            assertFalse(permits(grant, IQ.Type.set, open.formatted(set.formatted(fields)), false), fields);
            assertFalse(permits(grant, IQ.Type.set, open.formatted(set.formatted(fields).replace("bookmarks:1", "omemo:2:devices")), true), fields);
        }
        final String[] bad = {set.formatted(""), set.formatted(max.replace(">max<", ">10<")), set.formatted(persist.replace("true", "false")),
            set.formatted(max + "<field var='pubsub#access_model'><value>open</value></field>"), set.formatted(max + max),
            set.formatted(max.replace("<value>max</value>", "<value>max</value><value>5</value>")), set.formatted(max).replace(type, ""),
            set.formatted(max).replace("node_config", "publish-options"), set.formatted(max).replace("submit", "form"),
            set.formatted(max).replace("jabber:x:data", "urn:y"), set.formatted(max + "<y xmlns='urn:y'/>"),
            set.formatted(max.replace("<field ", "<field xmlns='urn:y' ") + persist), set.formatted(max) + set.formatted(persist),
            "<configure node='urn:xmpp:bookmarks:1'/>", "<configure/>", "<delete node='urn:xmpp:bookmarks:1'/>", "<purge node='urn:xmpp:bookmarks:1'/>",
            "<subscriptions node='urn:xmpp:bookmarks:1'/>", "<affiliations node='urn:xmpp:bookmarks:1'/>", "<default/>", "",
            set.formatted(max).replace("<configure ", "<configure xmlns='" + PUBSUB + "' ")};
        for (final String s : bad) {
            assertFalse(permits(grant, IQ.Type.set, open.formatted(s), true), s);
        }
        assertFalse(permits(grant, IQ.Type.get, open.formatted("<configure node='urn:xmpp:bookmarks:1'>" + type + "</configure>"), true));
        assertFalse(permits("iq get " + PUBSUB + "#owner node urn:xmpp:bookmarks:1", IQ.Type.set, open.formatted(set.formatted(max)), true));
        assertFalse(permits("iq both " + PUBSUB + " node urn:xmpp:bookmarks:1", IQ.Type.get, open.formatted("<configure node='urn:xmpp:bookmarks:1'/>"), true));
        assertTrue(permits("iq both " + PUBSUB + "#owner", IQ.Type.set, open.formatted("<delete node='x'/>"), false));
        assertThrows(IllegalArgumentException.class, () -> Grant.parse("iq both " + PUBSUB + "#event node urn:xmpp:bookmarks:1"));
        final Element p = xml("<privilege xmlns='urn:xmpp:privilege:2'/>");
        Grant.parse(grant).describe(p);
        assertEquals("[" + PUBSUB + " both, " + PUBSUB + "#owner both]", p.elements().get(2).elements().stream()
            .map(e -> e.attributeValue("ns") + " " + e.attributeValue("type")).toList().toString());
        assertFalse(Grant.parse(grant).notifications());
    }

    /** What deltagram needs: the bookmarks, the list of OpenPGP keys, and the keys' own nodes, which are named by fingerprint. */
    @Test
    void aNodeMayBeNamedByTheBeginningOfItsName() {
        final String grant = "iq both " + PUBSUB + " node urn:xmpp:bookmarks:1 urn:xmpp:openpgp:0:public-keys urn:xmpp:openpgp:0:public-keys:*";
        final String[] good = {"urn:xmpp:bookmarks:1", "urn:xmpp:openpgp:0:public-keys", "urn:xmpp:openpgp:0:public-keys:0123456789ABCDEF0123456789ABCDEF01234567"};
        final String[] bad = {"urn:xmpp:openpgp:0:public-keys:", "urn:xmpp:openpgp:0:public-keys2", "urn:xmpp:openpgp:0:public-keysX:0123",
            "urn:xmpp:openpgp:0:secret-key", "urn:xmpp:openpgp:0", "xurn:xmpp:openpgp:0:public-keys:0123", "URN:XMPP:OPENPGP:0:PUBLIC-KEYS:0123",
            "urn:xmpp:bookmarks:1:x", "urn:xmpp:omemo:2:devices", "eu.siacs.conversations.axolotl.devicelist"};
        for (final String node : good) {
            assertTrue(permits(grant, IQ.Type.set, "<pubsub xmlns='" + PUBSUB + "'><retract node='" + node + "'><item/></retract></pubsub>", true), node);
        }
        for (final String node : bad) {
            assertFalse(permits(grant, IQ.Type.set, "<pubsub xmlns='" + PUBSUB + "'><retract node='" + node + "'><item/></retract></pubsub>", true), node);
        }
        assertFalse(permits("iq both " + PUBSUB + " node urn:x:*", IQ.Type.get, "<pubsub xmlns='" + PUBSUB + "'><items node='urn:x'/></pubsub>", true));
    }

    @Test
    void theAdvertisementSaysWhatThereIs() {
        final Element p = xml("<privilege xmlns='urn:xmpp:privilege:2'/>");
        Grant.parse("roster both nopush; iq set urn:xmpp:blocking").describe(p);
        assertEquals("[roster both false, message none null, iq null null, presence none null]", p.elements().stream()
            .map(e -> e.attributeValue("access") + " " + e.attributeValue("type") + " " + e.attributeValue("push")).toList().toString());
        final Element ns = p.elements().get(2).elements().get(0);
        assertEquals("urn:xmpp:blocking set", ns.attributeValue("ns") + " " + ns.attributeValue("type"));
        assertEquals("urn:xmpp:privilege:2", ns.getNamespaceURI());
    }
}
