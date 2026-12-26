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

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;
import java.util.function.Function;

/** The grants in force: those of the components connected now, each told what it has. */
final class Grants {

    /** The properties' names: this and the component's domain. */
    static final String PREFIX = "plugin.privilege.grant.";
    private static final Logger Log = LoggerFactory.getLogger(Grants.class);

    /** The message that tells a component its grant; its class tells the plugin's own from any other. */
    static final class Advertisement extends Message { }

    private final Server server;
    private final Function<String, String> properties;
    private final Consumer<String> arrived;
    private final Map<String, Grant> active = new ConcurrentHashMap<>();

    /**
     * @param properties a property's value by its name
     * @param arrived    told the domain of a component that has just got a grant
     */
    Grants(final Server server, final Function<String, String> properties, final Consumer<String> arrived) {
        this.server = server;
        this.properties = properties;
        this.arrived = arrived;
    }

    /** The grant of a component, {@link Grant#NONE} for one that has none or is not connected here. */
    Grant of(final String domain) {
        return active.getOrDefault(domain, Grant.NONE);
    }

    Map<String, Grant> active() {
        return active;
    }

    /** A component has connected: a new stream, which knows of no grant yet. */
    synchronized void connected(final String domain) {
        active.remove(domain);
        changed(domain);
    }

    synchronized void disconnected(final String domain) {
        active.remove(domain);
    }

    /** Reads a component's property again, and tells the component if its grant is another now. */
    synchronized void changed(final String domain) {
        final Grant read = read(domain);
        final List<Component> connections = read.isNone() && of(domain).isNone() ? List.of() : server.connected(domain);
        if (connections.isEmpty()) {
            active.remove(domain);
            return;
        }
        final Grant now = !read.isNone() && ownSecret(domain) ? read : Grant.NONE;
        final Grant before = now.isNone() ? active.remove(domain) : active.put(domain, now);
        if (now.equals(before == null ? Grant.NONE : before)) {
            return;
        }
        advertise(connections, now);
        Log.info("{} {}", domain, now.isNone() ? "has no privileges any more" : "has the privileges of " + PREFIX + domain);
        if (!now.isNone()) {
            arrived.accept(domain);
        }
    }

    /** Takes every grant back. */
    synchronized void clear() {
        for (final String domain : List.copyOf(active.keySet())) {
            active.remove(domain);
            advertise(server.connected(domain), Grant.NONE);
        }
    }

    /** A property's grant; none, and a line in the log, when any of it cannot be. */
    Grant read(final String domain) {
        final String text = properties.apply(PREFIX + domain);
        if (text == null || text.isBlank()) {
            return Grant.NONE;
        }
        try {
            if (!domain.endsWith("." + server.domain()) || !new JID(null, domain, null).getDomain().equals(domain)) {
                throw new IllegalArgumentException("the name must end in a component's domain under " + server.domain() + ", in small letters");
            }
            return Grant.parse(text);
        } catch (final IllegalArgumentException e) {
            Log.error("{}{} grants nothing: {}", PREFIX, domain, e.getMessage());
            return Grant.NONE;
        }
    }

    private boolean ownSecret(final String domain) {
        if (server.hasOwnSecret(domain)) {
            return true;
        }
        Log.error("{} gets no privileges: it has no secret of its own, so any component could connect as it. Give it one under "
            + "Server Settings, External Components.", domain);
        return false;
    }

    private void advertise(final List<Component> connections, final Grant grant) {
        for (final Component connection : connections) {
            final Message message = new Advertisement();
            message.setFrom(new JID(null, server.domain(), null));
            message.setTo(new JID(null, connection.domain(), null));
            message.setID(Pending.random());
            grant.describe(message.addChildElement("privilege", Stanzas.NS_PRIVILEGE));
            connection.send(message);
        }
    }
}
