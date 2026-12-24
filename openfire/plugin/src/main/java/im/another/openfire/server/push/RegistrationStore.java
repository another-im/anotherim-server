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
package im.another.openfire.server.push;

import org.dom4j.Element;
import org.jivesoftware.util.SAXReaderUtil;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * The registrations in the table ofAnotherimPush, an account's kept in
 * memory while it is used. The accounts that have any are known always, so
 * that a stanza for another costs a look into a set.
 */
final class RegistrationStore implements Store {
    interface Database {
        Connection connect() throws SQLException;
    }

    /** One the sweep found: enabled by no session for long. */
    record Stale(String username, String service, String node) {
    }

    private static final Logger Log = LoggerFactory.getLogger(RegistrationStore.class);
    private static final String COLUMNS = "username, service, node, resource, options, created, updated";
    /** Characters of forms kept in memory. */
    private static final long CACHED = 16L * 1024 * 1024;
    /** An enable that changes nothing is written this long after the last. */
    private static final long REFRESH = 3_600_000;

    private final Database database;
    private final Set<String> known = ConcurrentHashMap.newKeySet();
    private final LinkedHashMap<String, List<Registration>> cache = new LinkedHashMap<>(16, 0.75f, true);
    private long cached;

    RegistrationStore(Database database) {
        this.database = database;
    }

    void open() throws SQLException {
        try (Connection c = database.connect();
             PreparedStatement s = c.prepareStatement("SELECT DISTINCT username FROM ofAnotherimPush");
             ResultSet rs = s.executeQuery()) {
            while (rs.next()) {
                known.add(rs.getString(1));
            }
        }
    }

    /** Whether the account has a registration. */
    boolean knows(String username) {
        return username != null && known.contains(username);
    }

    Set<String> known() {
        return Set.copyOf(known);
    }

    @Override
    public List<Registration> of(String username) {
        if (!knows(username)) {
            return List.of();
        }
        synchronized (cache) {
            List<Registration> found = cache.get(username);
            if (found != null) {
                return found;
            }
        }
        List<Registration> found = new ArrayList<>();
        try (Connection c = database.connect();
             PreparedStatement s = c.prepareStatement("SELECT " + COLUMNS + " FROM ofAnotherimPush WHERE username=?")) {
            s.setString(1, username);
            try (ResultSet rs = s.executeQuery()) {
                while (rs.next()) {
                    Registration r = read(rs);
                    if (r != null) {
                        found.add(r);
                    }
                }
            }
        } catch (SQLException e) {
            Log.error("The push registrations of {} cannot be read", username, e);
            return List.of();
        }
        return keep(username, List.copyOf(found));
    }

    private static Registration read(ResultSet rs) throws SQLException {
        String options = rs.getString(5);
        try {
            Element form = options == null ? null : SAXReaderUtil.readRootElement(options);
            return Registration.of(rs.getString(1), rs.getString(2), text(rs.getString(3)), text(rs.getString(4)), form,
                rs.getLong(6), rs.getLong(7));
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new SQLException("interrupted");
        } catch (Exception e) {
            // the form itself is not logged: another client's holds its secret
            Log.warn("A push registration of {} is not read: {}", rs.getString(1), e.getClass().getSimpleName());
            return null;
        }
    }

    private static String text(String column) {
        return column == null ? "" : column;
    }

    private List<Registration> keep(String username, List<Registration> list) {
        synchronized (cache) {
            cached += weight(list) - weight(cache.put(username, list));
            Iterator<Map.Entry<String, List<Registration>>> eldest = cache.entrySet().iterator();
            while (cached > CACHED && cache.size() > 1) {
                cached -= weight(eldest.next().getValue());
                eldest.remove();
            }
        }
        return list;
    }

    private static long weight(List<Registration> list) {
        return list == null ? 0
            : list.stream().mapToLong(r -> 500L + r.node.length() + (r.stored == null ? 0 : r.stored.length())).sum();
    }

    @Override
    public boolean put(Registration r) {
        List<Registration> others = new ArrayList<>(of(r.username));
        for (Registration old : others) {
            if (old.id.equals(r.id) && old.resource.equals(r.resource) && java.util.Objects.equals(old.stored, r.stored)
                && r.updated - old.updated < REFRESH) {
                return true;
            }
        }
        try (Connection c = database.connect()) {
            boolean auto = c.getAutoCommit();
            c.setAutoCommit(false);
            try {
                delete(c, r.username, r.service, r.node);
                try (PreparedStatement s = c.prepareStatement(
                    "INSERT INTO ofAnotherimPush (" + COLUMNS + ", module, apush) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")) {
                    s.setString(1, r.username);
                    s.setString(2, r.service);
                    s.setString(3, r.node);
                    s.setString(4, r.resource);
                    s.setString(5, r.stored);
                    s.setLong(6, r.created);
                    s.setLong(7, r.updated);
                    s.setString(8, r.module);
                    s.setInt(9, r.apush ? 1 : 0);
                    s.executeUpdate();
                }
                c.commit();
            } catch (SQLException e) {
                c.rollback();
                throw e;
            } finally {
                c.setAutoCommit(auto);
            }
        } catch (SQLException e) {
            // not its message: a database may put the row there, token and all
            Log.error("The push registration {} of {} cannot be kept: {} {}", r, r.username, e.getClass().getSimpleName(), e.getSQLState());
            return false;
        }
        others.removeIf(o -> o.id.equals(r.id));
        others.add(r);
        known.add(r.username);
        keep(r.username, List.copyOf(others));
        return true;
    }

    @Override
    public void delete(Registration r) {
        try (Connection c = database.connect()) {
            delete(c, r.username, r.service, r.node);
        } catch (SQLException e) {
            Log.error("The push registration {} of {} cannot be deleted", r, r.username, e);
        }
        // gone from here even so: no push goes to it until a restart
        List<Registration> left = of(r.username).stream().filter(o -> !o.id.equals(r.id)).toList();
        keep(r.username, left);
        if (left.isEmpty()) {
            forget(r.username);
        }
    }

    private static void delete(Connection c, String username, String service, String node) throws SQLException {
        try (PreparedStatement s = c.prepareStatement(
            "DELETE FROM ofAnotherimPush WHERE username=? AND service=? AND node=?")) {
            s.setString(1, username);
            s.setString(2, service);
            s.setString(3, node);
            s.executeUpdate();
        }
    }

    /** The account is deleted, its registrations with it. */
    void deleteAll(String username) {
        try (Connection c = database.connect();
             PreparedStatement s = c.prepareStatement("DELETE FROM ofAnotherimPush WHERE username=?")) {
            s.setString(1, username);
            s.executeUpdate();
        } catch (SQLException e) {
            Log.error("The push registrations of {} cannot be deleted", username, e);
        }
        forget(username);
    }

    private void forget(String username) {
        known.remove(username);
        synchronized (cache) {
            cached -= weight(cache.remove(username));
        }
    }

    /** Some of the registrations no session enabled since. */
    List<Stale> stale(long before, int most) {
        List<Stale> found = new ArrayList<>();
        try (Connection c = database.connect();
             PreparedStatement s = c.prepareStatement(
                 "SELECT username, service, node FROM ofAnotherimPush WHERE updated<?")) {
            s.setMaxRows(most);
            s.setLong(1, before);
            try (ResultSet rs = s.executeQuery()) {
                while (rs.next()) {
                    found.add(new Stale(rs.getString(1), rs.getString(2), text(rs.getString(3))));
                }
            }
        } catch (SQLException e) {
            Log.error("The stale push registrations cannot be read", e);
        }
        return found;
    }
}
