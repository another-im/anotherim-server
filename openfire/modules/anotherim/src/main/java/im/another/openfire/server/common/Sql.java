/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.jivesoftware.database.DbConnectionManager;
import org.slf4j.Logger;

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

    /**
     * Whether the database is PostgreSQL, which these modules' tables and triggers are written for. On another one
     * (Openfire's embedded database) a module that needs them stays off, and says so in one line: WHAT, a sentence.
     */
    public static boolean available(Logger log, String what) {
        DbConnectionManager.DatabaseType type = DbConnectionManager.getDatabaseType();
        if (type == DbConnectionManager.DatabaseType.postgresql) {
            return true;
        }
        log.warn("{} It needs PostgreSQL, and the database is {}.", what, type);
        return false;
    }

    /** Makes a module's tables, functions and triggers in one transaction; each statement can be run again. */
    public static void define(String... statements) throws SQLException {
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

    /** Statements of one transaction. */
    public interface Work {
        void run(Tx tx) throws SQLException;
    }

    public static final class Tx {
        private final Connection con;

        private Tx(Connection con) {
            this.con = con;
        }

        public int update(String sql, Object... args) throws SQLException {
            try (PreparedStatement st = prepare(con, sql, args)) {
                return st.executeUpdate();
            }
        }

        public boolean any(String sql, Object... args) throws SQLException {
            try (PreparedStatement st = prepare(con, sql, args); ResultSet rs = st.executeQuery()) {
                return rs.next();
            }
        }
    }

    /** Runs WORK as one: all of it, or nothing when it throws. */
    public static void transaction(Work work) throws SQLException {
        Connection con = DbConnectionManager.getTransactionConnection();
        boolean abort = true;
        try {
            work.run(new Tx(con));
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
