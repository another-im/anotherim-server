/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.json.JSONObject;

import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import java.nio.charset.StandardCharsets;
import java.security.KeyPair;
import java.security.PrivateKey;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** ann@example.com, her devices, and the server around a Decider, a stub with a clock. */
final class Fakes implements Server, Store {
    static final String ANN = "ann@example.com";
    static final String ROOM = "talk@conference.example.com";
    static final String MUX_ROOM = "proj@mux.elsewhere.example";
    static final String PUSH = "push.example.com";
    static final long START = 1_700_000_000_000L;
    static final KeyPair DEVICE;

    static {
        try {
            byte[] key = new byte[32];
            Arrays.fill(key, (byte) 1);
            DEVICE = SealTest.pair(key);
        } catch (Exception e) {
            throw new AssertionError(e);
        }
    }

    /** A push as its App Server got it. */
    record Push(String node, JSONObject summary, Map<String, String> fields, boolean told, String xml) {
        String kind() {
            return summary == null ? "contentless" : summary.getString("kind");
        }
    }

    /** The computer's clock; what the decisions go by is now(). */
    long now = START;
    private final Clock clock = new Clock(() -> now);
    final Map<String, Device> devices = new HashMap<>();
    final Map<String, String> roster = new HashMap<>();
    final Map<String, String> bookmarks = new HashMap<>();
    final Map<String, List<String>> occupants = new HashMap<>();
    final Set<String> blocked = new HashSet<>();
    /** Her bookmarks where they are not to be entered by themselves. */
    final Map<String, Bookmark> marks = new HashMap<>();
    /** The rooms of this server's she is shut out of, and who is in them: "ann/phone". */
    final Set<String> shut = new HashSet<>();
    final Map<String, Set<String>> present = new HashMap<>();
    /** What fails: a node's push, or a room's question who is in it. */
    final Set<String> broken = new HashSet<>();
    final Occupants told = new Occupants();
    final List<String> unseated = new ArrayList<>();
    /** What was asked that may ask the database. */
    final List<String> queries = new ArrayList<>();
    final Set<String> away = new HashSet<>();
    final Set<String> held = new HashSet<>();
    final List<Push> pushes = new ArrayList<>();
    private List<Registration> kept = List.of();
    final Decider decider = new Decider(this, this);

    // ---- the server ---------------------------------------------------------

    @Override
    public long now() {
        return clock.now();
    }

    @Override
    public long wall() {
        return now;
    }

    @Override
    public String domain() {
        return "example.com";
    }

    @Override
    public Device device(String username, String resource) {
        return devices.getOrDefault(resource, Device.NONE);
    }

    @Override
    public String rosterName(String username, String contact) {
        return roster.get(contact);
    }

    @Override
    public String bookmarkName(String username, String room) {
        return bookmarks.get(room);
    }

    @Override
    public boolean isBookmarked(String username, String room) {
        return bookmarks.containsKey(room);
    }

    @Override
    public Bookmark bookmark(String username, String room) {
        queries.add("bookmark");
        return marks.getOrDefault(room, Bookmark.ENTERED);
    }

    @Override
    public boolean letsIn(String username, String room) {
        if (broken.contains(room)) {
            throw new IllegalStateException("a test's");
        }
        return !shut.contains(room);
    }

    @Override
    public Set<String> present(String room) {
        return room.endsWith("@conference.example.com") ? present.getOrDefault(room, Set.of()) : null;
    }

    @Override
    public void seat(String username, String resource) {
    }

    @Override
    public void unseat(String username, String room) {
        unseated.add(username + " " + room);
    }

    @Override
    public boolean blocksAnybody(String username) {
        queries.add("blocks");
        return !blocked.isEmpty();
    }

    @Override
    public Set<String> ownNicks(String room, String username) {
        return told.nicks(room, username, now());
    }

    @Override
    public String occupantId(String room, String username) {
        return room.equals(ROOM) ? "occupant-" + username : told.occupantId(room, username, now());
    }

    @Override
    public List<String> occupants(String room) {
        return occupants.get(room);
    }

    @Override
    public boolean isBlocked(String username, String from, boolean presence) {
        return blocked.contains(Jids.key(from));
    }

    @Override
    public boolean isAway(String serviceDomain) {
        return away.contains(serviceDomain);
    }

    @Override
    public boolean isComponent(String domain) {
        return domain.equals("other.example.com");
    }

    @Override
    public byte[] collapseSecret() {
        return new byte[32];
    }

    @Override
    public void publish(Registration r, Element form, boolean told) {
        if (broken.contains(r.node)) {
            throw new IllegalStateException("a test's");
        }
        Map<String, String> fields = new HashMap<>();
        if (form != null) {
            form.elements("field").forEach(f -> fields.put(f.attributeValue("var"), f.elementText("value")));
        }
        JSONObject summary = null;
        if (fields.containsKey("apushEncrypted")) {
            try {
                summary = new JSONObject(new String(open(DEVICE.getPrivate(),
                    Base64.getDecoder().decode(fields.get("apushEncrypted"))), StandardCharsets.UTF_8));
            } catch (Exception e) {
                throw new AssertionError(e);
            }
        }
        pushes.add(new Push(r.node, summary, fields, told, form == null ? "" : form.asXML()));
    }

    @Override
    public void registered(String username, String resource, boolean has) {
        if (has) {
            held.add(resource);
        } else {
            held.remove(resource);
        }
    }

    // ---- the store ----------------------------------------------------------

    @Override
    public List<Registration> of(String username) {
        return username.equals("ann") ? kept : List.of();
    }

    @Override
    public boolean put(Registration r) {
        List<Registration> all = new ArrayList<>(kept);
        all.removeIf(o -> o.id.equals(r.id));
        all.add(r);
        kept = List.copyOf(all);
        return true;
    }

    @Override
    public void delete(Registration r) {
        kept = kept.stream().filter(o -> !o.id.equals(r.id)).toList();
    }

    List<String> nodes() {
        return kept.stream().map(r -> r.node).sorted().toList();
    }

    // ---- what is done -------------------------------------------------------

    /** The device's side of the seal. */
    static byte[] open(PrivateKey device, byte[] box) throws Exception {
        byte[] key = Seal.derive(Seal.agree(device, Arrays.copyOfRange(box, 1, 33)));
        Cipher gcm = Cipher.getInstance("AES/GCM/NoPadding");
        gcm.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"),
            new GCMParameterSpec(128, Arrays.copyOfRange(box, 33, 45)));
        gcm.updateAAD("apush-v2".getBytes(StandardCharsets.US_ASCII));
        gcm.update(Arrays.copyOfRange(box, 61, box.length));
        return gcm.doFinal(Arrays.copyOfRange(box, 45, 61));
    }

    static String deviceKey() {
        return Base64.getEncoder().encodeToString(Seal.raw(DEVICE.getPublic()));
    }

    /** An enable's form: "var=value" each. */
    static Element form(String... fields) {
        Element x = parse("<x xmlns='jabber:x:data' type='submit'/>");
        for (String f : fields) {
            int eq = f.indexOf('=');
            x.addElement("field").addAttribute("var", f.substring(0, eq)).addElement("value").setText(f.substring(eq + 1));
        }
        return x;
    }

    /** A registration of ann's with a key and these fields. */
    static Registration reg(String... fields) {
        try {
            Element form = form(fields);
            form.add(form("apushEncryptionPublicKey=" + deviceKey()).element("field").createCopy());
            return Registration.of("ann", PUSH, "tok", "phone", form, START, START);
        } catch (Registration.Refused e) {
            throw new AssertionError(e);
        }
    }

    /** ann's device enables push at the node, with a key and these fields; it is not connected afterwards. */
    void enable(String resource, String node, String... fields) {
        Element form = form(fields);
        form.add(form("apushEncryptionPublicKey=" + deviceKey()).element("field").createCopy());
        String refused = decider.enable("ann", resource, PUSH, node, form);
        if (refused != null) {
            throw new AssertionError(refused);
        }
    }

    static Element parse(String xml) {
        try {
            return DocumentHelper.parseText(xml).getRootElement();
        } catch (Exception e) {
            throw new AssertionError(e);
        }
    }

    private int ids;

    static Element stanza(String from, String to, String type, String id, String inner) {
        return parse("<message xmlns='jabber:client'" + (from == null ? "" : " from='" + from + "'")
            + (to == null ? "" : " to='" + to + "'") + " type='" + type + "'" + (id == null ? "" : " id='" + id + "'")
            + ">" + inner + "</message>");
    }

    static Event event(Element stanza, long now) {
        return Event.of(stanza, ANN, "example.com", d -> d.equals("example.com") || d.equals("pubsub.example.com"), false, now, now);
    }

    static Event chat(String from, String inner) {
        return event(stanza(from, ANN, "chat", "m1", inner), START);
    }

    static Event group(String nick, String inner) {
        return event(stanza(ROOM + "/" + nick, ANN + "/phone", "groupchat", "m1", inner), START);
    }

    static String body(String text) {
        return "<body>" + text + "</body>";
    }

    /** A message comes, to ann's devices with no session. */
    void comes(String from, String inner) {
        Event e = event(stanza(from, ANN, "chat", "m" + ++ids, inner), now());
        if (e != null) {
            decider.arrived("ann", e);
        }
    }

    void comes(String from) {
        comes(from, body("hi"));
    }

    void inRoom(String nick, String inner) {
        decider.arrived("ann", event(stanza(ROOM + "/" + nick, ANN + "/x", "groupchat", "g" + ++ids, inner), now()));
    }

    /** ann sends something from a device. */
    void sends(String resource, String to, String inner) {
        Activity a = Activity.of(stanza(null, to, to.contains("conference") ? "groupchat" : "chat", "a" + ++ids, inner), ANN);
        if (a != null) {
            decider.active("ann", resource, a);
        }
    }

    void reads(String resource, String chat) {
        sends(resource, chat, "<displayed xmlns='urn:xmpp:chat-markers:0'/>");
    }

    /** The clock on, what is due done. */
    void pass(long ms) {
        long until = now + ms;
        while (now < until) {
            now = Math.min(until, now + 250);
            decider.tick();
        }
    }

    /** The pushes since the last look, as "node kind chat count". */
    List<String> pushed() {
        List<String> said = pushes.stream().map(p -> p.node + " " + p.kind()
            + (p.summary == null ? "" : " " + p.summary.optString("chat")
                + (p.summary.has("count") ? " " + p.summary.getInt("count") : "")).stripTrailing()).toList();
        pushes.clear();
        return said;
    }

    JSONObject only() {
        if (pushes.size() != 1) {
            throw new AssertionError("pushes: " + pushes);
        }
        return pushes.remove(0).summary;
    }
}
