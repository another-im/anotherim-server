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
package im.another.openfire.server.access;

import im.another.openfire.server.common.Hashcash;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.Namespace;
import org.dom4j.QName;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * What has access to an account, put together and written as mod_client_access does on ejabberd: a client is a SASL2
 * user agent (its sessions, FAST tokens and push registrations; id c...), a session without one (s...), or a push
 * registration that no listed client made (p...).
 */
final class Clients {
    static final String NAMESPACE = "urn:xmpp:cam:0";
    /** Our extension of a client: its sessions and push registrations. */
    static final String DETAILS = "https://ns.another.im/client-access/0";

    private Clients() {
    }

    /** What a session says of its client at its login; agent null: no user agent. */
    record Agent(String agent, String software, String device, boolean password) {
    }

    /** A session. DETACHED: since when it waits to be resumed, 0 when it is online. */
    record SessionInfo(String streamId, String resource, String address, long since, long detached, String connection,
                       String capsNode, Agent agent) {
    }

    /** What is remembered of a user agent; RESOURCE: its last session's. */
    record Remembered(String agent, String software, String device, String resource, boolean password, long first,
                      long last) {
    }

    static final class Client {
        final String id;
        final String agent;
        String software;
        String device;
        String uri;
        /** Its last session's, while it has none. */
        String resource;
        boolean password;
        boolean fast;
        long first;
        long last;
        final List<SessionInfo> sessions = new ArrayList<>();
        final List<PushRegistrations.Registration> push = new ArrayList<>();

        Client(String id, String agent) {
            this.id = id;
            this.agent = agent;
        }

        String permission() {
            return sessions.isEmpty() && !fast && !password && !push.isEmpty() ? "restricted" : "unrestricted";
        }
    }

    /** The clients: the connected first, then those remembered, those known by a token alone, then stray registrations. */
    static List<Client> build(String username, String domain, List<SessionInfo> sessions, List<Remembered> remembered,
                              Set<String> tokens, List<PushRegistrations.Registration> push, long now) {
        Map<String, Client> clients = new LinkedHashMap<>();
        for (SessionInfo s : sessions) {
            String agent = s.agent().agent();
            String id = agent != null ? agentId(username, domain, agent)
                : "s" + hash(username, domain, s.resource(), s.streamId());
            Client c = clients.computeIfAbsent(id, i -> new Client(i, agent));
            c.sessions.add(s);
            c.software = c.software == null ? s.agent().software() : c.software;
            c.device = c.device == null ? s.agent().device() : c.device;
            c.password |= s.agent().password();
            c.first = c.first == 0 ? s.since() : Math.min(c.first, s.since());
            c.last = Math.max(c.last, s.detached() == 0 ? now : s.detached());
            if (c.software == null && c.uri == null) {
                c.uri = s.capsNode();
            }
        }
        for (Remembered r : remembered) {
            Client c = clients.computeIfAbsent(agentId(username, domain, r.agent()), i -> new Client(i, r.agent()));
            c.software = c.software == null ? r.software() : c.software;
            c.device = c.device == null ? r.device() : c.device;
            c.password |= r.password();
            c.resource = r.resource();
            c.first = c.first == 0 ? r.first() : Math.min(c.first, r.first());
            c.last = Math.max(c.last, r.last());
        }
        for (String agent : tokens) {
            clients.computeIfAbsent(agentId(username, domain, agent), i -> new Client(i, agent)).fast = true;
        }
        for (PushRegistrations.Registration r : push) {
            maker(clients.values(), r, username, domain, clients).push.add(r);
        }
        return new ArrayList<>(clients.values());
    }

    private static Client maker(Iterable<Client> known, PushRegistrations.Registration r, String username, String domain,
                                Map<String, Client> clients) {
        for (Client c : known) {
            if (r.resource() != null && (r.resource().equals(c.resource)
                    || c.sessions.stream().anyMatch(s -> r.resource().equals(s.resource())))) {
                return c;
            }
        }
        return clients.computeIfAbsent("p" + hash(username, domain, r.id()), i -> {
            Client c = new Client(i, null);
            c.first = r.created();
            return c;
        });
    }

    static String agentId(String username, String domain, String agent) {
        return "c" + hash(username, domain, agent);
    }

    /** 72 bits of the SHA-256 of the parts. */
    private static String hash(String... parts) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        for (String p : parts) {
            out.writeBytes(String.valueOf(p).getBytes(StandardCharsets.UTF_8));
            out.write(0);
        }
        return Base64.getUrlEncoder().withoutPadding().encodeToString(Arrays.copyOf(Hashcash.sha256(out.toByteArray()), 9));
    }

    // As XML

    static Element render(List<Client> clients) {
        Element list = DocumentHelper.createElement(QName.get("clients", NAMESPACE));
        for (Client c : clients) {
            Element client = list.addElement("client");
            client.addAttribute("connected", String.valueOf(!c.sessions.isEmpty()));
            client.addAttribute("id", c.id);
            client.addAttribute("type", c.sessions.isEmpty() ? "access" : "session");
            text(client, "first-seen", time(c.first));
            text(client, "last-seen", time(c.last));
            Element auth = client.addElement("auth");
            if (c.fast) {
                auth.addElement("fast");
            }
            if (c.password) {
                auth.addElement("password");
            }
            client.addElement("permission").addAttribute("status", c.permission());
            if (c.software != null || c.device != null || c.uri != null) {
                Element agent = client.addElement("user-agent");
                text(agent, "software", c.software);
                text(agent, "uri", c.uri);
                text(agent, "device", c.device);
            }
            for (SessionInfo s : c.sessions) {
                Element session = client.addElement(new QName("session", new Namespace("", DETAILS)));
                session.addAttribute("resource", s.resource());
                session.addAttribute("ip", s.address()); // none when null
                session.addAttribute("state", s.detached() == 0 ? "online" : "hibernated");
                session.addAttribute("since", time(s.since()));
                session.addAttribute("conn", s.connection());
            }
            for (PushRegistrations.Registration r : c.push) {
                client.addElement(new QName("push", new Namespace("", DETAILS))).addAttribute("service", r.service());
            }
        }
        return list;
    }

    private static void text(Element parent, String name, String value) {
        if (value != null) {
            parent.addElement(name).setText(value);
        }
    }

    private static String time(long seconds) {
        return seconds == 0 ? null : Instant.ofEpochSecond(seconds).toString();
    }
}
