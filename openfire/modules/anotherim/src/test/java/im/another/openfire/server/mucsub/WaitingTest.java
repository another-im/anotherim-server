/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class WaitingTest {
    @Test
    void elementsCountNotTheTextAlone() throws Exception {
        Element many = DocumentHelper.parseText("<x>" + "<a/>".repeat(4000) + "</x>").getRootElement();
        assertTrue(Waiting.weight(many, 0) > 1_200_000, "" + Waiting.weight(many, 0));
        Element attributes = DocumentHelper.parseText("<x>" + "<a b='1' c='2'/>".repeat(1000) + "</x>").getRootElement();
        assertTrue(Waiting.weight(attributes, 0) > 500_000);
        Element chat = DocumentHelper.parseText("<message from='a@b' to='c@d' id='1'><body>hello there</body></message>").getRootElement();
        assertTrue(Waiting.weight(chat, 0) < 2_000);
        assertTrue(Waiting.weight(chat, 10_000) > 1_000_000, "who is in the room waits with each line");
    }

    @Test
    void whatDoesNotFitStaysOutUntilOthersHaveGone() {
        Waiting waiting = new Waiting(100);
        assertTrue(waiting.enter(500), "the first goes, whatever it weighs");
        assertFalse(waiting.enter(1));
        waiting.leave(500);
        assertTrue(waiting.enter(60));
        assertTrue(waiting.enter(40));
        assertFalse(waiting.enter(1));
        waiting.leave(60);
        assertTrue(waiting.enter(60));
        waiting.leave(60);
        waiting.leave(40);
        assertTrue(waiting.enter(101));
    }

    @Test
    void whatIsRefusedLeavesNothingBehind() {
        Waiting waiting = new Waiting(100);
        assertTrue(waiting.enter(50));
        for (int i = 0; i < 10; i++) {
            assertEquals(false, waiting.enter(80));
        }
        assertTrue(waiting.enter(50));
    }
}
