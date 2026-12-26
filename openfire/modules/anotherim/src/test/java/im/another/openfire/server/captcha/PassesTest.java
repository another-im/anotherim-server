/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class PassesTest {
    private final Passes passes = new Passes();

    @Test
    void forAnHourFromTheLastTimeInTheRoom() {
        passes.solved("r", "ann", 0);
        assertTrue(passes.has("r", "ann", Passes.GRACE_MS - 1));
        assertFalse(passes.has("r", "ann", Passes.GRACE_MS));
        assertFalse(passes.has("other", "ann", 1));
        passes.left("r", "ann", Passes.GRACE_MS + 5);
        assertTrue(passes.has("r", "ann", 2 * Passes.GRACE_MS));
    }

    @Test
    void aKickTakesItAway() {
        passes.solved("r", "ann", 0);
        passes.kicked("r", "ann", 10);
        passes.left("r", "ann", 11);
        assertFalse(passes.has("r", "ann", 12));
        passes.solved("r", "ann", 13);
        assertTrue(passes.has("r", "ann", 14));
        passes.left("r", "ann", 15);
        assertTrue(passes.has("r", "ann", 16));
    }

    @Test
    void bounded() {
        passes.solved("r", "first", 0);
        for (int i = 0; i < Passes.CAPACITY; i++) {
            passes.solved("r", "u" + i, 1);
        }
        assertEquals(Passes.CAPACITY, passes.size());
        assertFalse(passes.has("r", "first", 2));
        passes.solved("r", "u5", 3);
        assertTrue(passes.has("r", "u0", 4), "one renewed takes nobody's place");
        passes.solved("r", "late", Passes.GRACE_MS + 10);
        assertEquals(1, passes.size());
        passes.forget("r");
        assertEquals(0, passes.size());
    }
}
