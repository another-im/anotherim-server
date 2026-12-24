/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.quota;

import org.jivesoftware.database.ConnectionProvider;
import org.jivesoftware.database.DbConnectionManager;
import org.jivesoftware.util.JiveGlobals;

import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.util.List;

/**
 * The operator's side, a program of its own on the server's database (openfirectl quota, quota-cleanup):
 *
 *   usage DOMAIN LIMIT USER       what is kept for the account, a part a line
 *   cleanup DOMAIN LIMIT [USER]   what the timer does, for every account or one, now
 *
 * JDBC_URL, SQL_USER and SQL_PASSWORD name the database, the property openfireHome Openfire's directory.
 */
public final class QuotaCommand {
    private QuotaCommand() {
    }

    public static void main(String[] args) throws Exception {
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
        String domain = args[1];
        long limit = QuotaModule.limit(Long.parseLong(args[2])); // 0: none
        if (args[0].equals("usage")) {
            Quota.Usage u = Quota.usage(args[3], args[3] + "@" + domain);
            System.out.printf("pep\t%d%nvcard\t%d%noffline\t%d%nmam\t%d%ntotal\t%d%nlimit\t%d%n",
                u.pep(), u.vcard(), u.offline(), u.mam(), u.total(), limit == Long.MAX_VALUE ? 0 : limit);
        } else {
            for (String username : args.length > 3 ? List.of(args[3]) : Quota.past(domain, limit)) {
                Quota.Trimmed t = Quota.trim(username, domain, limit);
                System.out.printf("%s@%s: %d archived messages (%d bytes) gone%n", username, domain, t.messages(), t.bytes());
            }
        }
        System.exit(0);
    }
}
