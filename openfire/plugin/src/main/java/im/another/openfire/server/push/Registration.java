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

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.xmpp.packet.JID;

import java.security.GeneralSecurityException;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Set;
import java.util.function.Function;

/**
 * A push registration (XEP-0357 enable) as it is kept. An apush one has a
 * field only another.im's clients set; its apush* fields are read here and
 * never reach the App Server. Any other is kept as the client sent it.
 */
final class Registration {
    static final String DATA = "jabber:x:data";
    static final int MAX_ENTRIES = 1000;
    static final int MAX_VALUE = 3071;
    static final int MAX_LIST = 128 * 1024;
    static final int MAX_NODE = 4096;
    /** What another client's form may hold: apushd's own fields are far below it. */
    static final int MAX_OPTIONS = 16 * 1024;

    private static final Set<String> CLIENT_FIELDS =
        Set.of("apushEncryptionPublicKey", "apushCalls", "apushMuted", "apushMentionsOnly", "apushQuiet");
    private static final Set<String> LISTS = Set.of("apushMuted", "apushMentionsOnly", "apushQuiet");

    /** An enable to refuse, and why. */
    static final class Refused extends Exception {
        Refused(String why) {
            super(why, null, false, false);
        }
    }

    /** A muted chat, for ever when until is 0, else until that unix second. */
    record Muted(String chat, long until) {
    }

    /** A chat of a list, with the user's nick there for a room (null for none). */
    record Chat(String chat, String nick) {
    }

    /** Names the registration in memory, in logs and to XEP-0494: a hash, the node is the device's token. */
    final String id;
    final String username;
    final String service;
    final String node;
    final String resource;
    final String module;
    final boolean apush;
    final long created;
    final long updated;
    /** The form as stored, null for none. */
    final String stored;
    /** The publish-options as the App Server gets them, null for none. */
    final Element options;

    final byte[] key;
    final String calls;
    final boolean read;
    final boolean nickMentions;
    final List<Muted> muted;
    final List<Chat> mentionsOnly;
    final List<Chat> quiet;

    private Registration(String username, String service, String node, String resource, Element form,
                         long created, long updated) throws Refused {
        this.username = username;
        this.service = service;
        this.node = node;
        this.resource = resource;
        this.created = created;
        this.updated = updated;
        id = id(username, service, node);
        apush = isApush(form);
        String named = value(form, "pushModule");
        module = named == null || named.length() > 255 ? null : named;
        if (!apush) {
            stored = form == null ? null : form.asXML();
            if (stored != null && stored.length() > MAX_OPTIONS) {
                throw new Refused("the publish-options are too long");
            }
            options = form;
            key = null;
            calls = null;
            read = nickMentions = false;
            muted = List.of();
            mentionsOnly = quiet = List.of();
            return;
        }
        key = key(value(form, "apushEncryptionPublicKey"));
        calls = value(form, "apushCalls");
        if (calls != null && !calls.equals("only") && !calls.equals("also")) {
            throw new Refused("apushCalls must be \"only\" or \"also\"");
        }
        read = isTrue(value(form, "apushRead"));
        nickMentions = isTrue(value(form, "apushNickMentions"));
        muted = list(form, "apushMuted", Registration::muted);
        mentionsOnly = list(form, "apushMentionsOnly", v -> chat(v, true));
        quiet = list(form, "apushQuiet", v -> chat(v, false));
        options = publicForm(form);
        if (options.asXML().length() > MAX_OPTIONS) {
            throw new Refused("the publish-options are too long");
        }
        stored = storedForm(form).asXML();
    }

    /** An enable from a client, or a row of the table: the same checks. */
    static Registration of(String username, String service, String node, String resource, Element form,
                           long created, long updated) throws Refused {
        if (node.length() > MAX_NODE) {
            throw new Refused("the node is too long");
        }
        return new Registration(username, service, node, resource, form, created, updated);
    }

    static String id(String username, String service, String node) {
        return Bounded.hash(username + "\0" + service + "\0" + node);
    }

    static boolean isApush(Element form) {
        return form != null && fields(form).stream().anyMatch(f -> CLIENT_FIELDS.contains(f.attributeValue("var")));
    }

    /** The form of an enable, null for none. */
    static Element form(Element enable) {
        return enable.element(QName.get("x", DATA));
    }

    private static List<Element> fields(Element form) {
        return form.elements("field");
    }

    static List<String> values(Element form, String var) {
        List<String> values = new ArrayList<>();
        if (form != null) {
            for (Element f : fields(form)) {
                if (var.equals(f.attributeValue("var"))) {
                    f.elements("value").forEach(v -> values.add(v.getText()));
                }
            }
        }
        return values;
    }

    static String value(Element form, String var) {
        List<String> values = values(form, var);
        return values.isEmpty() ? null : values.get(0);
    }

    static boolean isTrue(String v) {
        return "1".equals(v) || "true".equals(v);
    }

    private static byte[] key(String base64) throws Refused {
        if (base64 == null) {
            return null;
        }
        try {
            byte[] raw = Base64.getDecoder().decode(base64);
            if (raw.length != 32) {
                throw new Refused("apushEncryptionPublicKey must be 32 bytes in base64");
            }
            if (Seal.isLowOrder(raw)) {
                throw new Refused("apushEncryptionPublicKey is a point of low order");
            }
            return raw;
        } catch (IllegalArgumentException | GeneralSecurityException e) {
            throw new Refused("apushEncryptionPublicKey must be 32 bytes in base64");
        }
    }

    private static <T> List<T> list(Element form, String var, Function<String, T> parse) {
        List<T> kept = new ArrayList<>();
        int size = 0;
        for (String v : values(form, var)) {
            if (kept.size() >= MAX_ENTRIES || size + v.length() > MAX_LIST) {
                break;
            }
            T entry = v.length() > MAX_VALUE ? null : parse.apply(v);
            if (entry != null) {
                kept.add(entry);
                size += v.length();
            }
        }
        return List.copyOf(kept);
    }

    /** "bare-jid" or "bare-jid until", the until in unix seconds. */
    static Muted muted(String value) {
        int space = value.indexOf(' ');
        if (space < 0) {
            String chat = Jids.bareKey(value);
            return chat == null ? null : new Muted(chat, 0);
        }
        String chat = Jids.bareKey(value.substring(0, space));
        String until = value.substring(space + 1);
        if (chat == null || until.isEmpty() || until.length() > 18 || !until.chars().allMatch(c -> c >= '0' && c <= '9')) {
            return null;
        }
        return new Muted(chat, Math.max(1, Long.parseLong(until)));
    }

    /** "room-bare-jid our-nick", the nick all after the first space; or, for the quiet list, "bare-jid". */
    static Chat chat(String value, boolean nickNeeded) {
        int space = value.indexOf(' ');
        if (space < 0) {
            String chat = nickNeeded ? null : Jids.bareKey(value);
            return chat == null ? null : new Chat(chat, null);
        }
        String chat = Jids.bareKey(value.substring(0, space));
        String nick = Jids.nick(value.substring(space + 1));
        return chat == null || nick == null ? null : new Chat(chat, nick);
    }

    /** The registration's form less every apush* field but apushTag, which apushd's public path signs. */
    private static Element publicForm(Element form) {
        Element out = emptyForm(form);
        for (Element f : fields(form)) {
            String var = f.attributeValue("var", "");
            if (!var.startsWith("apush") || var.equals("apushTag")) {
                out.add(f.createCopy());
            }
        }
        return out;
    }

    /** The form as the table keeps it: the lists in normal form. */
    private Element storedForm(Element form) {
        Element out = emptyForm(form);
        for (Element f : fields(form)) {
            if (!LISTS.contains(f.attributeValue("var", ""))) {
                out.add(f.createCopy());
            }
        }
        add(out, "apushMuted", muted.stream().map(m -> m.until == 0 ? m.chat : m.chat + " " + m.until).toList());
        add(out, "apushMentionsOnly", mentionsOnly.stream().map(c -> c.chat + " " + c.nick).toList());
        add(out, "apushQuiet", quiet.stream().map(c -> c.nick == null ? c.chat : c.chat + " " + c.nick).toList());
        // of a form whose lists alone made it apush, and held nothing valid
        if (!isApush(out)) {
            add(out, "apushMuted", List.of(""));
        }
        return out;
    }

    private static Element emptyForm(Element form) {
        Element out = DocumentHelper.createElement(QName.get("x", DATA));
        out.addAttribute("type", form.attributeValue("type", "submit"));
        return out;
    }

    private static void add(Element form, String var, List<String> values) {
        if (!values.isEmpty()) {
            Element f = form.addElement("field").addAttribute("var", var);
            values.forEach(v -> f.addElement("value").setText(v));
        }
    }

    /** The user's nicks in a room by the lists that name them. */
    List<String> nicks(String room) {
        List<String> nicks = new ArrayList<>();
        for (List<Chat> list : List.of(mentionsOnly, quiet)) {
            for (Chat c : list) {
                if (c.nick != null && c.chat.equals(room)) {
                    nicks.add(c.nick);
                }
            }
        }
        return nicks;
    }

    boolean isMuted(String chat, long nowSeconds) {
        return muted.stream().anyMatch(m -> m.chat.equals(chat) && (m.until == 0 || m.until > nowSeconds));
    }

    boolean isMentionsOnly(String room) {
        return mentionsOnly.stream().anyMatch(c -> c.chat.equals(room));
    }

    boolean isQuiet(String chat) {
        return quiet.stream().anyMatch(c -> c.chat.equals(chat));
    }

    boolean callsOnly() {
        return "only".equals(calls);
    }

    /** The App Server's domain. */
    String serviceDomain() {
        return new JID(service).getDomain();
    }

    /** For the log: no token, no form. */
    @Override
    public String toString() {
        return id.substring(0, 8) + " at " + service;
    }
}
