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

import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;

import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The requests sent as users that wait for their answer. Each goes out under an id nobody can guess; its answer has that
 * id and is an answer, from the address asked, to the user asked for. A component has a limited number of them, and none
 * waits for ever.
 */
final class Pending {

    static final long TIMEOUT_MS = 60_000;
    static final int MAX_PER_COMPONENT = 500;
    private static final String ID = "privilege-";
    private static final SecureRandom RANDOM = new SecureRandom();

    /**
     * @param outer  the component's request
     * @param id     the id it gave the user's request
     * @param user   the user's bare address
     * @param target the address the request goes to
     */
    record Request(Component component, IQ outer, String id, JID user, JID target, long until) { }

    private final Map<String, Request> requests = new LinkedHashMap<>(); // the oldest first
    private final Map<String, Integer> counts = new java.util.HashMap<>();
    private final String home;

    /** @param home the server's own domain, which may answer for its users */
    Pending(final String home) {
        this.home = home;
    }

    static String random() {
        final byte[] bytes = new byte[16];
        RANDOM.nextBytes(bytes);
        return ID + HexFormat.of().formatHex(bytes);
    }

    /** Keeps a request and returns the id to send it under; null when the component has too many. */
    synchronized String add(final Component component, final IQ outer, final String id, final JID user, final JID target, final long now) {
        final int count = counts.getOrDefault(component.domain(), 0);
        if (count >= MAX_PER_COMPONENT) {
            return null;
        }
        final String key = random();
        counts.put(component.domain(), count + 1);
        requests.put(key, new Request(component, outer, id, user, target == null ? user : target, now + TIMEOUT_MS));
        return key;
    }

    /** Takes the request an iq answers; null when it answers none. */
    Request take(final IQ answer) {
        final String id = answer.getID();
        if (id == null || !id.startsWith(ID) || !answer.isResponse()) {
            return null;
        }
        synchronized (this) {
            final Request request = requests.get(id);
            return request != null && answers(request, answer) ? remove(id) : null;
        }
    }

    private boolean answers(final Request request, final IQ answer) {
        final JID to = answer.getTo();
        if (to == null || !to.asBareJID().equals(request.user())) {
            return false;
        }
        final JID from = answer.getFrom();
        final boolean own = request.target().equals(request.user()) || request.target().toString().equals(home);
        return from == null ? own
            : from.equals(request.target()) || own && (from.equals(request.user()) || from.toString().equals(home));
    }

    /** Forgets a request that was answered at once. */
    synchronized Request remove(final String id) {
        final Request request = requests.remove(id);
        if (request != null) {
            counts.computeIfPresent(request.component().domain(), (domain, count) -> count == 1 ? null : count - 1);
        }
        return request;
    }

    /** Takes out the requests whose time is up. */
    synchronized List<Request> expired(final long now) {
        final List<Request> result = new ArrayList<>();
        for (final Iterator<Map.Entry<String, Request>> i = requests.entrySet().iterator(); i.hasNext(); ) {
            final Request request = i.next().getValue();
            if (request.until() > now) {
                break;
            }
            i.remove();
            counts.computeIfPresent(request.component().domain(), (domain, count) -> count == 1 ? null : count - 1);
            result.add(request);
        }
        return result;
    }

    synchronized int size() {
        return requests.size();
    }
}
