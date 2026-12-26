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

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.Session;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;
import org.xmpp.packet.Roster;

import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.Function;
import java.util.function.Supplier;

/** A server at example.org with the accounts ann and bob, and the plugin's parts on it. */
final class Fakes implements Server {

    static final String GATEWAY = "gw.example.org";
    static final String OTHER = "other.example.org";

    static final class Line implements Component {
        final String domain;
        final List<Packet> sent = new ArrayList<>();

        Line(final String domain) {
            this.domain = domain;
        }

        @Override
        public String domain() {
            return domain;
        }

        @Override
        public void send(final Packet packet) {
            sent.add(packet);
        }

        Element last() {
            return sent.get(sent.size() - 1).getElement();
        }
    }

    final List<Line> lines = new ArrayList<>();
    final Map<String, String> properties = new HashMap<>();
    final Set<String> sharedSecrets = new HashSet<>();
    final List<Packet> routed = new ArrayList<>();
    final List<IQ> requests = new ArrayList<>();
    final List<Roster> rosterSets = new ArrayList<>();
    final List<Message> carbons = new ArrayList<>();
    final Set<String> blocked = new HashSet<>();
    final Set<String> contacts = new HashSet<>();
    final List<Supplier<Presence>> clients = new ArrayList<>();
    Function<IQ, IQ> handler = IQ::createResultIQ;
    Component origin;

    final Grants grants;
    final Presences presences;
    final Privileges privileges;
    final Line gateway = new Line(GATEWAY);
    final Line other = new Line(OTHER);

    Fakes(final String grant) {
        final Presences[] later = new Presences[1];
        grants = new Grants(this, properties::get, domain -> later[0].arrived(domain));
        presences = later[0] = new Presences(this, grants, Runnable::run);
        privileges = new Privileges(this, grants, presences);
        if (grant != null) {
            properties.put(Grants.PREFIX + GATEWAY, grant);
        }
        lines.add(gateway);
        lines.add(other);
        grants.connected(GATEWAY);
        grants.connected(OTHER);
        gateway.sent.clear();
    }

    static Element xml(final String text) {
        try {
            return DocumentHelper.parseText(text.replace('\'', '"')).getRootElement();
        } catch (final org.dom4j.DocumentException e) {
            throw new IllegalArgumentException(text, e);
        }
    }

    /** What arrives, as Openfire makes it: a component's addresses are not looked at. */
    static Packet stanza(final String text) {
        final Element el = xml(text);
        return switch (el.getName()) {
            case "iq" -> el.element("query") != null && Stanzas.NS_ROSTER.equals(el.element("query").getNamespaceURI())
                ? new Roster(el) : new IQ(el, true);
            case "message" -> new Message(el, true);
            default -> new Presence(el, true);
        };
    }

    /** A stanza that comes in on a connection (null: none of a component's); whether it went no further. */
    boolean comes(final Component on, final String text) {
        return comes(on, null, stanza(text));
    }

    boolean comes(final Component on, final Session session, final Packet packet) {
        origin = on;
        try {
            privileges.interceptPacket(packet, session, true, false);
            return false;
        } catch (final PacketRejectedException e) {
            return true;
        } finally {
            origin = null;
        }
    }

    /** A session of an interface, with an address and nothing else. */
    static <T extends Session> T session(final Class<T> type, final String address) {
        return type.cast(Proxy.newProxyInstance(type.getClassLoader(), new Class<?>[] {type}, (proxy, method, args) ->
            "getAddress".equals(method.getName()) ? new JID(address) : null));
    }

    static String error(final Element stanza) {
        final Element error = stanza.element("error");
        return !"error".equals(stanza.attributeValue("type")) || error == null ? null : error.elements().get(0).getName();
    }

    @Override
    public String domain() {
        return "example.org";
    }

    @Override
    public boolean isAccount(final JID jid) {
        return jid.getNode() != null && Set.of("ann", "bob").contains(jid.getNode()) && domain().equals(jid.getDomain());
    }

    @Override
    public Component origin() {
        return origin;
    }

    @Override
    public List<Component> connected(final String domain) {
        return new ArrayList<>(lines.stream().filter(line -> line.domain.equals(domain)).toList());
    }

    @Override
    public boolean hasOwnSecret(final String domain) {
        return !sharedSecrets.contains(domain);
    }

    @Override
    public void route(final Packet packet) {
        routed.add(packet);
    }

    @Override
    public IQ request(final IQ request) {
        requests.add(request);
        return handler.apply(request);
    }

    @Override
    public IQ setRoster(final Roster request) {
        rosterSets.add(request);
        return IQ.createResultIQ(request);
    }

    @Override
    public Roster roster(final JID account) {
        final Roster roster = new Roster(IQ.Type.result);
        roster.addItem(new JID("friend@far.example"), Roster.Subscription.both);
        return roster;
    }

    @Override
    public void carbons(final Message message) {
        carbons.add(message);
    }

    @Override
    public boolean blocks(final JID account, final Packet packet) {
        return blocked.contains(packet.getFrom().toBareJID());
    }

    @Override
    public boolean seesPresence(final JID account, final JID contact) {
        return contacts.contains(account + " " + contact);
    }

    @Override
    public List<Supplier<Presence>> presences() {
        return clients;
    }
}
