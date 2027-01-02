import java.io.IOException;
import java.io.InputStream;
import java.io.Reader;
import java.io.StringReader;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.SecureRandom;
import java.security.Signature;
import java.security.cert.Certificate;
import java.security.cert.CertificateException;
import java.security.cert.X509Certificate;
import java.security.spec.PKCS8EncodedKeySpec;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.Base64;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipFile;
import javax.crypto.Mac;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;
import javax.crypto.spec.SecretKeySpec;
import org.bouncycastle.asn1.pkcs.PrivateKeyInfo;
import org.bouncycastle.cert.X509CertificateHolder;
import org.bouncycastle.cert.jcajce.JcaX509CertificateConverter;
import org.bouncycastle.openssl.PEMKeyPair;
import org.bouncycastle.openssl.PEMParser;
import org.jivesoftware.util.Obfuscator;

/**
 * What stands between the container's environment and Openfire, which reads
 * none of it: run by entrypoint.sh with Openfire's libraries.
 *
 *   Setup          before every start: the keystore from /certs, then, once
 *                  PostgreSQL answers, Openfire's tables and the account admin
 *                  (the first start alone), the settings of
 *                  openfire.properties, the components' and the TURN server's
 *                  rows, conf/openfire.xml and conf/security.xml. No wizard,
 *                  and no moment with Openfire's default password.
 *   Setup certs    the keystore alone, made anew when /certs changed
 *   Setup check    nothing: is there a certificate with its key in /certs
 *   Setup tombstones   openfirectl's: the deleted accounts' names our plugin
 *                  keeps
 *   Setup invite   openfirectl's: a link with which one person makes an
 *                  account, the server's own invitation (our plugin's
 *                  Invites.java keeps and checks them)
 */
public class Setup {
    static final Path HOME = Path.of(System.getProperty("openfireHome", "/opt/openfire"));
    static final Path CERTS = Path.of("/certs");
    static final Map<String, String> env = new HashMap<>(System.getenv());

    public static void main(String[] args) throws Exception {
        String only = args.length > 0 ? args[0] : "";
        if (only.equals("tombstones")) {
            tombstones();
            return;
        }
        if (only.equals("invite")) {
            invite();
            return;
        }
        for (int n = 0; !keystore(!only.equals("check")); n++) {
            if (!only.isEmpty()) System.exit(1);
            if (n % 30 == 0) say("waiting for a certificate with its key in /certs/*.pem");
            Thread.sleep(1000);
        }
        if (!only.isEmpty()) return;
        boolean own = env.containsKey("ADMIN_NAME");
        derive();
        try (Connection db = database()) {
            db.setAutoCommit(false);
            boolean first = version(db, "openfire") < 0;
            if (first) firstStart(db);
            itemIds(db);
            settings(db);
            quota(db);
            // made by make setup: the administrator's password is his own, and only the first start gives admin one,
            // which nobody knows, in place of Openfire's default
            if (!own) password(db, "admin", need("ADMIN_PASSWORD"));
            else if (first) password(db, "admin", new java.math.BigInteger(256, new SecureRandom()).toString(36));
            rooms(db);
            components(db);
            turn(db);
            db.commit();
        }
        conf();
    }

    static void say(String what) {
        System.err.println("setup: " + what);
    }

    static String need(String name) {
        String v = env.get(name);
        if (v == null || v.isEmpty()) throw new IllegalStateException(name + " is not in the environment");
        return v;
    }

    /** The names openfire.properties uses beside the environment's own. */
    static void derive() {
        String domain = need("XMPP_DOMAIN");
        env.putIfAbsent("RESERVED_NAMES", "");
        env.putIfAbsent("ADMIN_NAME", "admin");
        // who may register (make env: REGISTRATION and its ways, CAPTCHA_*); a state from before them: as it was
        String registration = env.getOrDefault("REGISTRATION", "restricted");
        env.put("REGISTER_BY", registration.equals("restricted") ? env.getOrDefault("REGISTRATION_VIA", "invite captcha") : registration);
        for (String name : List.of("REGISTRATION_LAN", "REGISTRATION_NOT_LAN", "REGISTRATION_OWN")) env.putIfAbsent(name, "");
        env.putIfAbsent("REGISTRATION_INTERVAL", env.getOrDefault("REGISTRATION_TIMEOUT", "600"));
        env.putIfAbsent("CAPTCHA_DIFFICULTY", env.getOrDefault("POW_DIFFICULTY", "6"));
        // the guests' proof of work goes by a number of its own: CAPTCHA_ENABLED=0 is not for them
        env.putIfAbsent("GUESTS_DIFFICULTY", env.getOrDefault("ANONYMOUS_POW", "auto"));
        if (env.get("GUESTS_DIFFICULTY").equals("auto")) env.put("GUESTS_DIFFICULTY", env.get("CAPTCHA_DIFFICULTY"));
        if ("0".equals(env.get("CAPTCHA_ENABLED"))) env.put("CAPTCHA_DIFFICULTY", "0");
        env.put("CAPTCHA_IMAGE", Boolean.toString("image".equals(env.get("CAPTCHA_ENABLED"))));
        env.put("INVITES_USERS", Boolean.toString(!"0".equals(env.get("INVITES_ENABLED"))));
        env.putIfAbsent("SIGN_IN_HOSTS", "");
        env.putIfAbsent("UPLOAD_QUOTA", "1073741824");
        env.putIfAbsent("UPLOAD_DELETE", "true");
        env.put("DOWNLOADS", Boolean.toString(!"s3".equals(env.get("UPLOAD_STORE"))));
        boolean mux = "1".equals(env.get("MUX"));
        // the rooms' guests (make env: GUESTS_ENABLED; a state from before it: with MUX). No anonymous login without the
        // plugin that fences them, which turns it on itself (openfire.properties)
        boolean wanted = "1".equals(env.getOrDefault("GUESTS_ENABLED", mux ? "1" : "0"));
        boolean guests = wanted && Files.exists(HOME.resolve("plugins/anotherim.jar"));
        if (wanted && !guests) say("the image has no plugin of ours: the rooms take no guests");
        env.put("GUESTS", Boolean.toString(guests));
        String apushd = env.getOrDefault("APUSHD", "1");
        if (!apushd.equals("0") && !apushd.equals("1")) throw new IllegalStateException("APUSHD is 0 or 1, not '" + apushd + "'");
        env.put("PLAIN_PUSH", Boolean.toString(apushd.equals("0")));
        boolean sso = "1".equals(env.get("SSO"));
        env.put("SSO_ADMIN", sso ? ",sso." + domain : "");
        env.put("CHANGE_PASSWORD", Boolean.toString(!sso));
        env.put("GUEST_MECH", guests ? ",ANONYMOUS" : "");
        env.put("GUEST_SERVICES", "conference." + domain + (mux && !roomsAreMux() ? ",mux." + domain : ""));
        URI url = URI.create(need("UPLOAD_URL"));
        boolean plain = url.getScheme().equals("http");
        env.put("UPLOAD_SCHEME", url.getScheme());
        env.put("UPLOAD_HOST", url.getHost());
        env.put("UPLOAD_PORT", Integer.toString(url.getPort() > 0 ? url.getPort() : plain ? 80 : 443));
        env.put("UPLOAD_PATH", url.getPath().replaceAll("/+$", ""));
    }

    /** ROOMS=mux: the group rooms are conference.<domain> in place of Openfire's own (ROOMS=muc, the default). */
    static boolean roomsAreMux() {
        String rooms = env.getOrDefault("ROOMS", "");
        if (!List.of("", "muc", "mux").contains(rooms)) throw new IllegalStateException("ROOMS is muc or mux, not '" + rooms + "'");
        if (rooms.equals("mux") && !"1".equals(env.get("MUX"))) throw new IllegalStateException("ROOMS=mux needs MUX=1");
        return rooms.equals("mux");
    }

    // ---- the database

    static String jdbcUrl() {
        String host = need("SQL_HOST");
        return "jdbc:postgresql://" + (host.contains(":") ? "[" + host + "]" : host) + ":" + need("SQL_PORT") + "/"
            + need("SQL_DATABASE") + "?sslmode=" + ("1".equals(env.get("SQL_SSL")) ? "require" : "prefer");
    }

    static Connection database() throws Exception {
        for (int n = 0; ; n++) {
            try {
                return DriverManager.getConnection(jdbcUrl(), need("SQL_USER"), need("SQL_PASSWORD"));
            } catch (SQLException e) {
                if (n % 30 == 0) say("waiting for PostgreSQL at " + need("SQL_HOST") + ":" + need("SQL_PORT") + ": " + e.getMessage());
                Thread.sleep(1000);
            }
        }
    }

    /** The version of the schema NAME, or -1 when there is none. */
    static int version(Connection db, String name) throws SQLException {
        try (Statement s = db.createStatement();
             ResultSet r = s.executeQuery("SELECT to_regclass('ofversion') IS NOT NULL")) {
            r.next();
            if (!r.getBoolean(1)) return -1;
        }
        try (PreparedStatement s = db.prepareStatement("SELECT version FROM ofVersion WHERE name = ?")) {
            s.setString(1, name);
            try (ResultSet r = s.executeQuery()) {
                return r.next() ? r.getInt(1) : -1;
            }
        }
    }

    static void tombstones() throws Exception {
        try (Connection db = database()) {
            try (Statement s = db.createStatement(); ResultSet r = s.executeQuery("SELECT username FROM anotherim_tombstones ORDER BY username")) {
                while (r.next()) System.out.println(r.getString(1));
            }
        }
    }

    /** A row as Invites.create writes it, with no inviter: 192 random bits, the table holds their SHA-256; good for five days. */
    static void invite() throws Exception {
        byte[] random = new byte[24];
        new SecureRandom().nextBytes(random);
        String token = HexFormat.of().formatHex(random);
        byte[] hash = MessageDigest.getInstance("SHA-256").digest(token.getBytes(StandardCharsets.UTF_8));
        long now = System.currentTimeMillis() / 1000;
        try (Connection db = database()) {
            run(db, "INSERT INTO anotherim_invites (token_hash, kind, created_at, expires_at) VALUES (?, 'ACCOUNT', ?, ?)",
                HexFormat.of().formatHex(hash), now, now + 5 * 86400);
        }
        System.out.println("xmpp:" + need("XMPP_DOMAIN") + "?register;preauth=" + token);
    }

    static int run(Connection db, String sql, Object... args) throws SQLException {
        try (PreparedStatement s = db.prepareStatement(sql)) {
            for (int i = 0; i < args.length; i++) s.setObject(i + 1, args[i]);
            return s.executeUpdate();
        }
    }

    static void script(Connection db, String sql) throws SQLException {
        try (Statement s = db.createStatement()) {
            s.execute(sql);
        }
    }

    /** Openfire's schema, in one transaction with admin's own password in place of the schema's. */
    static void firstStart(Connection db) throws Exception {
        say("a new database: Openfire's tables and the account admin");
        script(db, Files.readString(HOME.resolve("resources/database/openfire_postgresql.sql")));
        String now = String.format("%015d", System.currentTimeMillis());
        run(db, "UPDATE ofUser SET plainPassword = NULL, encryptedPassword = NULL, email = ?, creationDate = ?, modificationDate = ? "
            + "WHERE username = 'admin'", "admin@" + need("XMPP_DOMAIN"), now, now);
    }

    /**
     * A bookmark's item is named by the room's address, which may be longer than the 100 characters Openfire keeps: 600 here,
     * and the property beside it (openfire.properties). Not the 3071 bytes an address may have: a row of the index holds
     * about 2700. PostgreSQL widens a column without touching its rows; an older image works with the wider one.
     */
    static void itemIds(Connection db) throws SQLException {
        try (Statement s = db.createStatement(); ResultSet r = s.executeQuery("SELECT atttypmod - 4 FROM pg_attribute "
                + "WHERE attrelid = 'ofPubsubItem'::regclass AND attname = 'id'")) {
            if (!r.next() || r.getInt(1) >= 600 || r.getInt(1) < 0) return;
        }
        // waits for whatever holds the table, a running pg_dump for one
        say("the names of personal nodes' items get 600 characters; this waits while a backup of the database runs");
        script(db, "ALTER TABLE ofPubsubItem ALTER COLUMN id TYPE VARCHAR(600)");
    }

    static void settings(Connection db) throws Exception {
        boolean muc = false;
        Pattern name = Pattern.compile("\\$\\{([A-Z_]+)}");
        for (String line : Files.readAllLines(Path.of(System.getProperty("setup.properties", "/opt/setup/openfire.properties")))) {
            line = line.strip();
            if (line.isEmpty() || line.startsWith("#")) continue;
            if (line.equals("[muc]")) { muc = true; continue; }
            String[] kv = line.split("\\s*=\\s*", 2);
            if (kv.length != 2) throw new IllegalStateException("openfire.properties: not NAME = VALUE: " + line);
            Matcher m = name.matcher(kv[1]);
            String value = m.replaceAll(r -> {
                String v = env.get(r.group(1));
                if (v == null) throw new IllegalStateException(r.group(1) + " is not in the environment");
                return Matcher.quoteReplacement(v);
            });
            if (muc) {
                run(db, "DELETE FROM ofMucServiceProp WHERE serviceID = 1 AND name = ?", kv[0]);
                if (!value.isEmpty()) run(db, "INSERT INTO ofMucServiceProp (serviceID, name, propValue) VALUES (1, ?, ?)", kv[0], value);
            } else {
                run(db, "DELETE FROM ofProperty WHERE name = ?", kv[0]);
                if (!value.isEmpty()) run(db, "INSERT INTO ofProperty (name, propValue, encrypted) VALUES (?, ?, 0)", kv[0], value);
            }
        }
    }

    /**
     * Our plugin's quota is off until its limit is set: MESSAGE_QUOTA (make env's), else 128 MiB where there is no number;
     * another one, or 0 for none, stays, since the quota deletes messages.
     */
    static void quota(Connection db) throws SQLException {
        String given = env.getOrDefault("MESSAGE_QUOTA", "");
        if (!given.isEmpty()) {
            run(db, "INSERT INTO ofProperty (name, propValue, encrypted) VALUES ('plugin.anotherim.quota.limit', ?, 0)"
                + " ON CONFLICT (name) DO UPDATE SET propValue = EXCLUDED.propValue", given);
        }
        run(db, "INSERT INTO ofProperty (name, propValue, encrypted) VALUES ('plugin.anotherim.quota.limit', '134217728', 0) ON CONFLICT (name) DO NOTHING");
    }

    /** The account's password, as the hashes Openfire logs in with; nothing when there is no such account. */
    static void password(Connection db, String user, String password) throws Exception {
        if (run(db, "UPDATE ofUser SET plainPassword = NULL, encryptedPassword = NULL WHERE username = ?", user) == 0) return;
        run(db, "DELETE FROM ofUserScram WHERE username = ?", user);
        for (String hash : new String[] {"SHA-1", "SHA-256", "SHA-512"}) {
            String hmac = "Hmac" + hash.replace("-", "");
            byte[] salt = new byte[24];
            new SecureRandom().nextBytes(salt);
            int iterations = 4096;
            // the password is env.sh's, ASCII: SASLprep and UTF-8 leave it as it is
            int bits = Mac.getInstance(hmac).getMacLength() * 8;
            byte[] salted = SecretKeyFactory.getInstance("PBKDF2With" + hmac)
                .generateSecret(new PBEKeySpec(password.toCharArray(), salt, iterations, bits)).getEncoded();
            byte[] stored = MessageDigest.getInstance(hash).digest(hmac(hmac, salted, "Client Key"));
            Base64.Encoder b64 = Base64.getEncoder();
            run(db, "INSERT INTO ofUserScram (username, mechanism, storedKey, serverKey, salt, iterations) VALUES (?, ?, ?, ?, ?, ?)",
                user, "SCRAM-" + hash, b64.encodeToString(stored), b64.encodeToString(hmac(hmac, salted, "Server Key")),
                b64.encodeToString(salt), iterations);
        }
    }

    static byte[] hmac(String algorithm, byte[] key, String text) throws Exception {
        Mac mac = Mac.getInstance(algorithm);
        mac.init(new SecretKeySpec(key, algorithm));
        return mac.doFinal(text.getBytes(StandardCharsets.US_ASCII));
    }

    /** Openfire's own room service, conference.<domain>: a row it reads at its start. Without the row there is none; its rooms stay in the database. */
    static void rooms(Connection db) throws SQLException {
        if (roomsAreMux()) run(db, "DELETE FROM ofMucService WHERE subdomain = 'conference'");
        else run(db, "INSERT INTO ofMucService (serviceID, subdomain, isHidden) VALUES (1, 'conference', 0) ON CONFLICT DO NOTHING");
    }

    /** push.<domain> always, mux. (conference. with ROOMS=mux), telegram., delta. with email., matrix. and sip. when they are on: who may connect, each with its secret. */
    static void components(Connection db) throws SQLException {
        Map<String, String> parts = new LinkedHashMap<>();
        parts.put("push", need("PUSH_SECRET"));
        boolean mux = "1".equals(env.get("MUX")), rooms = roomsAreMux();
        parts.put("mux", mux && !rooms ? need("MUX_SECRET") : null);
        parts.put("conference", rooms ? need("MUX_SECRET") : null);
        parts.put("telegram", "1".equals(env.get("TACKYGRAM")) ? need("TELEGRAM_SECRET") : null);
        parts.put("delta", "1".equals(env.get("DELTAGRAM")) ? need("DELTA_SECRET") : null);
        parts.put("email", "1".equals(env.get("DELTAGRAM")) ? env.get("EMAIL_SECRET") : null);
        parts.put("matrix", "1".equals(env.get("MATRIGRAM")) ? need("MATRIX_SECRET") : null);
        parts.put("sip", "1".equals(env.get("SIP")) ? need("SIP_SECRET") : null);
        parts.put("sso", "1".equals(env.get("SSO")) ? need("SSO_SECRET") : null);
        for (Map.Entry<String, String> p : parts.entrySet()) {
            run(db, "DELETE FROM ofExtComponentConf WHERE subdomain = ?", p.getKey());
            if (p.getValue() != null) {
                run(db, "INSERT INTO ofExtComponentConf (subdomain, wildcard, secret, permission) VALUES (?, 0, ?, 'allowed')",
                    p.getKey(), p.getValue());
            }
        }
        // The gateways act for the users (XEP-0356, the plugin privilege): their contacts and the rooms' bookmarks; for
        // Telegram also their messages from its own apps and the block list, for Delta Chat the
        // users' OpenPGP public keys (the key the gateway holds for somebody who has none in an app): the list, and each key in
        // a node named after it. By node, and not pubsub whole, which has everybody's OMEMO device lists too. Openfire
        // had no pubsub#send_last_published_item before patch 11 and refused a publish that asked for it. tackygram 0.6 takes that
        // refusal for a success and would lose its groups, so to it the bookmarks are not granted (TELEGRAM_BOOKMARKS, env.sh),
        // and its groups come as invitations. From 0.7 on it may raise that node's options where another app made it to keep
        // too few (pubsub#owner, the options of that one node alone). email. (deltagram's ordinary mail), matrix. (matrigram) and sip. (the telephone)
        // are components like any other and are granted nothing.
        grant(db, "telegram", parts, "roster both nopush; message outgoing; iq both urn:xmpp:blocking"
            + ("1".equals(env.get("TELEGRAM_BOOKMARKS")) ? "; iq both http://jabber.org/protocol/pubsub node urn:xmpp:bookmarks:1"
                + "; iq both http://jabber.org/protocol/pubsub#owner node urn:xmpp:bookmarks:1" : ""));
        grant(db, "delta", parts, "roster both nopush; "
            + "iq both http://jabber.org/protocol/pubsub node urn:xmpp:bookmarks:1 "
            + "urn:xmpp:openpgp:0:public-keys urn:xmpp:openpgp:0:public-keys:*");
    }

    static void grant(Connection db, String part, Map<String, String> parts, String what) throws SQLException {
        String name = "plugin.privilege.grant." + part + "." + need("XMPP_DOMAIN");
        run(db, "DELETE FROM ofProperty WHERE name = ?", name);
        if (parts.get(part) != null) run(db, "INSERT INTO ofProperty (name, propValue, encrypted) VALUES (?, ?, 0)", name, what);
    }

    /** XEP-0215: the TURN server beside, for the plugin externalservicediscovery, whose table is made here before it is loaded. */
    static void turn(Connection db) throws Exception {
        if (version(db, "externalservicediscovery") < 0) {
            try (ZipFile jar = new ZipFile(HOME.resolve("plugins/externalservicediscovery.jar").toFile());
                 InputStream sql = jar.getInputStream(jar.getEntry("database/externalservicediscovery_postgresql.sql"))) {
                script(db, new String(sql.readAllBytes(), StandardCharsets.UTF_8));
            }
        }
        // Setup's own rows are below zero; an operator's, made elsewhere, are counted from one
        run(db, "DELETE FROM ofExternalServices WHERE serviceID BETWEEN -4 AND -1");
        long id = -1;
        for (String type : new String[] {"stun", "turn"}) {
            for (String transport : new String[] {"udp", "tcp"}) {
                boolean turn = type.equals("turn");
                run(db, "INSERT INTO ofExternalServices (serviceID, host, port, restricted, transport, type, sharedSecret) VALUES (?, ?, 3478, ?, ?, ?, ?)",
                    id--, need("XMPP_DOMAIN"), turn, transport, type, turn ? need("TURN_SECRET") : null);
            }
        }
    }

    // ---- conf/

    static String xml(String s) {
        return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
    }

    static void conf() throws IOException {
        String pool = need("SQL_POOL");
        write(HOME.resolve("conf/openfire.xml"), """
            <?xml version="1.0" encoding="UTF-8"?>
            <!-- written by Setup before every start -->
            <jive>
              <setup>true</setup>
              <locale>en</locale>
              <fqdn>%s</fqdn>
              <adminConsole><interface>127.0.0.1</interface><port>9090</port><securePort>-1</securePort></adminConsole>
              <connectionProvider><className>org.jivesoftware.database.DefaultConnectionProvider</className></connectionProvider>
              <database><defaultProvider>
                <driver>org.postgresql.Driver</driver>
                <serverURL>%s</serverURL>
                <username>%s</username>
                <password>%s</password>
                <testSQL>select 1</testSQL>
                <testBeforeUse>true</testBeforeUse>
                <testAfterUse>false</testAfterUse>
                <minConnections>%d</minConnections>
                <maxConnections>%s</maxConnections>
                <connectionTimeout>1.0</connectionTimeout>
                <maxWaitTime>10000</maxWaitTime>
              </defaultProvider></database>
            </jive>
            """.formatted(xml(need("XMPP_DOMAIN")), xml(jdbcUrl()), xml(need("SQL_USER")), xml(need("SQL_PASSWORD")),
                Math.min(2, Integer.parseInt(pool)), pool));
        // the key of what Openfire keeps encrypted in the database: FAST's tokens, the rooms' occupant ids' key
        write(HOME.resolve("conf/security.xml"), """
            <?xml version="1.0" encoding="UTF-8"?>
            <!-- written by Setup before every start -->
            <security>
              <encrypt>
                <algorithm>AES</algorithm>
                <key><current>%s</current></key>
                <blowfish><kdf>pbkdf2</kdf></blowfish>
              </encrypt>
            </security>
            """.formatted(xml(new Obfuscator().obfuscate(need("PROPERTY_KEY")))));
    }

    static void write(Path file, String text) throws IOException {
        Files.deleteIfExists(file);
        Files.createFile(file, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")));
        Files.writeString(file, text);
    }

    // ---- the certificates

    /**
     * Every certificate of /certs/*.pem whose key is there too, in the same
     * file or another, with the chain that follows it, as Openfire's
     * keystore (with WRITE). False, and the keystore as it was, when there is none.
     */
    static boolean keystore(boolean write) throws Exception {
        List<List<X509Certificate>> chains = new ArrayList<>();
        List<PrivateKey> keys = new ArrayList<>();
        try (DirectoryStream<Path> files = Files.newDirectoryStream(CERTS, "*.pem")) {
            for (Path file : files) {
                try {
                    List<X509Certificate> chain = new ArrayList<>();
                    read(new StringReader(Files.readString(file)), chain, keys);
                    if (!chain.isEmpty()) chains.add(chain);
                } catch (IOException | RuntimeException e) {
                    say(file + ": not read: " + e.getClass().getSimpleName());
                }
            }
        }
        KeyStore store = KeyStore.getInstance("JKS");
        store.load(null, null);
        char[] password = "changeit".toCharArray();     // Openfire's default: the file's mode guards it
        for (List<X509Certificate> chain : chains) {
            for (PrivateKey key : keys) {
                if (!pair(chain.get(0).getPublicKey(), key)) continue;
                store.setKeyEntry("certificate-" + (store.size() + 1), key, password, chain.toArray(new Certificate[0]));
                break;
            }
        }
        if (store.size() == 0 || !write) return store.size() > 0;
        Path file = HOME.resolve("resources/security/keystore"), made = HOME.resolve("conf/keystore.new");
        Files.deleteIfExists(made);
        Files.createFile(made, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")));
        try (var out = Files.newOutputStream(made)) {
            store.store(out, password);
        }
        Files.move(made, file, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        return true;
    }

    static void read(Reader pem, List<X509Certificate> chain, List<PrivateKey> keys) throws IOException {
        try (PEMParser parser = new PEMParser(pem)) {
            for (Object o; (o = parser.readObject()) != null; ) {
                if (o instanceof X509CertificateHolder c) chain.add(new JcaX509CertificateConverter().getCertificate(c));
                else if (o instanceof PEMKeyPair k) keys.add(key(k.getPrivateKeyInfo()));
                else if (o instanceof PrivateKeyInfo k) keys.add(key(k));
            }
        } catch (CertificateException e) {
            throw new IOException(e);
        }
    }

    static PrivateKey key(PrivateKeyInfo info) throws IOException {
        for (String algorithm : new String[] {"EC", "RSA", "EdDSA"}) {
            try {
                return KeyFactory.getInstance(algorithm).generatePrivate(new PKCS8EncodedKeySpec(info.getEncoded()));
            } catch (GeneralSecurityException e) {
                // another algorithm's
            }
        }
        throw new IOException("a private key of an unknown algorithm");
    }

    static boolean pair(PublicKey certificate, PrivateKey key) {
        if (!certificate.getAlgorithm().equals(key.getAlgorithm())) return false;
        try {
            String algorithm = switch (key.getAlgorithm()) {
                case "RSA" -> "SHA256withRSA";
                case "EC" -> "SHA256withECDSA";
                default -> key.getAlgorithm();
            };
            byte[] text = {1, 2, 3};
            Signature s = Signature.getInstance(algorithm);
            s.initSign(key);
            s.update(text);
            byte[] signature = s.sign();
            s.initVerify(certificate);
            s.update(text);
            return s.verify(signature);
        } catch (GeneralSecurityException e) {
            return false;
        }
    }
}
