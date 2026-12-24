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

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.Statement;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The table, on HSQLDB with the plugin's own script. */
class RegistrationStoreTest {
    private static final String URL = "jdbc:hsqldb:mem:push";
    private Connection keeper;
    private RegistrationStore store;

    @BeforeEach
    void table() throws Exception {
        keeper = DriverManager.getConnection(URL, "sa", "");
        try (Statement s = keeper.createStatement()) {
            s.execute("CREATE TABLE ofVersion (name VARCHAR(50), version INTEGER)");
            String script = Files.readAllLines(Path.of("src/main/database/anotherim_hsqldb.sql")).stream()
                .filter(l -> !l.startsWith("--")).reduce("", (a, b) -> a + "\n" + b);
            for (String statement : script.split(";")) {
                if (!statement.isBlank()) {
                    s.execute(statement);
                }
            }
        }
        store = open();
    }

    @AfterEach
    void drop() throws Exception {
        try (Statement s = keeper.createStatement()) {
            s.execute("SHUTDOWN");
        }
    }

    private static RegistrationStore open() throws Exception {
        RegistrationStore s = new RegistrationStore(() -> DriverManager.getConnection(URL, "sa", ""));
        s.open();
        return s;
    }

    private static Registration reg(String user, String node, String resource, long at, String... fields) throws Exception {
        return Registration.of(user, "push.example.com", node, resource, fields.length == 0 ? null : Fakes.form(fields), at, at);
    }

    @Test
    void whatIsKeptIsThereAfterARestart() throws Exception {
        assertFalse(store.knows("ann"));
        assertTrue(store.put(reg("ann", "it's; DROP TABLE x --", "phöne", 5, "apushCalls=also", "apushMuted=x@münchen.de 7", "secret=<&>")));
        assertTrue(store.put(reg("ann", "", "conv", 6)));
        for (RegistrationStore s : List.of(store, open())) {
            assertTrue(s.knows("ann"));
            List<Registration> all = s.of("ann");
            assertEquals(2, all.size());
            Registration r = all.stream().filter(o -> o.apush).findFirst().orElseThrow();
            assertEquals("it's; DROP TABLE x --|phöne|also|5|x@xn--mnchen-3ya.de 7",
                r.node + "|" + r.resource + "|" + r.calls + "|" + r.created + "|" + r.muted.get(0).chat() + " " + r.muted.get(0).until());
            assertEquals("<&>", Registration.value(r.options, "secret"));
        }
    }

    @Test
    void oneNodeIsOneRegistration() throws Exception {
        store.put(reg("ann", "t", "phone", 5, "apushCalls=also"));
        store.put(reg("ann", "t", "phone", 6, "apushCalls=only"));
        store.put(reg("ann", "t", "new", 7, "apushCalls=only"));
        assertEquals(1, open().of("ann").size());
        assertEquals("new", open().of("ann").get(0).resource);
        // the same again is written once an hour
        store.put(reg("ann", "t", "new", 8, "apushCalls=only"));
        assertEquals(7, open().of("ann").get(0).updated);
        store.put(reg("ann", "t", "new", 3_600_007, "apushCalls=only"));
        assertEquals(3_600_007, open().of("ann").get(0).updated);
    }

    @Test
    void whatIsDeletedIsGoneAndTheAccountForgotten() throws Exception {
        Registration a = reg("ann", "a", "phone", 5);
        store.put(a);
        store.put(reg("ann", "b", "phone", 5));
        store.put(reg("bob", "a", "phone", 5));
        store.delete(a);
        assertEquals(1, store.of("ann").size());
        assertEquals(1, open().of("bob").size());
        store.delete(store.of("ann").get(0));
        assertFalse(store.knows("ann") || open().knows("ann"));
        store.deleteAll("bob");
        assertTrue(open().known().isEmpty());
    }

    @Test
    void theStaleOnesAreFoundSoManyAtATime() throws Exception {
        for (int i = 0; i < 5; i++) {
            store.put(reg("u" + i, "n", "r", i * 100L));
        }
        assertEquals(3, store.stale(300, 100).size());
        assertEquals(2, store.stale(300, 2).size());
    }
}
