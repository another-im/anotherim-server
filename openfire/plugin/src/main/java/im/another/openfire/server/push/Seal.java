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

import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.InvalidKeyException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.SecureRandom;
import java.security.spec.X509EncodedKeySpec;
import java.util.Arrays;
import java.util.Base64;
import java.util.HexFormat;

/**
 * The summary sealed to the device's key, as ejabberd's and Prosody's
 * mod_apush seal it: 1 || ephemeral X25519 key (32) || nonce (12) ||
 * AES-256-GCM tag (16) || ciphertext, the key HKDF-SHA256 of the shared
 * secret with a zero salt and "apush-v2", which is the associated data too.
 */
final class Seal {
    /** What a box adds to the plaintext. */
    static final int OVERHEAD = 1 + 32 + 12 + 16;

    private static final byte[] INFO = "apush-v2".getBytes(StandardCharsets.US_ASCII);
    /** SubjectPublicKeyInfo of an X25519 key, up to the key itself. */
    private static final byte[] SPKI = HexFormat.of().parseHex("302a300506032b656e032100");
    private static final SecureRandom RANDOM = new SecureRandom();

    private Seal() {
    }

    static byte[] seal(byte[] deviceKey, byte[] plain) throws GeneralSecurityException {
        byte[] nonce = new byte[12];
        RANDOM.nextBytes(nonce);
        return seal(deviceKey, KeyPairGenerator.getInstance("X25519").generateKeyPair(), nonce, plain);
    }

    static byte[] seal(byte[] deviceKey, KeyPair ephemeral, byte[] nonce, byte[] plain) throws GeneralSecurityException {
        byte[] key = derive(agree(ephemeral.getPrivate(), deviceKey));
        Cipher gcm = Cipher.getInstance("AES/GCM/NoPadding");
        gcm.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
        gcm.updateAAD(INFO);
        byte[] sealed = gcm.doFinal(plain); // ciphertext || tag
        ByteArrayOutputStream box = new ByteArrayOutputStream(OVERHEAD + plain.length);
        box.write(1);
        box.writeBytes(raw(ephemeral.getPublic()));
        box.writeBytes(nonce);
        box.write(sealed, plain.length, 16);
        box.write(sealed, 0, plain.length);
        return box.toByteArray();
    }

    /** X25519. A public key of low order, whose secret would be zeros, is refused by the JDK. */
    static byte[] agree(PrivateKey ours, byte[] theirs) throws GeneralSecurityException {
        KeyAgreement agreement = KeyAgreement.getInstance("X25519");
        agreement.init(ours);
        agreement.doPhase(publicKey(theirs), true);
        return agreement.generateSecret();
    }

    static byte[] derive(byte[] secret) throws GeneralSecurityException {
        byte[] prk = hmac(new byte[32], secret);
        byte[] info = Arrays.copyOf(INFO, INFO.length + 1);
        info[INFO.length] = 1;
        return hmac(prk, info);
    }

    static byte[] hmac(byte[] key, byte[] data) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        return mac.doFinal(data);
    }

    static byte[] raw(PublicKey key) {
        byte[] encoded = key.getEncoded();
        return Arrays.copyOfRange(encoded, encoded.length - 32, encoded.length);
    }

    static PublicKey publicKey(byte[] raw) throws GeneralSecurityException {
        byte[] spki = Arrays.copyOf(SPKI, SPKI.length + 32);
        System.arraycopy(raw, 0, spki, SPKI.length, 32);
        return KeyFactory.getInstance("X25519").generatePublic(new X509EncodedKeySpec(spki));
    }

    /** Whether a device's key is a point of low order: a box sealed to one opens for anyone. */
    static boolean isLowOrder(byte[] raw) throws GeneralSecurityException {
        try {
            byte[] secret = agree(KeyPairGenerator.getInstance("X25519").generateKeyPair().getPrivate(), raw);
            return Arrays.equals(secret, new byte[32]);
        } catch (InvalidKeyException | IllegalStateException e) {
            return true;
        }
    }

    /** The chat's collapse tag: the same for the account's chat, saying nothing of either. */
    static String collapse(byte[] secret, String account, String chat) throws GeneralSecurityException {
        byte[] tag = hmac(secret, (account + "\0" + chat).getBytes(StandardCharsets.UTF_8));
        return Base64.getUrlEncoder().withoutPadding().encodeToString(Arrays.copyOf(tag, 16));
    }
}
