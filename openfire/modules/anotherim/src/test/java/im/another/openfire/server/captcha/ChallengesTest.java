/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.HashcashTest;
import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.List;

import static im.another.openfire.server.captcha.Challenges.Kind.*;
import static im.another.openfire.server.captcha.Challenges.Result.*;
import static org.junit.jupiter.api.Assertions.*;

class ChallengesTest {
    private final Challenges challenges = new Challenges();
    private final List<String> ended = new ArrayList<>();

    private void open(Challenges.Kind kind, String key, String id) {
        challenges.add(new Challenges.Open(kind, key, new Hashcash.Challenge(id, "p", "ab", 100), "holder", solved -> ended.add(id + solved)));
    }

    private static String solution() {
        return "p" + HashcashTest.solve("p", "ab");
    }

    @Test
    void answeredOnceByItsHolderAlone() {
        open(HERE, "k", "1");
        assertEquals(NOT_FOUND, challenges.answer("1", "another", solution(), 1, r -> { }));
        assertEquals(List.of(), ended, "somebody else's answer does not use it up");
        List<String> order = new ArrayList<>();
        assertEquals(SOLVED, challenges.answer("1", "holder", solution(), 1, r -> order.add(r + "" + ended)));
        assertEquals(List.of("SOLVED[]"), order, "the answer first");
        assertEquals(List.of("1true"), ended);
        assertEquals(NOT_FOUND, challenges.answer("1", "holder", solution(), 1, r -> { }));
        assertEquals(List.of("1true"), ended);
    }

    @Test
    void aWrongAnswerUsesItUp() {
        open(HERE, "k", "1");
        assertEquals(WRONG, challenges.answer("1", "holder", "p", 1, r -> { }));
        assertEquals(NOT_FOUND, challenges.answer("1", "holder", solution(), 1, r -> { }));
        assertEquals(List.of("1false"), ended);
    }

    @Test
    void thePageSendsTheCounterAlone() {
        open(HERE, "k", "1");
        assertEquals(SOLVED, challenges.page("1", HashcashTest.solve("p", "ab"), 1));
        assertEquals(NOT_FOUND, challenges.page("1", HashcashTest.solve("p", "ab"), 1));
        assertEquals(List.of("1true"), ended);
    }

    @Test
    void aRegistrationsIsForLookingAtAlone() {
        challenges.registration("192.0.2.1", new Hashcash.Challenge("r", "p", "ab", 100));
        assertEquals(NOT_FOUND, challenges.page("r", HashcashTest.solve("p", "ab"), 1));
        assertEquals(NOT_FOUND, challenges.answer("r", "holder", solution(), 1, r -> { }));
        assertNotNull(challenges.find("r", 1), "and is still there");
        challenges.drop("r");
        assertNull(challenges.find("r", 1));
    }

    @Test
    void endsWithItsTime() {
        open(HERE, "k", "1");
        challenges.expire(99);
        assertEquals(List.of(), ended);
        assertEquals(NOT_FOUND, challenges.answer("1", "holder", solution(), 100, r -> { }));
        challenges.expire(100);
        challenges.expire(101);
        assertEquals(List.of("1false"), ended);
        assertEquals(0, challenges.size(HERE));
    }

    @Test
    void anotherTakesThePlaceOfOneDropped() {
        open(HERE, "k", "1");
        challenges.drop("1");
        assertEquals(List.of(), ended, "nobody is told");
    }

    @Test
    void pastABoundTheOldestFallsOut() {
        open(HERE, "ann", "ann");
        for (int i = 0; i <= Challenges.PER_KEY; i++) {
            open(HERE, "k", "k" + i);
        }
        assertEquals(List.of("k0false"), ended, "the key's own oldest, no other key's");
        assertEquals(Challenges.PER_KEY + 1, challenges.size(HERE));
        for (int i = 0; i < 2 * Challenges.PER_KIND; i++) {
            open(ELSEWHERE, "d" + i, "e" + i);
        }
        assertEquals(Challenges.PER_KIND, challenges.size(ELSEWHERE));
        assertNotNull(challenges.find("ann", 1), "strangers from elsewhere take nobody's place here");
        assertNotNull(challenges.find("e" + (2 * Challenges.PER_KIND - 1), 1));
    }

    @Test
    void aRegistrationsIsAnsweredOnceFromAnyStream() {
        Hashcash.Challenge challenge = new Hashcash.Challenge("r", "p", "ab", 100);
        Object kept = challenges.registration("192.0.2.1", challenge);
        assertFalse(challenges.registered(null, "r", solution(), 100), "too late");
        assertTrue(challenges.registered(null, "r", solution(), 1));
        assertFalse(challenges.registered(kept, "r", solution(), 1), "used up for its own stream as well");
        kept = challenges.registration("192.0.2.1", challenge);
        for (int i = 0; i < Challenges.PER_KEY; i++) {
            challenges.registration("192.0.2.1", new Hashcash.Challenge("x" + i, "p", "ab", 100));
        }
        assertFalse(challenges.registered(null, "r", solution(), 1), "fell out");
        assertTrue(challenges.registered(kept, "r", solution(), 1), "its own stream still has it");
        assertFalse(challenges.registered(kept, "r", solution(), 1));
        open(HERE, "k", "1");
        assertFalse(challenges.registered(null, "1", solution(), 1), "a room's is no registration's");
        assertEquals(List.of(), ended);
    }
}
