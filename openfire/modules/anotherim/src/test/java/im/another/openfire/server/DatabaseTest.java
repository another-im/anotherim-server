/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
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
        Sql.define("DROP TABLE IF EXISTS anotherim_tombstones, anotherim_invites, anotherim_clients, anotherim_archive_floor CASCADE",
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
