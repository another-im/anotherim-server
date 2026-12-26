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
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.PacketError.Condition;
import org.xmpp.packet.Roster;

import java.util.List;

/** The iq and roster permissions: what a component asks as a user, or of a user's roster. */
final class Requests {

    private static final Logger Log = LoggerFactory.getLogger(Requests.class);

    private final Server server;
    private final Pending pending;

    Requests(final Server server) {
        this.server = server;
        this.pending = new Pending(server.domain());
    }

    /** Runs the request inside a {@code <privileged_iq/>} as the user it is addressed to; returns what refuses it, or null. */
    Condition privileged(final IQ outer, final Element wrapper, final Component component, final Grant grant) {
        if (outer.getID() == null) {
            return Condition.bad_request;
        }
        final JID user;
        final IQ request;
        final boolean own;
        final Element payload;
        try {
            user = Stanzas.prepared(outer.getTo());
            if (!isManaged(user)) {
                return Condition.forbidden;
            }
            final Element inner = Stanzas.only(wrapper, "iq", Stanzas.NS_CLIENT, true);
            if (inner == null || !outer.getType().name().equals(inner.attributeValue("type"))) {
                return Condition.forbidden;
            }
            request = new IQ(Stanzas.copy(inner, Stanzas.NS_CLIENT, ""));
            if (request.getFrom() != null && !request.getFrom().equals(user)) {
                return Condition.forbidden;
            }
            if (request.getID() == null || request.getID().isEmpty() || request.getElement().elements().size() != 1) {
                return Condition.bad_request;
            }
            payload = request.getElement().elements().get(0);
            own = request.getTo() == null || request.getTo().equals(user);
        } catch (final IllegalArgumentException e) {
            return Condition.jid_malformed;
        }
        if (!grant.permits(request.getType(), payload, own)) {
            return Condition.forbidden;
        }
        final String id = pending.add(component, outer, request.getID(), user, request.getTo(), System.currentTimeMillis());
        if (id == null) {
            return Condition.resource_constraint;
        }
        request.setFrom(user);
        request.setID(id);
        final IQ answer;
        try {
            answer = server.request(request);
        } catch (final RuntimeException e) {
            Log.warn("A request of {} in {} failed: {}", component.domain(), payload.getNamespaceURI(), e.getClass().getName());
            return pending.remove(id) == null ? null : Condition.internal_server_error;
        }
        if (answer != null) {
            final Pending.Request waiting = pending.remove(id);
            if (waiting != null) {
                forward(waiting, answer);
            }
        }
        return null;
    }

    /** Whether an iq on its way is the answer to a request sent here; then it has gone to the component. */
    boolean answered(final IQ iq) {
        final Pending.Request request = pending.take(iq);
        if (request == null) {
            return false;
        }
        forward(request, iq);
        return true;
    }

    /** Tells the components of the requests nobody answered. */
    void expire(final long now) {
        for (final Pending.Request request : pending.expired(now)) {
            request.component().send(Stanzas.refusal(request.outer(), Condition.remote_server_timeout));
        }
    }

    private static void forward(final Pending.Request request, final IQ answer) {
        final IQ result = new IQ(IQ.Type.result, request.outer().getID());
        result.setFrom(request.user());
        result.setTo(request.outer().getFrom());
        final Element inner = Stanzas.copy(answer.getElement(), "", Stanzas.NS_CLIENT);
        inner.addAttribute("id", request.id());
        inner.addAttribute("to", request.user().toString());
        result.setChildElement("privilege", Stanzas.NS_PRIVILEGE).addElement("forwarded", Stanzas.NS_FORWARD).add(inner);
        request.component().send(result);
    }

    /** Whether an iq asks for the roster of a user of this server, there or not. Openfire answers any other. */
    boolean isRoster(final IQ iq) {
        final List<Element> children = iq.getElement().elements();
        if (!iq.isRequest() || iq.getID() == null || children.size() != 1 || !"query".equals(children.get(0).getName())
                || !Stanzas.NS_ROSTER.equals(children.get(0).getNamespaceURI())) {
            return false;
        }
        try {
            final JID to = Stanzas.prepared(iq.getTo());
            return to != null && to.getNode() != null && to.getResource() == null && server.domain().equals(to.getDomain());
        } catch (final IllegalArgumentException e) {
            return false;
        }
    }

    /** Reads or changes the roster of the user a request is addressed to; returns what refuses it, or null. */
    Condition roster(final IQ iq, final Component component, final Grant grant) {
        if (!grant.roster().permits(iq.getType())) {
            return Condition.forbidden;
        }
        final JID user = Stanzas.prepared(iq.getTo());
        if (!isManaged(user)) {
            return Condition.forbidden;
        }
        final IQ answer;
        try {
            if (iq.getType() == IQ.Type.get) {
                answer = server.roster(user);
                answer.setType(IQ.Type.result);
            } else {
                final Element copy = iq.getElement().createCopy();
                copy.addAttribute("from", user.toString());
                copy.remove(copy.attribute("to"));
                answer = server.setRoster(new Roster(copy));
            }
        } catch (final Exception e) {
            Log.warn("A roster request of {} failed: {}", component.domain(), e.getClass().getName());
            return Condition.internal_server_error;
        }
        if (answer == null) {
            return Condition.internal_server_error;
        }
        answer.setID(iq.getID());
        answer.setFrom(user);
        answer.setTo(iq.getFrom());
        component.send(answer);
        return null;
    }

    private boolean isManaged(final JID jid) {
        return jid != null && jid.getNode() != null && jid.getResource() == null && server.domain().equals(jid.getDomain())
            && server.isAccount(jid);
    }
}
