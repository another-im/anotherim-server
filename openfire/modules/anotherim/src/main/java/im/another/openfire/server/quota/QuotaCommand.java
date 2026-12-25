/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.quota;

import im.another.openfire.server.common.Sql;
import org.jivesoftware.database.ConnectionProvider;
import org.jivesoftware.database.DbConnectionManager;
import org.jivesoftware.util.JiveGlobals;

import java.io.IOException;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

/**
 * The operator's side, a program of its own on the server's database (openfirectl quota...), whose changes the server
 * finds there: an upload's limit at the next slot, one for messages within some seconds.
 *
 *   usage DOMAIN USER                       what is kept for the account, a part a line
 *   cleanup DOMAIN [USER]                   what the timer does, for every account or one, now
 *   get DOMAIN USER                         its limits and what it uses, as JSON; the same after set and reset
 *   set DOMAIN USER uploads|messages LIMIT [yes]
 *   reset DOMAIN USER uploads|messages [yes]
 *   list DOMAIN                             the accounts with limits of their own, and the gateways' files
 *   files DOMAIN USER [DAYS [yes]]          uploaded files by age; those older than DAYS, deleted with yes
 *
 * The words and the JSON are those of anotherim-server's other servers. JDBC_URL, SQL_USER and SQL_PASSWORD name the
 * database, the property openfireHome Openfire's directory.
 */
public final class QuotaCommand {
    /** What the operator is told; nothing was changed. */
    static final class Refused extends Exception {
        private static final long serialVersionUID = 1;

        Refused(String why) {
            super(why);
        }
    }

    /** JSON as it is, not a string. */
    private record Raw(String json) {
    }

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
        int status = 0;
        try {
            for (String line : run(args)) {
                System.out.println(line);
            }
        } catch (Refused | IllegalArgumentException e) {
            System.err.println("Error: " + e.getMessage());
            status = 1;
        }
        System.exit(status);
    }

    static List<String> run(String... args) throws SQLException, IOException, Refused {
        Quota.define();
        Uploads.define();
        String domain = args[1];
        String user = args.length > 2 ? args[2] : null;
        String word = args[args.length - 1];
        switch (args[0]) {
            case "usage" -> {
                Quota.Usage u = Quota.usage(user, user + "@" + domain);
                long limit = limit(Limits.MESSAGES, user);
                return List.of("pep\t" + u.pep(), "vcard\t" + u.vcard(), "offline\t" + u.offline(), "mam\t" + u.mam(),
                    "total\t" + u.total(), "limit\t" + (limit == Limits.NONE ? 0 : limit));
            }
            case "cleanup" -> {
                List<String> lines = new ArrayList<>();
                for (String username : user != null ? List.of(user) : Quota.past(domain, option(Limits.MESSAGES))) {
                    Quota.Trimmed t = Quota.trim(username, domain, limit(Limits.MESSAGES, username));
                    lines.add(username + "@" + domain + ": " + t.messages() + " archived messages (" + t.bytes() + " bytes) gone");
                }
                return lines;
            }
            case "get" -> {
                exists(user, domain);
                return List.of(show(user, domain));
            }
            case "set" -> {
                exists(user, domain);
                String what = what(args[3]);
                long limit = Limits.parse(what, args[4]);
                confirmed(user, domain, what, limit, args.length > 5 && word.equals("yes"));
                Limits.set(what, user, limit);
                return List.of(show(user, domain));
            }
            case "reset" -> {
                exists(user, domain);
                String what = what(args[3]);
                confirmed(user, domain, what, option(what), args.length > 4 && word.equals("yes"));
                Limits.reset(what, user);
                return List.of(show(user, domain));
            }
            case "list" -> {
                return List.of(list(domain));
            }
            case "files" -> {
                // also of an account that is gone: its files stay
                return List.of(files(user + "@" + domain, args.length > 3 ? args[3] : null, args.length > 4 && word.equals("yes")));
            }
            default -> throw new IllegalArgumentException("no such command: " + args[0]);
        }
    }

    private static void exists(String user, String domain) throws SQLException, Refused {
        if (Sql.query("SELECT 1 FROM ofUser WHERE username = ?", rs -> 1, user).isEmpty()) {
            throw new Refused("There is no account " + user + "@" + domain);
        }
    }

    private static String what(String what) {
        if (!what.equals(Limits.UPLOADS) && !what.equals(Limits.MESSAGES)) {
            throw new IllegalArgumentException("`uploads` or `messages`, not `" + what + "`");
        }
        return what;
    }

    private static String property(String name) throws SQLException {
        List<String> value = Sql.query("SELECT propValue FROM ofProperty WHERE name = ?", rs -> rs.getString(1), name);
        return value.isEmpty() ? null : value.get(0);
    }

    private static long option(String what) throws SQLException {
        return Limits.option(what, property("plugin.anotherim.quota." + (what.equals(Limits.UPLOADS) ? "uploads" : "limit")));
    }

    private static long limit(String what, String user) throws SQLException {
        Long own = Limits.own(what, user);
        return own != null ? own : option(what);
    }

    private static Path directory() throws SQLException, Refused {
        String directory = property(UploadsModule.DIRECTORY);
        if (directory == null) {
            throw new Refused(UploadsModule.DIRECTORY + " is not set: the uploads are in a temporary directory");
        }
        return Path.of(directory);
    }

    /** A limit on messages below what is there deletes the oldest. */
    private static void confirmed(String user, String domain, String what, long limit, boolean yes) throws SQLException, Refused {
        if (yes || !what.equals(Limits.MESSAGES)) {
            return;
        }
        long used = Quota.usage(user, user + "@" + domain).total();
        if (used > limit) {
            throw new Refused(user + "@" + domain + " keeps " + Limits.human(used) + ", and a limit of " + Limits.human(limit)
                + " DELETES the oldest messages past it within the hour, for good. Nothing is changed; to do it, end the command with yes (quota.sh: --yes)");
        }
    }

    private static String show(String user, String domain) throws SQLException, IOException, Refused {
        String jid = user + "@" + domain;
        return object("account", jid,
            "uploads", object("limit", limit(Limits.UPLOADS, user), "own", Limits.own(Limits.UPLOADS, user) != null,
                "used", Uploads.used(directory(), jid).bytes()),
            "messages", object("limit", limit(Limits.MESSAGES, user), "own", Limits.own(Limits.MESSAGES, user) != null,
                "used", Quota.usage(user, jid).total())).json();
    }

    private static String list(String domain) throws SQLException, IOException, Refused {
        List<Raw> accounts = new ArrayList<>();
        for (Map.Entry<String, Map<String, Long>> e : Limits.all().entrySet()) {
            List<Object> members = new ArrayList<>(List.of("account", e.getKey() + "@" + domain));
            for (String what : List.of(Limits.UPLOADS, Limits.MESSAGES)) {
                if (e.getValue().containsKey(what)) {
                    members.addAll(List.of(what, e.getValue().get(what)));
                }
            }
            accounts.add(object(members.toArray()));
        }
        List<Raw> gateways = new ArrayList<>();
        for (Uploads.Others o : Uploads.others(directory(), domain)) {
            gateways.add(object("address", o.address() == null ? new Raw("null") : o.address(), "files", o.sum().files(), "bytes", o.sum().bytes()));
        }
        return object("accounts", array(accounts), "gateways", array(gateways)).json();
    }

    private static String files(String jid, String days, boolean delete) throws SQLException, IOException, Refused {
        if (days == null) {
            List<Raw> ages = new ArrayList<>();
            for (Uploads.Older o : Uploads.ages(directory(), jid)) {
                ages.add(object("older_than_days", o.days(), "files", o.sum().files(), "bytes", o.sum().bytes()));
            }
            return object("account", jid, "files", array(ages)).json();
        }
        if (!days.matches("[1-9][0-9]{0,4}")) {
            throw new IllegalArgumentException("a number of days, 1 or more, not `" + days + "`");
        }
        Uploads.Sum sum = Uploads.older(directory(), jid, Integer.parseInt(days), delete);
        return object("account", jid, "older_than_days", Integer.parseInt(days), "files", sum.files(), "bytes", sum.bytes(),
            "deleted", delete).json();
    }

    /** An object with its members in the order given: name, value, name, value. */
    private static Raw object(Object... members) {
        StringBuilder json = new StringBuilder("{");
        for (int i = 0; i < members.length; i += 2) {
            json.append(i > 0 ? "," : "").append(string((String) members[i])).append(':').append(value(members[i + 1]));
        }
        return new Raw(json.append('}').toString());
    }

    private static Raw array(List<Raw> values) {
        return new Raw(values.stream().map(Raw::json).collect(Collectors.joining(",", "[", "]")));
    }

    private static String value(Object value) {
        if (value instanceof Raw raw) {
            return raw.json();
        }
        return value instanceof String s ? string(s) : value.equals(Limits.NONE) ? "null" : value.toString();
    }

    private static String string(String s) {
        StringBuilder json = new StringBuilder("\"");
        for (char c : s.toCharArray()) {
            json.append(c == '"' || c == '\\' ? "\\" + c : c < ' ' ? String.format("\\u%04x", (int) c) : c);
        }
        return json.append('"').toString();
    }
}
