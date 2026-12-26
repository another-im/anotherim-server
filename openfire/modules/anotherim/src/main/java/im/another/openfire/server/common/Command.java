/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.jivesoftware.database.ConnectionProvider;
import org.jivesoftware.database.DbConnectionManager;
import org.jivesoftware.util.JiveGlobals;

import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;

/** For openfirectl's programs, which run beside the server on its database. */
public final class Command {
    private Command() {
    }

    /** JDBC_URL, SQL_USER and SQL_PASSWORD name the database, the property openfireHome Openfire's directory (it complains without one). */
    public static void connect() {
        JiveGlobals.setHomePath(Path.of(System.getProperty("openfireHome")));
        DbConnectionManager.setConnectionProvider(new ConnectionProvider() {
            @Override
            public boolean isPooled() {
                return false;
            }

            @Override
            public Connection getConnection() throws SQLException {
                return DriverManager.getConnection(System.getenv("JDBC_URL"), System.getenv("SQL_USER"), System.getenv("SQL_PASSWORD"));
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
    }
}
