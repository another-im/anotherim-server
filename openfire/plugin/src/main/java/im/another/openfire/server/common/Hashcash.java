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

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.util.HexFormat;

/**
 * The proof of work of registrations and guests, ejabberd's captcha_pow: a label of N hex digits, solved by a text
 * that starts with the prefix, is at most 256 bytes and whose SHA-256 in lowercase hex ends with the label.
 */
public final class Hashcash {
    /** How long a challenge may be answered, ejabberd's CAPTCHA_LIFETIME. */
    public static final long LIFETIME_MS = 120_000;
    public static final int MAX_DIGITS = 16;

    private static final SecureRandom RANDOM = new SecureRandom();

    private Hashcash() {
    }

    /** A challenge given to one stream, for one answer until expiresAt (System.nanoTime based, in ms). */
    public record Challenge(String id, String prefix, String label, long expiresAt) {
        public boolean solvedBy(String solution, long now) {
            return now < expiresAt && verify(solution, prefix, label);
        }
    }

    public static long now() {
        return System.nanoTime() / 1_000_000;
    }

    public static int digits(int configured) {
        return Math.max(0, Math.min(MAX_DIGITS, configured));
    }

    public static String randomHex(int bytes) {
        byte[] b = new byte[bytes];
        RANDOM.nextBytes(b);
        return HexFormat.of().formatHex(b);
    }

    /** N random hex digits, the first 8 or more. */
    public static String label(int digits) {
        byte[] b = new byte[(digits + 1) / 2];
        RANDOM.nextBytes(b);
        b[0] |= (byte) 0x80;
        return HexFormat.of().formatHex(b).substring(0, digits);
    }

    public static boolean verify(String solution, String prefix, String label) {
        if (solution == null || !solution.startsWith(prefix) || solution.length() > 256) {
            return false;
        }
        byte[] bytes = solution.getBytes(StandardCharsets.UTF_8);
        return bytes.length <= 256 && HexFormat.of().formatHex(sha256(bytes)).endsWith(label);
    }

    public static byte[] sha256(byte[] data) {
        try {
            return MessageDigest.getInstance("SHA-256").digest(data);
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}
