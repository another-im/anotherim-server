import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.spec.NamedParameterSpec;
import java.security.spec.XECPrivateKeySpec;
import java.security.spec.XECPublicKeySpec;
import java.util.Arrays;
import java.util.Base64;
import java.util.HexFormat;
import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** Opens apush-v2 envelopes as the device does, for tests/openfire.sh: java openfire-open.java PRIVATE_KEY_HEX,
 *  the envelopes (base64) one a line on stdin; each summary's JSON on a line of its own, or "unopened". */
class Open {
    static byte[] hmac(byte[] key, byte[] text) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        return mac.doFinal(text);
    }

    static String open(byte[] key, byte[] box) throws Exception {
        byte[] their = Arrays.copyOfRange(box, 1, 33), info = "apush-v2".getBytes(StandardCharsets.US_ASCII);
        for (int i = 0; i < 16; i++) { byte b = their[i]; their[i] = their[31 - i]; their[31 - i] = b; }
        their[0] &= 0x7f;
        KeyFactory keys = KeyFactory.getInstance("X25519");
        KeyAgreement agree = KeyAgreement.getInstance("X25519");
        agree.init(keys.generatePrivate(new XECPrivateKeySpec(NamedParameterSpec.X25519, key)));
        agree.doPhase(keys.generatePublic(new XECPublicKeySpec(NamedParameterSpec.X25519, new BigInteger(1, their))), true);
        byte[] secret = hmac(hmac(new byte[32], agree.generateSecret()), "apush-v2\1".getBytes(StandardCharsets.US_ASCII));
        Cipher aes = Cipher.getInstance("AES/GCM/NoPadding");
        aes.init(Cipher.DECRYPT_MODE, new SecretKeySpec(secret, "AES"), new GCMParameterSpec(128, box, 33, 12));
        aes.updateAAD(info);
        byte[] first = aes.update(box, 61, box.length - 61), last = aes.doFinal(box, 45, 16);
        return new String(first == null ? new byte[0] : first, StandardCharsets.UTF_8) + new String(last, StandardCharsets.UTF_8);
    }

    public static void main(String[] args) throws Exception {
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
        for (String line; (line = in.readLine()) != null; ) {
            try {
                System.out.println(open(HexFormat.of().parseHex(args[0]), Base64.getDecoder().decode(line)));
            } catch (Exception e) {
                System.out.println("unopened");
            }
        }
    }
}
