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
package im.another.openfire.server.tombstones;

import im.another.openfire.server.DatabaseTest;
import im.another.openfire.server.common.Sql;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;

import java.sql.SQLException;

import static org.junit.jupiter.api.Assertions.*;

@EnabledIfEnvironmentVariable(named = DatabaseTest.URL, matches = "jdbc:postgresql:.*")
class TombstonesDatabaseTest extends DatabaseTest {
    private static final String GUEST = "0b6f8a2e-6d0c-4f1e-9a55-2f6f2f0c7a11";

    @Test
    void aDeletedNameIsNeverMadeAgainUntilTheAdministratorFreesIt() throws Exception {
        Tombstones.define();
        Tombstones.define(); // at each start
        account("ann");
        account("bob");
        assertFalse(Tombstones.contains("ann"));
        remove("ann");
        assertTrue(Tombstones.contains("ann"));
        assertFalse(Tombstones.contains("bob"));
        SQLException e = assertThrows(SQLException.class, () -> account("ann"));
        assertEquals("23505", e.getSQLState());
        assertTrue(e.getMessage().contains(Tombstones.TEXT));
        assertTrue(count("SELECT deleted_at FROM anotherim_tombstones") > 1_700_000_000);
        Sql.update("DELETE FROM anotherim_tombstones WHERE username = 'ann'");
        account("ann");
        remove("ann");
        assertTrue(Tombstones.contains("ann"), "a new one");
    }

    @Test
    void noAccountOfAGuestsNameWhileTheDomainTakesGuests() throws Exception {
        Tombstones.define();
        account(GUEST);
        Sql.update("DELETE FROM ofUser");
        Sql.update("DELETE FROM anotherim_tombstones");
        Sql.update("INSERT INTO ofProperty (name, propValue) VALUES ('xmpp.auth.anonymous', 'true')");
        assertThrows(SQLException.class, () -> account(GUEST));
        account("guest-carol");
        account("123456789012345");
    }
}
