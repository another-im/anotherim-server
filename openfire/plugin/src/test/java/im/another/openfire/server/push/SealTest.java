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

import org.junit.jupiter.api.Test;

import java.nio.charset.StandardCharsets;
import java.security.InvalidKeyException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.PrivateKey;
import java.security.spec.PKCS8EncodedKeySpec;
import java.util.Arrays;
import java.util.HexFormat;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The vectors of prosody/mod_apush/test/test_seal.lua: the three implementations seal alike. */
class SealTest {
    private static final HexFormat HEX = HexFormat.of();
    private static final String PLAIN = "{\"v\":2,\"kind\":\"message\",\"account\":\"ann@example.org\","
        + "\"chat\":\"bob@example.org\",\"name\":\"Bob\",\"count\":3}";

    static PrivateKey privateKey(byte[] raw) throws Exception {
        return KeyFactory.getInstance("X25519").generatePrivate(
            new PKCS8EncodedKeySpec(HEX.parseHex("302e020100300506032b656e04220420" + HEX.formatHex(raw))));
    }

    private static byte[] range(int from, int n) {
        byte[] b = new byte[n];
        for (int i = 0; i < n; i++) {
            b[i] = (byte) (from + i);
        }
        return b;
    }

    static KeyPair pair(byte[] raw) throws Exception {
        byte[] base = new byte[32];
        base[0] = 9;
        PrivateKey key = privateKey(raw);
        return new KeyPair(Seal.publicKey(Seal.agree(key, base)), key);
    }

    @Test
    void x25519AsRfc7748HasIt() throws Exception {
        assertEquals("c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552", HEX.formatHex(Seal.agree(
            privateKey(HEX.parseHex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4")),
            HEX.parseHex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c"))));
    }

    @Test
    void theBoxIsByteForByteWhatTheOtherTwoServersAndPythonMake() throws Exception {
        KeyPair device = pair(range(1, 32));
        assertEquals("07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c",
            HEX.formatHex(Seal.raw(device.getPublic())));
        byte[] box = Seal.seal(Seal.raw(device.getPublic()), pair(range(101, 32)), range(200, 12),
            PLAIN.getBytes(StandardCharsets.UTF_8));
        assertEquals("015714769d116bf76436ae74bc793d2c30ad1903c59ac5273805c7e2698b410c36c8c9cacbcccdcecfd0d1d2d32cf5b59b"
            + "13d5ddd1f91929a41653c9c0f8f31d82ed323767e944816123d9db8f41b8b0c52ad9d680a11c2ee47a74f0fc7923bc13da454965"
            + "907967413b3f6f4bd0c6801721c8de8c1bc64a1b8518493fea7f86d476025b74786a83482298436780d2411ac08b3f7aab5c1749"
            + "3eea1630d730eda1", HEX.formatHex(box));
    }

    @Test
    void aRandomBoxOpensAndATamperedOneDoesNot() throws Exception {
        KeyPair device = pair(range(1, 32));
        byte[] plain = PLAIN.getBytes(StandardCharsets.UTF_8);
        byte[] box = Seal.seal(Seal.raw(device.getPublic()), plain);
        assertEquals(plain.length + Seal.OVERHEAD, box.length);
        assertArrayEquals(plain, Fakes.open(device.getPrivate(), box));
        assertFalse(Arrays.equals(box, Seal.seal(Seal.raw(device.getPublic()), plain)));
        box[70] ^= 1;
        assertThrows(Exception.class, () -> Fakes.open(device.getPrivate(), box));
    }

    @Test
    void aKeyOfLowOrderIsKnownItsTopBitSetOrNot() throws Exception {
        for (String h : new String[] {"00" + "00".repeat(31), "01" + "00".repeat(31),
            "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
            "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
            "ec" + "ff".repeat(30) + "7f", "ed" + "ff".repeat(30) + "7f", "ee" + "ff".repeat(30) + "7f"}) {
            byte[] point = HEX.parseHex(h);
            assertTrue(Seal.isLowOrder(point), h);
            point[31] |= (byte) 0x80;
            assertTrue(Seal.isLowOrder(point), h + " with its top bit");
            assertThrows(InvalidKeyException.class, () -> Seal.seal(point, new byte[1]));
        }
        assertFalse(Seal.isLowOrder(Seal.raw(pair(range(1, 32)).getPublic())));
    }

    @Test
    void theCollapseTagIsTheChatsAndSaysNothing() throws Exception {
        byte[] secret = range(7, 32);
        String tag = Seal.collapse(secret, "ann@example.com", "bob@example.com");
        assertEquals(22, tag.length());
        assertTrue(tag.matches("[A-Za-z0-9_-]+"));
        assertEquals(tag, Seal.collapse(secret, "ann@example.com", "bob@example.com"));
        assertNotEquals(tag, Seal.collapse(secret, "ann@example.com", "carol@example.com"));
        assertNotEquals(tag, Seal.collapse(secret, "eve@example.com", "bob@example.com"));
        assertNotEquals(tag, Seal.collapse(secret, "ann@example.combob", "@example.com"));
        assertNotEquals(tag, Seal.collapse(range(8, 32), "ann@example.com", "bob@example.com"));
    }
}
