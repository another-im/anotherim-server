/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;

class BoardTest {
    private static final String D = "example.com";
    private static final String ANN = "ann@example.com";
    private static final String NAME = "616e6e406578616d706c652e636f6d";

    @TempDir
    Path dir;
    private Board board;

    @BeforeEach
    void make() throws Exception {
        assertNull(Board.in(dir), "no other program");
        for (String d : List.of("limit", "used/chat", "used/cloud", "used/Odd.1")) {
            Files.createDirectories(dir.resolve(d));
        }
        board = Board.in(dir);
    }

    private void write(String file, String text) throws Exception {
        Files.deleteIfExists(dir.resolve(file));
        Files.createSymbolicLink(dir.resolve(file), Path.of(text));
    }

    private String says(String file) throws Exception {
        Path f = dir.resolve(file);
        return Files.isSymbolicLink(f) ? Files.readSymbolicLink(f).toString() : null;
    }

    @Test
    void names() {
        assertEquals(NAME, Board.name(ANN));
        for (String a : List.of(ANN, "a.b_c-d@example.com", "йод@example.com")) {
            assertEquals(a, Board.address(Board.name(a), D));
        }
        for (String a : List.of("ann@b.example", "Ann@example.com", "ann@Example.com", "@example.com", "example.com", "ann", "ann@b@example.com",
            "a/../b@example.com", "ann@example.com/r", "ann@example.com\n")) {
            assertNull(Board.address(Board.name(a), D), a);
        }
        assertNull(Board.address(HexFormat.of().formatHex("\u00ff@example.com".getBytes(StandardCharsets.ISO_8859_1)), D));
        for (String n : List.of("", "round", "." + NAME, NAME + "6", NAME + "\n", NAME.toUpperCase(), "../" + NAME)) {
            assertNull(Board.address(n, D), n);
        }
    }

    @Test
    void numbers() throws Exception {
        Path f = dir.resolve("f");
        assertNull(Board.number(f));
        for (Map.Entry<String, Long> e : Map.of("7", 7L, "700", 700L, "9007199254740992", 1L << 53).entrySet()) {
            write("f", e.getKey());
            assertEquals(e.getValue(), Board.number(f));
        }
        for (String bad : List.of("none", "-1", "1 ", "700\n", "/etc/passwd", "1e3", "0x1", "9007199254740993", "12345678901234567", "1".repeat(1000))) {
            write("f", bad);
            assertEquals(0, Board.number(f), bad);
        }
        Files.delete(f);
        Files.writeString(f, "5");
        assertEquals(0, Board.number(f), "a file is not opened");
        assertEquals(Map.of(), board.others("a".repeat(200) + "@" + D), "a name too long for a file");
        assertEquals(0, Board.number(dir), "nor a directory read");
    }

    @Test
    void whatIsPublished() throws Exception {
        board.publish(ANN, 5, null);
        assertNull(says("used/chat/" + NAME), "whom no other program has is not on it");
        write("used/cloud/" + NAME, "a lot");
        assertEquals(Map.of("cloud", 0L), board.others(ANN));
        write("used/cloud/" + NAME, "70");
        Files.createDirectories(dir.resolve("used/voicemail"));
        write("used/voicemail/" + NAME, "3");
        assertEquals(Map.of("cloud", 70L, "voicemail", 3L), board.others(ANN));
        board.publish(ANN, 5, 800L);
        assertEquals("5 800", says("used/chat/" + NAME) + " " + says("limit/" + NAME));
        board.publish(ANN, 6, Limits.NONE);
        assertEquals("6 none", says("used/chat/" + NAME) + " " + says("limit/" + NAME));
        board.publish(ANN, 6, null);
        assertNull(says("limit/" + NAME));
        board.gone(ANN);
        assertEquals("0 0", says("used/chat/" + NAME) + " " + says("limit/" + NAME));
        // the others have let go of it, and the name is somebody else's
        Files.delete(dir.resolve("used/cloud/" + NAME));
        Files.delete(dir.resolve("used/voicemail/" + NAME));
        board.publish(ANN, 5, null);
        assertEquals("0 0", says("used/chat/" + NAME) + " " + says("limit/" + NAME), "nothing goes for a number told");
        Files.move(dir.resolve("used/cloud"), dir.resolve("away1"));
        Files.move(dir.resolve("used/voicemail"), dir.resolve("away2"));
        board.made(ANN);
        assertEquals("0 0", says("used/chat/" + NAME) + " " + says("limit/" + NAME), "nor with no other program there, a fault");
        Files.move(dir.resolve("away1"), dir.resolve("used/cloud"));
        Files.move(dir.resolve("away2"), dir.resolve("used/voicemail"));
        board.made(ANN);
        assertNull(says("used/chat/" + NAME));
        assertNull(says("limit/" + NAME));
        board.made("a".repeat(300) + "@" + D);
        write("used/cloud/" + NAME, "70");
        Files.createDirectories(dir.resolve("used/chat/" + NAME + "/x"));
        board.publish(ANN, 7, null); // cannot be written: said, and no more
    }

    @Test
    void whoIsThere() throws Exception {
        write("used/cloud/" + NAME, "1");
        write("used/cloud/" + Board.name("ann@b.example"), "1");
        Files.createFile(dir.resolve("used/cloud/round"));
        String bob = "bob@example.com";
        write("used/chat/" + Board.name(bob), "1");
        write("limit/" + Board.name(bob), "1");
        assertEquals(Set.of(ANN), board.people(D, true));
        assertNull(says("used/chat/" + Board.name(bob)), "who is gone is taken away");
        assertNull(says("limit/" + Board.name(bob)));
        board.publish(ANN, 1, null);
        assertEquals(Set.of(), board.people(D, true));
        assertEquals(Set.of(ANN), board.people(D, false));
        // the others' names cannot be read, or are far too many: nobody goes, nobody comes
        Board.most = 4;
        try {
            for (int i = 0; i < 5; i++) {
                write("used/cloud/" + i, "1");
            }
            write("used/cloud/" + Board.name(bob), "1");
            assertEquals(Set.of(ANN), board.people(D, false));
            assertEquals(Set.of(), board.people(D, true));
            assertEquals("1", says("used/chat/" + NAME));
        } finally {
            Board.most = 50_000;
        }
        assertEquals(Set.of(bob), board.people(D, true));
        Files.delete(dir.resolve("used/cloud/" + Board.name(bob)));
        Files.move(dir.resolve("used/cloud"), dir.resolve("away"));
        assertEquals(Set.of(ANN), board.people(D, false));
        Files.createFile(dir.resolve("used/cloud"));
        assertEquals(Set.of(ANN), board.people(D, false));
        assertEquals("1", says("used/chat/" + NAME));
        Files.delete(dir.resolve("used/cloud"));
        Files.move(dir.resolve("away"), dir.resolve("used/cloud"));
        long now = Uploads.now();
        assertEquals(Set.of(), board.round(now));
        assertTrue(Files.isRegularFile(dir.resolve("used/chat/round")));
        Files.setLastModifiedTime(dir.resolve("used/cloud/round"), FileTime.fromMillis((now - 90000) * 1000));
        assertEquals(Set.of("cloud"), board.round(now));
        assertEquals(Set.of("cloud"), board.round(now));
        Files.setLastModifiedTime(dir.resolve("used/cloud/round"), FileTime.fromMillis(now * 1000));
        assertEquals(Set.of(), board.round(now));
    }
}
