/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Sql;

import java.sql.SQLException;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/** The rooms behind a CAPTCHA, by bare address: the table anotherim_captcha_rooms, and in memory. */
class Protected {
    private final Set<String> rooms = ConcurrentHashMap.newKeySet();

    void load() throws SQLException {
        Sql.define("CREATE TABLE IF NOT EXISTS anotherim_captcha_rooms (room text PRIMARY KEY)");
        rooms.addAll(Sql.query("SELECT room FROM anotherim_captcha_rooms", rs -> rs.getString(1)));
    }

    boolean contains(String room) {
        return rooms.contains(room);
    }

    void set(String room, boolean on) throws SQLException {
        if (on ? rooms.add(room) : rooms.remove(room)) {
            store(room, on);
        }
    }

    void store(String room, boolean on) throws SQLException {
        Sql.update(on ? "INSERT INTO anotherim_captcha_rooms (room) VALUES (?) ON CONFLICT DO NOTHING"
            : "DELETE FROM anotherim_captcha_rooms WHERE room = ?", room);
    }
}
