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
import org.xmpp.packet.Presence;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.Executor;
import java.util.concurrent.RejectedExecutionException;
import java.util.function.Predicate;
import java.util.function.Supplier;

/**
 * The presence permission: the accounts' own presence, and with {@code roster} that of their contacts on other servers
 * and components. (A contact with an account here is seen as an account.)
 */
final class Presences {

    private static final Logger Log = LoggerFactory.getLogger(Presences.class);
    private static final int REMEMBERED = 1000;
    private static final long SAME_MS = 5_000;

    private record Seen(String presence, long at) { }

    private final Server server;
    private final Grants grants;
    private final Executor worker;
    /** What came from whom last, for a contact several users have; the worker's alone. */
    private final Map<String, Seen> seen = new LinkedHashMap<>() {
        @Override
        protected boolean removeEldestEntry(final Map.Entry<String, Seen> eldest) {
            return size() > REMEMBERED;
        }
    };

    /** @param worker one thread with a bounded queue, which refuses what is over it */
    Presences(final Server server, final Grants grants, final Executor worker) {
        this.server = server;
        this.grants = grants;
        this.worker = worker;
    }

    /** An account's client has come, changed its presence or gone. */
    void own(final Presence presence) {
        if (told(presence) && wanted(g -> g != Grant.Presence.NONE) && server.isAccount(presence.getFrom())) {
            send(presence, g -> g != Grant.Presence.NONE);
        }
    }

    /** A presence on its way to an account. */
    void incoming(final Presence presence) {
        final JID from = presence.getFrom();
        final JID to = presence.getTo();
        if (!told(presence) || from == null || to == null || to.getNode() == null || !wanted(g -> g == Grant.Presence.ROSTER)
                || server.domain().equals(from.getDomain()) || !server.domain().equals(to.getDomain())) {
            return;
        }
        final Presence copy = presence.createCopy();
        // the roster may have to be read from the database: not on the connection's thread
        later(() -> {
            if (server.isAccount(to) && server.seesPresence(to.asBareJID(), from.asBareJID()) && isNew(copy, System.currentTimeMillis())) {
                send(copy, g -> g == Grant.Presence.ROSTER);
            }
        });
    }

    /** Tells a component that has just got its grant who is there. */
    void arrived(final String domain) {
        if (grants.of(domain).presence() == Grant.Presence.NONE) {
            return;
        }
        later(() -> {
            for (final Supplier<Presence> client : server.presences()) {
                final Presence presence = client.get();
                if (presence != null && presence.getType() == null && grants.of(domain).presence() != Grant.Presence.NONE) {
                    sendTo(domain, presence);
                    final Presence after = client.get();
                    if (after != null && !after.isAvailable()) {
                        sendTo(domain, after); // it went meanwhile
                    }
                }
            }
        });
    }

    private static boolean told(final Presence presence) {
        return presence.getType() == null || presence.getType() == Presence.Type.unavailable;
    }

    private boolean wanted(final Predicate<Grant.Presence> which) {
        for (final Grant grant : grants.active().values()) {
            if (which.test(grant.presence())) {
                return true;
            }
        }
        return false;
    }

    private void send(final Presence presence, final Predicate<Grant.Presence> which) {
        grants.active().forEach((domain, grant) -> {
            if (which.test(grant.presence()) && !domain.equals(presence.getFrom().getDomain())) {
                sendTo(domain, presence);
            }
        });
    }

    private void sendTo(final String domain, final Presence presence) {
        for (final Component component : server.connected(domain)) {
            final Presence copy = presence.createCopy();
            copy.setTo(new JID(null, domain, null));
            component.send(copy);
        }
    }

    private boolean isNew(final Presence presence, final long now) {
        final Presence bare = presence.createCopy();
        bare.setTo((JID) null);
        bare.setID(null);
        final Seen last = seen.remove(presence.getFrom().toString());
        final Seen current = new Seen(bare.toXML(), now);
        seen.put(presence.getFrom().toString(), current);
        return last == null || !last.presence().equals(current.presence()) || now - last.at() > SAME_MS;
    }

    private void later(final Runnable work) {
        try {
            worker.execute(() -> {
                try {
                    work.run();
                } catch (final RuntimeException e) {
                    Log.warn("A presence was not passed on: {}", e.getClass().getName());
                }
            });
        } catch (final RejectedExecutionException e) {
            Log.debug("Too many presences at once: one is not passed on");
        }
    }
}
