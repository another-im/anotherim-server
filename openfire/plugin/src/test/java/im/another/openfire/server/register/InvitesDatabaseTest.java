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
package im.another.openfire.server.register;

import im.another.openfire.server.DatabaseTest;
import im.another.openfire.server.common.Sql;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;

import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;

@EnabledIfEnvironmentVariable(named = DatabaseTest.URL, matches = "jdbc:postgresql:.*")
class InvitesDatabaseTest extends DatabaseTest {
    private final Invites invites = new Invites() {
        @Override
        boolean isAdmin(String username) {
            return Set.of("admin").contains(username);
        }
    };

    @BeforeEach
    void define() throws Exception {
        Invites.define();
        Invites.define();
    }

    @Test
    void aTokenIsUsedOnceAndKeptAsAHashOnly() throws Exception {
        String token = invites.create(Invites.Kind.ACCOUNT, "ann", null);
        assertEquals(48, token.length());
        assertEquals(0, count("SELECT count(*) FROM anotherim_invites WHERE token_hash = '" + token + "'"));
        assertNull(invites.forAccount("x" + token));
        assertNull(invites.forAccount(null));
        assertNull(invites.forAccount("x".repeat(5000)));
        Invites.Invite invite = invites.forAccount(token);
        assertEquals("ann", invite.inviter());
        assertTrue(invites.redeem(invite, "bob"));
        assertFalse(invites.redeem(invite, "carol"));
        assertNull(invites.forAccount(token));
        invites.unredeem(invite, "carol");
        assertNull(invites.forAccount(token), "given back by its user alone");
        invites.unredeem(invite, "bob");
        assertNotNull(invites.forAccount(token));
    }

    @Test
    void anExpiredTokenIsNoneAndGoes() throws Exception {
        String token = invites.create(Invites.Kind.ACCOUNT, "ann", null);
        Invites.Invite invite = invites.forAccount(token);
        Sql.update("UPDATE anotherim_invites SET expires_at = ?", Invites.now() - 1);
        assertNull(invites.forAccount(token));
        assertFalse(invites.redeem(invite, "bob"));
        invites.create(Invites.Kind.ACCOUNT, "ann", null);
        assertEquals(1, count("SELECT count(*) FROM anotherim_invites"));
    }

    @Test
    void anAccountsInvitationsMakeTenAccountsAnAdministratorsAnyNumber() throws Exception {
        for (int i = 0; i < 10; i++) {
            invites.create(Invites.Kind.ACCOUNT, "ann", null);
        }
        assertThrows(Invites.RefusedException.class, () -> invites.create(Invites.Kind.ACCOUNT, "ann", null));
        for (int i = 0; i < 12; i++) {
            assertTrue(invites.redeem(invites.forAccount(invites.create(Invites.Kind.ACCOUNT, "admin", null)), "a" + i));
        }
        // contact invitations count when they make an account
        for (int i = 0; i < 10; i++) {
            assertTrue(invites.redeem(invites.forAccount(invites.create(Invites.Kind.CONTACT, "bob", null)), "b" + i));
        }
        String eleventh = invites.create(Invites.Kind.CONTACT, "bob", null);
        assertNull(invites.forAccount(eleventh));
        assertTrue(invites.redeemContact(eleventh, "bob", "eve@example.org"), "still a contact's");
        assertThrows(Invites.RefusedException.class, () -> invites.create(Invites.Kind.ACCOUNT, "bob", null));
        for (int i = 0; i < Invites.MAX_LIVE; i++) {
            invites.create(Invites.Kind.CONTACT, "carol", null);
        }
        assertThrows(Invites.RefusedException.class, () -> invites.create(Invites.Kind.CONTACT, "carol", null));
    }

    @Test
    void anInvitedAccountsTokenDoesNotStandForTheProof() throws Exception {
        Invites.Invite first = invites.forAccount(invites.create(Invites.Kind.ACCOUNT, "ann", null));
        assertTrue(invites.standsForProof(first));
        assertTrue(invites.redeem(first, "bob"));
        assertFalse(invites.standsForProof(invites.forAccount(invites.create(Invites.Kind.ACCOUNT, "bob", null))));
        // still so when his inviter is gone
        invites.forget("ann");
        assertFalse(invites.standsForProof(invites.forAccount(invites.create(Invites.Kind.CONTACT, "bob", null))));
    }

    @Test
    void aNamedInvitationKeepsItsName() throws Exception {
        Invites.Invite invite = invites.forAccount(invites.create(Invites.Kind.ACCOUNT_AND_CONTACT, "admin", "carol"));
        assertEquals("carol", invite.accountName());
        assertTrue(invites.reserved("carol", null));
        assertFalse(invites.reserved("carol", invite.hash()));
        assertThrows(Invites.RefusedException.class, () -> invites.create(Invites.Kind.ACCOUNT, "admin", "carol"));
        assertTrue(invites.redeem(invite, "carol"));
        assertFalse(invites.reserved("carol", null));
    }

    @Test
    void aContactsTokenIsItsOwnersAndForContactInvitationsOnly() throws Exception {
        String token = invites.create(Invites.Kind.CONTACT, "ann", null);
        assertFalse(invites.redeemContact(token, "bob", "eve@example.org"));
        assertTrue(invites.redeemContact(token, "ann", "eve@example.org"));
        assertFalse(invites.redeemContact(token, "ann", "eve@example.org"));
        assertFalse(invites.redeemContact(invites.create(Invites.Kind.ACCOUNT, "ann", null), "ann", "eve@example.org"));
        invites.create(Invites.Kind.CONTACT, "ann", null);
        invites.forget("ann");
        assertEquals(1, count("SELECT count(*) FROM anotherim_invites"), "the used one stays");
    }

    @Test
    void withUsersInvitationsOffTheirContactInvitationsMakeNoAccount() throws Exception {
        String token = invites.create(Invites.Kind.CONTACT, "ann", null);
        assertNotNull(invites.forAccount(token));
        props.set("plugin.anotherim.invites.users", false);
        assertNull(invites.forAccount(token));
        assertTrue(invites.redeemContact(token, "ann", "eve@example.org"));
    }
}
