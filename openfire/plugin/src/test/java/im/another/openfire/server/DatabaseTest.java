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
package im.another.openfire.server;

import im.another.openfire.server.common.Sql;
import org.jivesoftware.database.ConnectionProvider;
import org.jivesoftware.database.DbConnectionManager;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;

/**
 * Tests on a PostgreSQL with Openfire's own schema, named by ANOTHERIM_TEST_DB (a JDBC URL); each class is skipped without it. The
 * modules' tables are made anew for each test.
 */
public abstract class DatabaseTest {
    public static final String URL = "ANOTHERIM_TEST_DB";

    protected Props props;

    @BeforeEach
    void connect() throws Exception {
        props = new Props();
        DbConnectionManager.setConnectionProvider(new ConnectionProvider() {
            @Override
            public boolean isPooled() {
                return false;
            }

            @Override
            public Connection getConnection() throws SQLException {
                return DriverManager.getConnection(System.getenv(URL));
            }

            @Override
            public void start() {
            }

            @Override
            public void restart() {
            }

            @Override
            public void destroy() {
            }
        });
        Sql.define("DROP TABLE IF EXISTS anotherim_tombstones, anotherim_invites, anotherim_clients CASCADE",
            "DROP TRIGGER IF EXISTS anotherim_tombstone_keep ON ofUser",
            "DROP TRIGGER IF EXISTS anotherim_tombstone_check ON ofUser",
            "DELETE FROM ofUser", "DELETE FROM ofFastToken", "DELETE FROM ofProperty WHERE name = 'xmpp.auth.anonymous'");
    }

    @AfterEach
    void close() {
        props.close();
    }

    protected static void account(String username) throws SQLException {
        Sql.update("INSERT INTO ofUser (username, creationDate, modificationDate) VALUES (?, '0', '0')", username);
    }

    protected static void remove(String username) throws SQLException {
        Sql.update("DELETE FROM ofUser WHERE username = ?", username);
    }

    protected static int count(String query) throws SQLException {
        return Sql.query(query, rs -> rs.getInt(1)).get(0);
    }
}
