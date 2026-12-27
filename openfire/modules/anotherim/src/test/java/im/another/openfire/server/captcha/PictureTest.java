/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;

import static org.junit.jupiter.api.Assertions.*;

public class PictureTest {
    /** A stand-in for captcha-image: the text ACEF37 and a PNG's first bytes. */
    public static final String DRAWS = "printf 'ACEF37\\n\\211PNG\\r\\n\\032\\nsome\\000bytes'";

    public static String program(String script) throws IOException {
        Path file = Files.createTempFile("captcha", ".sh", PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")));
        file.toFile().deleteOnExit();
        Files.writeString(file, "#!/bin/sh\n" + script + "\n");
        return file.toString();
    }

    @Test
    void theProgramsPicture() throws Exception {
        Picture picture = Picture.draw(program(DRAWS), "example.com", 1000);
        assertEquals("ACEF37", picture.text());
        assertEquals(18, picture.png().length);
        assertEquals((byte) 137, picture.png()[0]);
        assertFalse(picture.toString().contains("ACEF37"), "no log has it");
        assertTrue(picture.solvedBy("ACEF37", 1000 + 299_999));
        assertTrue(picture.solvedBy(" acef37\n", 1000));
        assertFalse(picture.solvedBy("ACEF37", 1000 + 300_000));
        assertFalse(picture.solvedBy("ACEF3", 1000));
        assertFalse(picture.solvedBy(null, 1000));
        assertFalse(picture.solvedBy("ACEF37" + " ".repeat(100), 1000));
        assertNotEquals(picture, Picture.draw(program(DRAWS), "example.com", 1000));
    }

    @Test
    void everyTime() throws Exception { // the program's end and the reading of it are two threads'
        String program = program(DRAWS);
        for (int i = 0; i < 300; i++) {
            assertEquals("ACEF37", Picture.draw(program, "p", 0).text());
        }
    }

    @Test
    void oneThatDoesNotEnd() throws Exception {
        String program = program("exec sleep 60");
        long start = System.nanoTime();
        assertThrows(IOException.class, () -> Picture.draw(program, "p", 0));
        assertTrue(System.nanoTime() - start < 20_000_000_000L);
    }

    @Test
    void whatIsNoPicture() throws Exception {
        for (String script : new String[] {"exit 1", "echo ACEF37", "echo ACEF37; echo no picture at all", "head -c 70000 /dev/zero",
                "printf 'ACEF377\\n\\211PNG\\r\\n\\032\\nbytes'"}) {
            String program = program(script);
            assertThrows(IOException.class, () -> Picture.draw(program, "p", Hashcash.now()), script);
        }
        assertThrows(IOException.class, () -> Picture.draw("/nowhere", "p", 0));
    }
}
