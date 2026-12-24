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

import im.another.openfire.server.common.Settings;
import im.another.openfire.server.common.Sql;

import java.sql.SQLException;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/** The user agents an account signed in with, a row each for plugin.anotherim.access.keep-days (30), and its FAST tokens. */
class ClientStore {
    /** User agents remembered per account, the last seen kept: a client names its own id. */
    static final int MAX_AGENTS = 50;

    static void define() throws SQLException {
        Sql.define("""
            CREATE TABLE IF NOT EXISTS anotherim_clients (
              username varchar(64) NOT NULL REFERENCES ofUser (username) ON DELETE CASCADE,
              agent text NOT NULL,
              software text,
              device text,
              resource text,
              password boolean NOT NULL,
              first_seen bigint NOT NULL,
              last_seen bigint NOT NULL,
              PRIMARY KEY (username, agent))""");
    }

    static long now() {
        return System.currentTimeMillis() / 1000;
    }

    static long oldest() {
        return now() - 86400L * Settings.number("access.keep-days", 30);
    }

    void signedIn(String username, Clients.Agent agent, String resource, long now) throws SQLException {
        Sql.update("INSERT INTO anotherim_clients (username, agent, software, device, resource, password, first_seen,"
                + " last_seen) SELECT username, ?, ?, ?, ?, ?, ?, ? FROM ofUser WHERE username = ?"
                + " ON CONFLICT (username, agent) DO UPDATE SET software = COALESCE(EXCLUDED.software, anotherim_clients.software),"
                + " device = COALESCE(EXCLUDED.device, anotherim_clients.device), resource = EXCLUDED.resource,"
                + " password = anotherim_clients.password OR EXCLUDED.password, last_seen = EXCLUDED.last_seen",
            agent.agent(), agent.software(), agent.device(), resource, agent.password(), now, now, username);
        Sql.update("DELETE FROM anotherim_clients WHERE username = ? AND (last_seen < ? OR agent NOT IN"
                + " (SELECT agent FROM anotherim_clients WHERE username = ? ORDER BY last_seen DESC LIMIT " + MAX_AGENTS + "))",
            username, oldest(), username);
    }

    void seen(String username, String agent, long now) throws SQLException {
        Sql.update("UPDATE anotherim_clients SET last_seen = ? WHERE username = ? AND agent = ?", now, username, agent);
    }

    void forget(String username, String agent) throws SQLException {
        Sql.update("DELETE FROM anotherim_clients WHERE username = ? AND agent = ?", username, agent);
    }

    List<Clients.Remembered> of(String username) throws SQLException {
        return Sql.query("SELECT agent, software, device, resource, password, first_seen, last_seen FROM anotherim_clients"
                + " WHERE username = ? AND last_seen >= ? ORDER BY last_seen DESC",
            rs -> new Clients.Remembered(rs.getString(1), rs.getString(2), rs.getString(3), rs.getString(4), rs.getBoolean(5),
                rs.getLong(6), rs.getLong(7)), username, oldest());
    }

    /** The user agents that hold a FAST token that still works: Openfire's current ones and those issued, not yet used. */
    Set<String> tokens(String username) throws SQLException {
        return new HashSet<>(Sql.query("SELECT DISTINCT clientID FROM ofFastToken WHERE username = ? AND expiry > ?"
            + " AND tokenSlot IN ('C', 'N')", rs -> rs.getString(1), username, String.format("%015d", System.currentTimeMillis())));
    }

    /**
     * Every token of a user agent. Not FastTokenManager.invalidateToken, which leaves a token issued and not yet used
     * (tokenSlot N) as it is: that one would still log in.
     */
    void deleteTokens(String username, String agent) throws SQLException {
        Sql.update("DELETE FROM ofFastToken WHERE username = ? AND clientID = ?", username, agent);
    }
}
