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
package im.another.openfire.server.access;

import im.another.openfire.server.DatabaseTest;
import im.another.openfire.server.common.Sql;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;

import java.util.List;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;

@EnabledIfEnvironmentVariable(named = DatabaseTest.URL, matches = "jdbc:postgresql:.*")
class ClientStoreDatabaseTest extends DatabaseTest {
    private final ClientStore store = new ClientStore();

    @BeforeEach
    void define() throws Exception {
        ClientStore.define();
        ClientStore.define();
        account("ann");
    }

    private static Clients.Agent agent(String id, String software, boolean password) {
        return new Clients.Agent(id, software, null, password);
    }

    @Test
    void whatIsRememberedOfAUserAgent() throws Exception {
        long now = ClientStore.now();
        store.signedIn("ann", agent("a", "app", true), "r1", now - 10);
        store.signedIn("ann", agent("a", null, false), "r2", now);
        assertEquals(List.of(new Clients.Remembered("a", "app", null, "r2", true, now - 10, now)), store.of("ann"));
        store.seen("ann", "a", now + 5);
        assertEquals(now + 5, store.of("ann").get(0).last());
        store.signedIn("nobody", agent("a", null, true), "r", now); // removed meanwhile: no row, no error
        assertEquals(List.of(), store.of("nobody"));
        store.forget("ann", "a");
        assertEquals(List.of(), store.of("ann"));
        store.signedIn("ann", agent("a", null, true), "r", now);
        remove("ann");
        assertEquals(0, count("SELECT count(*) FROM anotherim_clients"));
    }

    @Test
    void aClientThatNamesNewIdsFillsNoTable() throws Exception {
        long now = ClientStore.now();
        for (int i = 0; i < ClientStore.MAX_AGENTS + 20; i++) {
            store.signedIn("ann", agent("a" + i, null, true), "r", now + i);
        }
        List<Clients.Remembered> kept = store.of("ann");
        assertEquals(ClientStore.MAX_AGENTS, kept.size());
        assertEquals("a" + (ClientStore.MAX_AGENTS + 19), kept.get(0).agent());
        store.signedIn("ann", agent("old", null, true), "r", now - 31 * 86400);
        assertTrue(store.of("ann").stream().noneMatch(r -> r.agent().equals("old")));
    }

    /** A token issued and never used is in the slot N, which FastTokenManager.invalidateToken leaves alone. */
    @Test
    void aRevokedAgentHoldsNoTokenOfAnySlot() throws Exception {
        long later = System.currentTimeMillis() + 60_000;
        for (String[] t : new String[][]{{"a", "N"}, {"a", "C"}, {"b", "C"}, {"c", "R"}}) {
            Sql.update("INSERT INTO ofFastToken (username, mechanism, clientID, tokenSlot, replayCounter, encryptedToken, expiry)"
                + " VALUES ('ann', 'HT-SHA-256-NONE', ?, ?, 0, 'x', ?)", t[0], t[1], String.format("%015d", later));
        }
        Sql.update("INSERT INTO ofFastToken (username, mechanism, clientID, tokenSlot, replayCounter, encryptedToken, expiry)"
            + " VALUES ('ann', 'HT-SHA-256-NONE', 'late', 'C', 0, 'x', '000000000000001')");
        assertEquals(Set.of("a", "b"), store.tokens("ann"));
        store.deleteTokens("ann", "a");
        assertEquals(Set.of("b"), store.tokens("ann"));
        assertEquals(0, count("SELECT count(*) FROM ofFastToken WHERE clientID = 'a'"));
    }
}
