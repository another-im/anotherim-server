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

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class GrantsTest {

    private static final String GW = Fakes.GATEWAY;

    @Test
    void aComponentIsToldItsGrantAtEveryConnection() {
        final Fakes s = new Fakes("message outgoing");
        s.grants.connected(GW);
        s.grants.connected(GW);
        assertEquals(2, s.gateway.sent.size());
        final Element m = s.gateway.last();
        assertEquals("example.org", m.attributeValue("from"));
        assertEquals(GW, m.attributeValue("to"));
        assertEquals("outgoing", m.element("privilege").elements("perm").get(1).attributeValue("type"));
        assertTrue(s.gateway.sent.get(0) instanceof Grants.Advertisement);
    }

    @Test
    void aComponentWithoutAGrantIsToldNothing() {
        final Fakes s = new Fakes("message outgoing");
        assertTrue(s.other.sent.isEmpty());
        assertTrue(s.grants.of(Fakes.OTHER).isNone());
        s.grants.changed(Fakes.OTHER);
        assertTrue(s.other.sent.isEmpty());
    }

    @Test
    void aChangeIsToldOnceAndARevocationToo() {
        final Fakes s = new Fakes("message outgoing");
        s.grants.changed(GW);
        assertTrue(s.gateway.sent.isEmpty());
        s.properties.put(Grants.PREFIX + GW, "roster get");
        s.grants.changed(GW);
        assertEquals(1, s.gateway.sent.size());
        assertFalse(s.grants.of(GW).message());
        s.properties.clear();
        s.grants.changed(GW);
        assertEquals(2, s.gateway.sent.size());
        assertTrue(s.grants.of(GW).isNone());
        assertTrue(s.gateway.last().element("privilege").elements().stream().allMatch(e -> "none".equals(e.attributeValue("type"))));
    }

    @Test
    void aMistakeTakesTheWholeGrantAway() {
        final Fakes s = new Fakes("message outgoing");
        s.properties.put(Grants.PREFIX + GW, "message outgoing; rooster get");
        s.grants.changed(GW);
        assertTrue(s.grants.of(GW).isNone());
        assertEquals(1, s.gateway.sent.size());
    }

    @Test
    void aSecretOthersHaveIsNoProofOfTheName() {
        final Fakes s = new Fakes(null);
        s.sharedSecrets.add(GW);
        s.properties.put(Grants.PREFIX + GW, "message outgoing");
        s.grants.connected(GW);
        assertTrue(s.grants.of(GW).isNone());
        assertTrue(s.gateway.sent.isEmpty());
    }

    @Test
    void aGrantGoesWithTheConnection() {
        final Fakes s = new Fakes("message outgoing");
        s.grants.disconnected(GW);
        assertTrue(s.grants.of(GW).isNone());
        s.lines.clear();
        s.grants.changed(GW);
        assertTrue(s.grants.active().isEmpty());
        assertTrue(s.gateway.sent.isEmpty());
    }

    @Test
    void onlyAComponentsNameUnderThisServerIsOne() {
        final Fakes s = new Fakes(null);
        for (final String name : new String[] {"example.org", "gw.far.example", "GW.example.org", "", "a b.example.org", "ann@gw.example.org"}) {
            s.properties.put(Grants.PREFIX + name, "message outgoing");
            assertTrue(s.grants.read(name).isNone(), name);
        }
    }

    @Test
    void theEndTakesEverythingBack() {
        final Fakes s = new Fakes("message outgoing");
        s.grants.clear();
        assertTrue(s.grants.active().isEmpty());
        assertEquals("none", s.gateway.last().element("privilege").elements("perm").get(1).attributeValue("type"));
        assertTrue(s.other.sent.isEmpty());
    }
}
