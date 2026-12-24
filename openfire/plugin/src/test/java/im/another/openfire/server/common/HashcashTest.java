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
package im.another.openfire.server.common;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

public class HashcashTest {
    /** As the clients solve it: the first counter whose digest ends with the label. */
    public static String solve(String prefix, String label) {
        for (int n = 0; ; n++) {
            if (Hashcash.verify(prefix + n, prefix, label)) {
                return String.valueOf(n);
            }
        }
    }

    /** A counter that does not solve it: any one text does so once in 16 to the label's digits. */
    public static String wrong(String prefix, String label) {
        for (int n = 0; ; n++) {
            if (!Hashcash.verify(prefix + "x" + n, prefix, label)) {
                return "x" + n;
            }
        }
    }

    @Test
    void aLabelHasItsDigitsTheFirstEightOrMore() {
        for (int digits = 1; digits <= Hashcash.MAX_DIGITS; digits++) {
            assertTrue(Hashcash.label(digits).matches("[89a-f][0-9a-f]{" + (digits - 1) + "}"));
        }
        assertEquals(0, Hashcash.digits(-3));
        assertEquals(6, Hashcash.digits(6));
        assertEquals(Hashcash.MAX_DIGITS, Hashcash.digits(400));
    }

    /** sha256("abc") is the standard's own example, ending in f20015ad. */
    @Test
    void theHashIsOverPrefixAndCounterInLowercaseHex() {
        assertTrue(Hashcash.verify("abc", "a", "f20015ad"));
        assertFalse(Hashcash.verify("abc", "a", "F20015AD"));
        assertFalse(Hashcash.verify("abc", "b", "f20015ad"), "another prefix");
        assertFalse(Hashcash.verify(null, "a", "0"));
        assertFalse(Hashcash.verify("a" + "0".repeat(256), "a", ""), "past 256 bytes");
        assertFalse(Hashcash.verify("a" + "é".repeat(200), "a", ""), "bytes, not characters");
    }

    @Test
    void aChallengeIsGoodUntilItExpires() {
        Hashcash.Challenge c = new Hashcash.Challenge("i", "example.com", "8", 1000);
        String solution = "example.com" + solve("example.com", "8");
        assertTrue(c.solvedBy(solution, 999));
        assertFalse(c.solvedBy(solution, 1000));
    }
}
