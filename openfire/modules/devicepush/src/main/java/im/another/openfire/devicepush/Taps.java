/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.auth.UnauthorizedException;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.Session;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.Presence;

import java.util.List;
import java.util.function.Consumer;
import java.util.function.Predicate;

/**
 * Sees every stanza. This runs on Openfire's own threads, for a room under
 * its lock: it looks whether the account has a registration, reads what the
 * stanza is and leaves the rest to the account's lane.
 */
final class Taps implements PacketInterceptor {
    private static final long ENDED_MS = 1000;
    private static final Logger Log = LoggerFactory.getLogger(Taps.class);

    private final OpenfireServer server;
    private final RegistrationStore store;
    private final Lanes lanes;
    private final Predicate<String> notRooms;

    Taps(OpenfireServer server, RegistrationStore store, Lanes lanes) {
        this.server = server;
        this.store = store;
        this.lanes = lanes;
        notRooms = server.notRooms();
    }

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed)
        throws PacketRejectedException {
        if (incoming && !processed && isForeign(packet.getFrom(), packet.getTo(), server.domain()) && Settings.current().plain()) {
            refuse(packet);
        }
        try {
            LocalClientSession client = session instanceof LocalClientSession c && !c.isAnonymousUser() ? c : null;
            if (!incoming) {
                if (client != null && packet instanceof Message m && store.knows(client.getAddress().getNode())) {
                    if (processed) {
                        sent(m, client);
                    } else {
                        pastInactivity(m, client);
                    }
                } else if (processed && client != null && packet instanceof Presence p && store.knows(client.getAddress().getNode())) {
                    server.told(client.getAddress().getNode(), client.getAddress().getResource(), p);
                }
            } else if (packet instanceof Message m) {
                if (processed) {
                    arrived(m);
                } else if (client != null) {
                    active(client, Activity.of(m.getElement(), account(client)));
                } else if (session == null) {
                    said(m);
                }
            } else if (!processed && packet instanceof IQ iq && iq.getType() == IQ.Type.set) {
                if (client != null && store.knows(client.getAddress().getNode())) {
                    request(iq, client);
                }
            } else if (processed && client != null && packet instanceof IQ iq && iq.getType() == IQ.Type.set
                && store.knows(client.getAddress().getNode())) {
                changed(iq, client.getAddress().getNode());
            } else if (!processed && packet instanceof Presence p) {
                presence(p, client);
            }
        } catch (RuntimeException | StackOverflowError e) {
            // caught here: Openfire would log the stanza with it
            Log.error("A stanza is not looked at: {} at {}", e.getClass().getName(),
                e.getStackTrace().length == 0 ? "" : e.getStackTrace()[0]);
        }
    }

    /** Whether another server writes to this one's App Server: another's than ours may have no list of its own of whom it works for. */
    static boolean isForeign(JID from, JID to, String ours) {
        if (from == null || to == null || !to.getDomain().startsWith("push.") || !("push." + ours).equals(Jids.key(to.getDomain()))) {
            return false;
        }
        String sender = Jids.key(from.getDomain());
        return !sender.equals(ours) && !sender.endsWith("." + ours);
    }

    private static void refuse(Packet packet) throws PacketRejectedException {
        if (packet instanceof IQ iq && iq.isRequest()) {
            IQ answer = IQ.createResultIQ(iq);
            answer.setError(PacketError.Condition.service_unavailable);
            XMPPServer.getInstance().getIQRouter().route(answer);
        }
        throw new PacketRejectedException(packet.getTo() + " works for this server alone");
    }

    private String account(LocalClientSession client) {
        return client.getAddress().getNode() + "@" + server.domain();
    }

    /** The local user with a registration that a stanza is for, or null. */
    private String user(Packet packet) {
        JID to = packet.getTo();
        if (to == null || to.getNode() == null || !server.domain().equals(Jids.key(to.getDomain()))) {
            return null;
        }
        if (store.knows(to.getNode())) {
            return to.getNode();
        }
        JID prepared = Jids.parse(to.toString());
        return prepared != null && store.knows(prepared.getNode()) ? prepared.getNode() : null;
    }

    private Event event(Message m, String username) {
        return Event.of(m.getElement(), username + "@" + server.domain(), server.domain(), notRooms, server.stamps(),
            server.now(), server.wall());
    }

    /** A message was routed, whoever took it: the caller's word, and the devices with no session. */
    private void arrived(Message m) {
        String user = user(m);
        if (user == null) {
            return;
        }
        for (String name : List.of("retract", "finish")) {
            String id = Event.shortId(Xml.attr(Xml.child(m.getElement(), name, Xml.JMI), "id"));
            String caller = m.getFrom() == null ? null : Jids.key(m.getFrom());
            if (id != null && caller != null && m.getType() != Message.Type.groupchat && m.getType() != Message.Type.error) {
                lanes.submit(user, d -> d.retracted(user, caller, id, name.equals("finish")));
            }
        }
        Event e = event(m, user);
        if (e != null) {
            // to a session in the room, or to the account
            Consumer<Decider> decided = m.getType() == Message.Type.groupchat ? d -> d.stands(user, e) : d -> d.arrived(user, e);
            if (Event.isRoutedAgain(m.getElement(), server.domain())) {
                lanes.later(user, ENDED_MS, decided); // Openfire 5.1 does it while the session that ends is there still
            } else {
                lanes.submit(user, decided);
            }
        }
    }

    /** A message was handed to a session: held for resumption, it is a push now; else if not acknowledged in time. */
    private void sent(Message m, LocalClientSession s) {
        String user = s.getAddress().getNode();
        String resource = s.getAddress().getResource();
        Event e = event(m, user);
        if (e == null) {
            return;
        }
        if (s.isDetached()) {
            lanes.submit(user, d -> d.queued(user, resource, e));
            return;
        }
        if (e.kind() == Event.Kind.OTHER && !(e.encrypted() && "1".equals(e.any()))) {
            return;
        }
        Settings settings = Settings.current();
        long wait = e.kind() == Event.Kind.CALL ? settings.unackedCallMs() : settings.unackedMessageMs();
        Packet copy = server.queued(s, m);
        if (copy == null) {
            return;
        }
        if (wait > 0 && Settings.asksEachTime()) {
            lanes.later(user, wait, d -> {
                // a session that ended since has its messages routed again
                if (server.holds(s, copy) && server.session(user, resource) == s
                    && (e.kind() != Event.Kind.OTHER || d.wantsSealed(user, resource))) {
                    if (!s.isDetached()) {
                        server.track(s).away = copy;
                    }
                    d.queued(user, resource, e);
                }
            });
        } else {
            server.track(s).unsure = copy;
        }
    }

    /**
     * What a client that said it is inactive (XEP-0352) needs now and Openfire
     * would keep back: an album's announcement, and the account's own read
     * position, by which a device hears of a chat read on another.
     */
    private void pastInactivity(Message m, LocalClientSession s) throws PacketRejectedException {
        if (s.getCsiManager().isActive()) {
            return;
        }
        Element items = Xml.child(Xml.child(m.getElement(), "event", Xml.PUBSUB_EVENT), "items", Xml.PUBSUB_EVENT);
        boolean position = items != null && Xml.MDS.equals(items.attributeValue("node")) && m.getFrom() != null
            && m.getFrom().getResource() == null && account(s).equals(Jids.key(m.getFrom()));
        if (!position && !(m.getBody() == null && Xml.has(m.getElement(), "file-sharing", Xml.SFS))) {
            return;
        }
        try {
            s.pushPackets(List.of(m.createCopy()));
        } catch (UnauthorizedException e) {
            Log.debug("Not sent past the client's inactivity", e);
            return;
        }
        sent(m, s);
        throw new PacketRejectedException("sent already");
    }

    private void active(LocalClientSession client, Activity activity) {
        String user = client.getAddress().getNode();
        if (activity != null && store.knows(user)) {
            String resource = client.getAddress().getResource();
            lanes.submit(user, d -> d.active(user, resource, activity));
        }
    }

    /**
     * A message from an account's bare address comes from no client of it: a
     * gateway sends it in the user's name (XEP-0356), who wrote or read in the
     * other network's own app. Read is read, on every device here; but
     * whether they are still at it is not known, and the resource "", which
     * is never there, holds no push.
     */
    private void said(Message m) {
        JID from = m.getFrom();
        if (from == null || from.getNode() == null || from.getResource() != null || !server.domain().equals(Jids.key(from.getDomain()))) {
            return;
        }
        String user = from.getNode();
        Activity activity = store.knows(user) ? Activity.of(m.getElement(), user + "@" + server.domain()) : null;
        if (activity != null) {
            lanes.submit(user, d -> d.active(user, "", activity));
        }
    }

    /** A read position published, a contact removed. */
    private void request(IQ iq, LocalClientSession client) {
        String own = account(client);
        if (iq.getTo() != null && !own.equals(Jids.key(iq.getTo())) && !server.domain().equals(Jids.key(iq.getTo()))) {
            return;
        }
        active(client, Activity.ofIq(iq.getElement()));
        Element roster = iq.getElement().element(QName.get("query", "jabber:iq:roster"));
        if (roster != null) {
            roster.elements("item").stream().limit(10).filter(i -> "remove".equals(i.attributeValue("subscription")))
                .forEach(i -> answered(client, Jids.key(i.attributeValue("jid"))));
        }
    }

    /** The user's bookmarks changed: a room left for good is asked about anew. */
    private void changed(IQ iq, String user) {
        Element pubsub = Xml.child(iq.getElement(), "pubsub", Xml.PUBSUB);
        if (pubsub != null && pubsub.elements().stream().anyMatch(e -> Xml.BOOKMARKS.equals(e.attributeValue("node")))) {
            lanes.submit(user, d -> d.bookmarked(user));
        }
    }

    private void presence(Presence p, LocalClientSession client) {
        if (client != null && (p.getType() == Presence.Type.subscribed || p.getType() == Presence.Type.unsubscribed)
            && p.getTo() != null) {
            answered(client, Jids.key(p.getTo()));
        }
        String room = client != null && p.getTo() != null && p.getType() == null && Xml.has(p.getElement(), "x", Xml.MUC) ? Jids.key(p.getTo()) : null;
        if (room != null && store.knows(client.getAddress().getNode())) {
            String name = client.getAddress().getNode();
            lanes.submit(name, d -> d.enters(name, room));
        }
        String user = p.getType() == Presence.Type.subscribe && p.getFrom() != null ? user(p) : null;
        // the roster, as Openfire reads it here itself a moment later
        if (user != null && server.isNewRequest(user, p.getFrom())) {
            String from = p.getFrom().toString();
            Element nick = Xml.child(p.getElement(), "nick", Xml.NICK);
            String name = nick == null ? null : Event.capped(nick.getText(), Event.NAME_MAX);
            String status = Event.capped(p.getStatus(), 200);
            lanes.submit(user, d -> d.asked(user, from, name, status));
        }
    }

    private void answered(LocalClientSession client, String requester) {
        String user = client.getAddress().getNode();
        if (requester != null && store.knows(user)) {
            lanes.submit(user, d -> d.answeredRequest(user, requester));
        }
    }
}
