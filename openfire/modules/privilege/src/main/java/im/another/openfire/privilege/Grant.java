/*
 * Copyright (C) 2026 Another Foundation MTÜ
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
package im.another.openfire.privilege;

import org.dom4j.Element;
import org.xmpp.packet.IQ;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * What one component may do, as its property says: entries divided by semicolons or line ends, each a few words.
 * <pre>
 * roster get|set|both [nopush]
 * message outgoing
 * presence managed_entity|roster
 * iq get|set|both NAMESPACE [node NODE...]
 * </pre>
 * A NODE that ends in {@code :*} stands for every node whose name goes on after that colon. Nodes go with pubsub and
 * pubsub#owner alone; of pubsub#owner a grant limited to nodes covers reading their options, and raising them: more items
 * kept ({@code max}), and kept at all, nothing else.
 * A text with anything else in it is no grant at all.
 *
 * @param roster   which roster requests
 * @param push     whether the component gets the users' roster pushes
 * @param message  whether it may send messages as the users
 * @param presence whose presence it sees
 * @param iq       the namespaces it may send requests in as the users
 */
record Grant(Access roster, boolean push, boolean message, Presence presence, Map<String, Iq> iq) {

    static final Grant NONE = new Grant(Access.NONE, false, false, Presence.NONE, Map.of());
    static final String NS_PUBSUB = "http://jabber.org/protocol/pubsub";
    static final String NS_PUBSUB_OWNER = NS_PUBSUB + "#owner";
    private static final String NS_DATA = "jabber:x:data";
    private static final String BOOKMARKS = "urn:xmpp:bookmarks:1";
    private static final int MAX_LENGTH = 8192;
    /** The end of a node's name that stands for whatever follows the colon. */
    private static final String EVERY = ":*";
    /** The pubsub operations a grant limited to nodes covers. */
    private static final Set<String> NODE_OPERATIONS = Set.of("items", "publish", "retract");

    enum Access {
        NONE, GET, SET, BOTH;

        boolean permits(final IQ.Type type) {
            return type == IQ.Type.get && (this == GET || this == BOTH) || type == IQ.Type.set && (this == SET || this == BOTH);
        }

        static Access of(final String word) {
            return switch (word) {
                case "get" -> GET;
                case "set" -> SET;
                case "both" -> BOTH;
                default -> throw new IllegalArgumentException("'" + word + "' is not get, set or both");
            };
        }
    }

    enum Presence { NONE, MANAGED_ENTITY, ROSTER }

    /** One namespace's grant; with nodes, only for these of the user's own personal nodes. */
    record Iq(Access access, Set<String> nodes) {

        /** Whether the grant names the node, itself or by the part up to a colon. */
        boolean names(final String node) {
            return nodes.stream().anyMatch(named -> {
                if (!named.endsWith(EVERY)) {
                    return named.equals(node);
                }
                final String start = named.substring(0, named.length() - 1);
                return node.length() > start.length() && node.startsWith(start);
            });
        }
    }

    boolean isNone() {
        return equals(NONE);
    }

    /**
     * Reads a property's value.
     *
     * @throws IllegalArgumentException if any part of it is not understood; the message says which
     */
    static Grant parse(final String text) {
        if (text == null) {
            return NONE;
        }
        if (text.length() > MAX_LENGTH) {
            throw new IllegalArgumentException("longer than " + MAX_LENGTH + " characters");
        }
        Access roster = Access.NONE;
        boolean push = false;
        boolean message = false;
        Presence presence = Presence.NONE;
        final Map<String, Iq> iq = new LinkedHashMap<>();
        for (final String entry : text.split("[;\\r\\n]")) {
            if (entry.isBlank()) {
                continue;
            }
            final String[] w = entry.trim().split("\\s+");
            switch (w[0]) {
                case "roster" -> {
                    once(roster == Access.NONE, "roster");
                    count(w, 2, 3);
                    roster = Access.of(w[1]);
                    if (w.length == 3 && !"nopush".equals(w[2])) {
                        throw new IllegalArgumentException("'" + w[2] + "' is not nopush");
                    }
                    push = w.length == 2 && roster.permits(IQ.Type.get);
                }
                case "message" -> {
                    once(!message, "message");
                    count(w, 2, 2);
                    if (!"outgoing".equals(w[1])) {
                        throw new IllegalArgumentException("'" + w[1] + "' is not outgoing");
                    }
                    message = true;
                }
                case "presence" -> {
                    once(presence == Presence.NONE, "presence");
                    count(w, 2, 2);
                    presence = switch (w[1]) {
                        case "managed_entity" -> Presence.MANAGED_ENTITY;
                        case "roster" -> Presence.ROSTER;
                        default -> throw new IllegalArgumentException("'" + w[1] + "' is not managed_entity or roster");
                    };
                }
                case "iq" -> {
                    count(w, 3, Integer.MAX_VALUE);
                    final Access access = Access.of(w[1]);
                    once(!iq.containsKey(w[2]), "iq " + w[2]);
                    iq.put(w[2], new Iq(access, namespace(w)));
                }
                default -> throw new IllegalArgumentException("'" + w[0] + "' is not roster, message, presence or iq");
            }
        }
        if (presence == Presence.ROSTER && !roster.permits(IQ.Type.get)) {
            throw new IllegalArgumentException("'presence roster' needs 'roster get' or 'roster both'");
        }
        return new Grant(roster, push, message, presence, Collections.unmodifiableMap(iq));
    }

    private static void once(final boolean first, final String what) {
        if (!first) {
            throw new IllegalArgumentException("'" + what + "' is there twice");
        }
    }

    private static void count(final String[] words, final int least, final int most) {
        if (words.length < least || words.length > most) {
            throw new IllegalArgumentException("'" + String.join(" ", words) + "' has too " + (words.length < least ? "few" : "many") + " words");
        }
    }

    /** Checks the namespace of an iq entry and returns the nodes it is limited to. */
    private static Set<String> namespace(final String[] w) {
        final String ns = w[2];
        if (Stanzas.NS_ROSTER.equals(ns)) {
            throw new IllegalArgumentException("the roster is granted by 'roster', not by 'iq'");
        }
        if (Stanzas.NS_PRIVILEGE.equals(ns) || !ns.contains(":") && !ns.contains("-") && !ns.contains("/")) {
            throw new IllegalArgumentException("'" + ns + "' is not a namespace that can be granted");
        }
        if (w.length == 3) {
            return Set.of();
        }
        if (!"node".equals(w[3]) || w.length == 4) {
            throw new IllegalArgumentException("after 'iq " + w[1] + " " + ns + "' comes nothing, or 'node' and the nodes");
        }
        if (!NS_PUBSUB.equals(ns) && !NS_PUBSUB_OWNER.equals(ns)) {
            throw new IllegalArgumentException("'node' goes with " + NS_PUBSUB + " and " + NS_PUBSUB_OWNER + " alone");
        }
        final Set<String> nodes = new LinkedHashSet<>();
        for (int i = 4; i < w.length; i++) {
            final int star = w[i].indexOf('*');
            if (star >= 0 && (star != w[i].length() - 1 || star < 2 || !w[i].endsWith(EVERY))) {
                throw new IllegalArgumentException("'" + w[i] + "': a * comes last and after a colon");
            }
            nodes.add(w[i]);
        }
        return Collections.unmodifiableSet(nodes);
    }

    /**
     * Whether a request may be sent as a user.
     *
     * @param payload the request's child element
     * @param own     whether it goes to the user's own account, not to another address
     */
    boolean permits(final IQ.Type type, final Element payload, final boolean own) {
        final Iq granted = iq.get(payload.getNamespaceURI());
        if (granted == null || !granted.access().permits(type)) {
            return false;
        }
        if (granted.nodes().isEmpty()) {
            return true;
        }
        if (!own || !"pubsub".equals(payload.getName())) {
            return false;
        }
        if (NS_PUBSUB_OWNER.equals(payload.getNamespaceURI())) {
            return isRaise(type, payload, granted);
        }
        boolean operation = false;
        boolean bookmarks = false;
        for (final Element child : payload.elements()) {
            if (!NS_PUBSUB.equals(child.getNamespaceURI())) {
                return false;
            }
            if ("publish-options".equals(child.getName())) {
                continue;
            }
            final String node = child.attributeValue("node");
            if (!NODE_OPERATIONS.contains(child.getName()) || node == null || !granted.names(node)) {
                return false;
            }
            operation = true;
            bookmarks |= "publish".equals(child.getName()) && BOOKMARKS.equals(node);
        }
        // a publish may create the node, for the user's contacts to read if the options do not say another access model:
        // bookmarks are private (XEP-0402)
        return operation && (!bookmarks || isPrivate(payload.elements().stream().filter(e -> "publish-options".equals(e.getName())).toList()));
    }

    /**
     * Whether a pubsub#owner request reads the options of a granted node, or raises them: one {@code <configure/>}, empty
     * to read; to set, a form with the node_config FORM_TYPE and {@code pubsub#max_items} {@code max} or
     * {@code pubsub#persist_items} true, or both, and no other field. Never fewer items, nor another access model.
     */
    private static boolean isRaise(final IQ.Type type, final Element payload, final Iq granted) {
        final List<Element> children = payload.elements();
        if (children.size() != 1) {
            return false;
        }
        final Element configure = children.get(0);
        final String node = configure.attributeValue("node");
        if (!"configure".equals(configure.getName()) || !NS_PUBSUB_OWNER.equals(configure.getNamespaceURI()) || node == null
                || !granted.names(node)) {
            return false;
        }
        if (type == IQ.Type.get) {
            return configure.elements().isEmpty();
        }
        if (configure.elements().size() != 1) {
            return false;
        }
        final Element form = configure.elements().get(0);
        if (!"x".equals(form.getName()) || !NS_DATA.equals(form.getNamespaceURI()) || !"submit".equals(form.attributeValue("type"))
                || !values(form, "FORM_TYPE").equals(List.of(List.of(NS_PUBSUB + "#node_config")))) {
            return false;
        }
        final List<List<String>> max = values(form, "pubsub#max_items");
        final List<List<String>> persist = values(form, "pubsub#persist_items");
        final long fields = form.elements().stream().filter(e -> "field".equals(e.getName())).count();
        return form.elements().size() == fields && fields == 1 + max.size() + persist.size() && max.size() + persist.size() > 0
            && Set.of(List.of(), List.of(List.of("max"))).contains(max)
            && Set.of(List.of(), List.of(List.of("true")), List.of(List.of("1"))).contains(persist);
    }

    /** Whether the publish options, said where Openfire reads them, make a node nobody else can read or write. */
    private static boolean isPrivate(final List<Element> options) {
        if (options.size() != 1 || options.get(0).elements().size() != 1) {
            return false;
        }
        final Element form = options.get(0).elements().get(0);
        return "x".equals(form.getName()) && NS_DATA.equals(form.getNamespaceURI()) && "submit".equals(form.attributeValue("type"))
            && values(form, "FORM_TYPE").equals(List.of(List.of(NS_PUBSUB + "#publish-options")))
            && values(form, "pubsub#access_model").equals(List.of(List.of("whitelist")))
            && Set.of(List.of(), List.of(List.of("publishers"))).contains(values(form, "pubsub#publish_model"));
    }

    /** The values of each of the form's own fields of that name. */
    private static List<List<String>> values(final Element form, final String name) {
        return form.elements().stream()
            .filter(field -> "field".equals(field.getName()) && NS_DATA.equals(field.getNamespaceURI()) && name.equals(field.attributeValue("var")))
            .map(field -> field.elements().stream().map(Element::getText).toList()).toList();
    }

    /**
     * Whether it may send pubsub notifications as a user: with all of pubsub alone. A made-up one would pass for a change
     * of any node, the user's OMEMO device list for one.
     */
    boolean notifications() {
        final Iq granted = iq.get(NS_PUBSUB);
        return granted != null && granted.nodes().isEmpty() && granted.access().permits(IQ.Type.set);
    }

    /** Writes the grant into the advertisement's {@code <privilege/>}; what is not granted is said to be none. */
    void describe(final Element privilege) {
        final Element r = privilege.addElement("perm").addAttribute("access", "roster").addAttribute("type", word(roster));
        if (roster != Access.NONE) {
            r.addAttribute("push", Boolean.toString(push));
        }
        privilege.addElement("perm").addAttribute("access", "message").addAttribute("type", message ? "outgoing" : "none");
        if (!iq.isEmpty()) {
            final Element perm = privilege.addElement("perm").addAttribute("access", "iq");
            iq.forEach((ns, granted) -> perm.addElement("namespace").addAttribute("ns", ns).addAttribute("type", word(granted.access())));
        }
        privilege.addElement("perm").addAttribute("access", "presence").addAttribute("type", word(presence));
    }

    private static String word(final Enum<?> value) {
        return value.name().toLowerCase(java.util.Locale.ROOT);
    }
}
