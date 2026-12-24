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
package im.another.openfire.server.tombstones;

import im.another.openfire.server.common.Sql;

import java.sql.SQLException;
import java.util.regex.Pattern;

/**
 * The usernames of deleted accounts, never registered again: whoever took one would inherit what it still owns
 * elsewhere (a gateway's link, room affiliations, entries in others' rosters, OMEMO trust).
 *
 * Kept by triggers on ofUser, which every path meets (in band, an invitation, the admin console, the REST API, an
 * ad-hoc command, SQL): a deleted row leaves its name in anotherim_tombstones, a new row of such a name is refused.
 * While the domain takes guests, a name of their shape (a UUID) is refused too. The administrator lists and frees
 * names in the database: SELECT * FROM anotherim_tombstones, DELETE FROM anotherim_tombstones WHERE username = '...'.
 */
public final class Tombstones {
    /** The conflict's text, the reference's. */
    public static final String TEXT = "This username was used before and cannot be registered again";

    private static final Pattern GUEST =
        Pattern.compile("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}");

    private Tombstones() {
    }

    /** The name Openfire gives an anonymous session: a random UUID. */
    public static boolean guestShaped(String username) {
        return username != null && GUEST.matcher(username).matches();
    }

    /** Whether USERNAME is a deleted account's; when the database cannot say, the caller must refuse. */
    public static boolean contains(String username) throws SQLException {
        return !Sql.query("SELECT 1 FROM anotherim_tombstones WHERE username = ?", rs -> 1, username).isEmpty();
    }

    static void define() throws SQLException {
        Sql.define(
            "CREATE TABLE IF NOT EXISTS anotherim_tombstones (username text PRIMARY KEY, deleted_at bigint NOT NULL)",
            """
            CREATE OR REPLACE FUNCTION anotherim_tombstone_keep() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              INSERT INTO anotherim_tombstones (username, deleted_at)
                VALUES (OLD.username, extract(epoch FROM now())::bigint)
                ON CONFLICT (username) DO UPDATE SET deleted_at = EXCLUDED.deleted_at;
              RETURN NULL;
            END $$""",
            """
            CREATE OR REPLACE FUNCTION anotherim_tombstone_check() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF EXISTS (SELECT 1 FROM anotherim_tombstones WHERE username = NEW.username) THEN
                RAISE EXCEPTION 'This username was used before and cannot be registered again'
                  USING ERRCODE = 'unique_violation';
              END IF;
              IF NEW.username ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                  AND EXISTS (SELECT 1 FROM ofProperty WHERE name = 'xmpp.auth.anonymous' AND propValue = 'true') THEN
                RAISE EXCEPTION 'This username has the shape of a guest''s' USING ERRCODE = 'unique_violation';
              END IF;
              RETURN NEW;
            END $$""",
            "DROP TRIGGER IF EXISTS anotherim_tombstone_keep ON ofUser",
            "CREATE TRIGGER anotherim_tombstone_keep AFTER DELETE ON ofUser"
                + " FOR EACH ROW EXECUTE PROCEDURE anotherim_tombstone_keep()",
            "DROP TRIGGER IF EXISTS anotherim_tombstone_check ON ofUser",
            "CREATE TRIGGER anotherim_tombstone_check BEFORE INSERT ON ofUser"
                + " FOR EACH ROW EXECUTE PROCEDURE anotherim_tombstone_check()");
    }
}
