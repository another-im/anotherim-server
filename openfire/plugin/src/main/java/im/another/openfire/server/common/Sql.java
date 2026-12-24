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
package im.another.openfire.server.common;

import org.jivesoftware.database.DbConnectionManager;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.List;

/** Openfire's database for the modules: every value a parameter of a PreparedStatement. PostgreSQL only. */
public final class Sql {
    /** One row of a result. */
    public interface Row<T> {
        T read(ResultSet rs) throws SQLException;
    }

    private Sql() {
    }

    /** Makes a module's tables, functions and triggers in one transaction; each statement can be run again. */
    public static void define(String... statements) throws SQLException {
        if (DbConnectionManager.getDatabaseType() != DbConnectionManager.DatabaseType.postgresql) {
            throw new SQLException("This needs PostgreSQL, the database is " + DbConnectionManager.getDatabaseType());
        }
        Connection con = DbConnectionManager.getTransactionConnection();
        boolean abort = true;
        try (Statement st = con.createStatement()) {
            st.setEscapeProcessing(false); // the functions' bodies hold braces
            st.execute("SELECT pg_advisory_xact_lock(hashtext('anotherim_schema'))");
            for (String sql : statements) {
                st.execute(sql);
            }
            abort = false;
        } finally {
            DbConnectionManager.closeTransactionConnection(con, abort);
        }
    }

    public static int update(String sql, Object... args) throws SQLException {
        try (Connection con = DbConnectionManager.getConnection(); PreparedStatement st = prepare(con, sql, args)) {
            return st.executeUpdate();
        }
    }

    public static <T> List<T> query(String sql, Row<T> row, Object... args) throws SQLException {
        try (Connection con = DbConnectionManager.getConnection();
             PreparedStatement st = prepare(con, sql, args);
             ResultSet rs = st.executeQuery()) {
            List<T> rows = new ArrayList<>();
            while (rs.next()) {
                rows.add(row.read(rs));
            }
            return rows;
        }
    }

    private static PreparedStatement prepare(Connection con, String sql, Object[] args) throws SQLException {
        PreparedStatement st = con.prepareStatement(sql);
        try {
            for (int i = 0; i < args.length; i++) {
                if (args[i] == null) {
                    st.setNull(i + 1, java.sql.Types.VARCHAR);
                } else {
                    st.setObject(i + 1, args[i]);
                }
            }
            return st;
        } catch (SQLException e) {
            st.close();
            throw e;
        }
    }
}
