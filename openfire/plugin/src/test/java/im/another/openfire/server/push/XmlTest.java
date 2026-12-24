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
