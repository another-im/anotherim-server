/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.dom4j.Element;
import org.jivesoftware.openfire.SessionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.muc.Affiliation;
import org.jivesoftware.openfire.muc.MUCOccupant;
import org.jivesoftware.openfire.muc.MUCRoom;
import org.jivesoftware.openfire.muc.MultiUserChatService;
import org.jivesoftware.openfire.privacy.PrivacyList;
import org.jivesoftware.openfire.privacy.PrivacyListManager;
import org.jivesoftware.openfire.roster.RosterItem;
import org.jivesoftware.openfire.pep.PEPService;
import org.jivesoftware.openfire.pubsub.LeafNode;
import org.jivesoftware.openfire.pubsub.PublishedItem;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.streammanagement.StreamManager;
import org.jivesoftware.openfire.user.UserNotFoundException;
import org.jivesoftware.util.JiveGlobals;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.component.IQResultListener;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.Collection;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;
import java.util.WeakHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Predicate;
import java.util.stream.Collectors;

/** Openfire, as the decisions see it. */
final class OpenfireServer implements Server {
    private static final Logger Log = LoggerFactory.getLogger(OpenfireServer.class);
    /** Answers waited for at once; a push past it goes too, its answer unread. */
    private static final int ANSWERS = 2000;
    private static final int OCCUPANTS = 2000;
    /** How far back in the queue a message just sent is looked for. */
    private static final int TAIL = 64;
    private static final String BOOKMARKS = "urn:xmpp:bookmarks:1";

    private final XMPPServer server = XMPPServer.getInstance();
    private final SessionManager sessions = server.getSessionManager();
    private final String xmppDomain = server.getServerInfo().getXMPPDomain();
    private final String domain = Jids.key(xmppDomain);
    private final byte[] secret = Settings.collapseSecret();
    private final Map<LocalClientSession, Track> tracks = Collections.synchronizedMap(new WeakHashMap<>());
    /** What is added to the computer's running time to have today's: that one is never set back. */
    private final long begun = System.currentTimeMillis() - System.nanoTime() / 1_000_000;
    private final Occupants occupants = new Occupants();
    private final AtomicInteger waiting = new AtomicInteger();
    /** StreamManager's getUnacknowledgedStanzas(); of a released Openfire, which has none yet, the queue itself. Null where neither is. */
    private final Method unacknowledged = unacknowledged();
    private final Field queue = unacknowledged == null ? queue() : null;
    private volatile Lanes lanes;
    private volatile boolean stamps;

    private static Method unacknowledged() {
        try {
            return StreamManager.class.getMethod("getUnacknowledgedStanzas");
        } catch (NoSuchMethodException e) {
            return null;
        }
    }

    private static Field queue() {
        try {
            Field queue = StreamManager.class.getDeclaredField("unacknowledgedServerStanzas");
            queue.setAccessible(true);
            return queue;
        } catch (ReflectiveOperationException | RuntimeException e) {
            Log.warn("This Openfire does not show the messages a client has not acknowledged: a phone frozen by its system is not pushed while its session lasts.");
            return null;
        }
    }

    void lanes(Lanes lanes) {
        this.lanes = lanes;
    }

    @Override
    public long now() {
        return begun + System.nanoTime() / 1_000_000;
    }

    @Override
    public long wall() {
        return System.currentTimeMillis();
    }

    @Override
    public String domain() {
        return domain;
    }

    /** The domains that hold no rooms: a wrapper of a room's message is taken from neither. */
    Predicate<String> notRooms() {
        String pubsub = Jids.key(server.getPubSubModule().getServiceDomain());
        return d -> d.equals(domain) || d.equals(pubsub);
    }

    /**
     * Whether one-to-one messages carry the account's own archive id: the
     * monitoring plugin gives it and takes off a forged one, Openfire alone
     * does neither.
     */
    boolean stamps() {
        return stamps;
    }

    void look() {
        stamps = server.getPluginManager().isLoaded("monitoring")
            && JiveGlobals.getBooleanProperty("conversation.messageArchiving", false);
    }

    /**
     * What no plugin is told of a session with a registration: that its client is active again (XEP-0352), or its connection
     * gone.
     */
    void lookAtSessions() {
        Map<LocalClientSession, Track> all;
        synchronized (tracks) {
            all = new HashMap<>(tracks);
        }
        all.forEach((s, t) -> {
            boolean active = s.getCsiManager().isActive();
            if (active && t.idle && !s.isDetached()) {
                JID a = s.getAddress();
                lanes.submit(a.getNode(), d -> d.inUse(a.getNode(), a.getResource()));
            }
            t.idle = !active;
            t.look(s);
        });
    }

    // ---- sessions ---------------------------------------------------------

    LocalClientSession session(String username, String resource) {
        return resource.isEmpty() ? null
            : sessions.getSession(new JID(username, xmppDomain, resource, true)) instanceof LocalClientSession s ? s : null;
    }

    @Override
    public Device device(String username, String resource) {
        LocalClientSession s = session(username, resource);
        if (s == null) {
            return Device.NONE;
        }
        if (s.isDetached()) {
            return Device.HELD;
        }
        Track t = tracks.get(s);
        Packet away = t == null ? null : t.away;
        if (away == null) {
            return Device.ACTIVE;
        }
        if (holds(s, away)) {
            return Device.AWAY;
        }
        t.away = null;
        return Device.ACTIVE;
    }

    Track track(LocalClientSession session) {
        synchronized (tracks) {
            return tracks.computeIfAbsent(session, s -> {
                JID address = s.getAddress();
                Track t = new Track(s, copy -> holds(s, copy), () -> lanes.submit(address.getNode(),
                    d -> d.wake(address.getNode(), address.getResource())));
                s.getStreamManager().addTerminationDelegate(t);
                return t;
            });
        }
    }

    @Override
    public void registered(String username, String resource, boolean has) {
        LocalClientSession s = session(username, resource);
        if (s != null && has) {
            track(s).registered = true;
        } else if (s != null) {
            Track t = tracks.get(s);
            if (t != null) {
                t.registered = false;
            }
        }
    }

    /** Openfire's sessions keep nothing of the plugin's. */
    void forgetSessions() {
        synchronized (tracks) {
            tracks.forEach((s, t) -> s.getStreamManager().removeTerminationDelegate(t));
            tracks.clear();
        }
    }

    /** The stanzas the client has not acknowledged (XEP-0198), Openfire's own copies, the oldest first. */
    private List<?> unacknowledged(LocalClientSession s) {
        StreamManager manager = s.getStreamManager();
        if (!manager.isEnabled()) {
            return List.of();
        }
        try {
            if (unacknowledged != null) {
                return (List<?>) unacknowledged.invoke(manager);
            }
            if (queue != null) {
                synchronized (manager) { // as the released Openfire guards it
                    return ((Collection<?>) queue.get(manager)).stream().map(p -> ((StreamManager.UnackedPacket) p).packet).toList();
                }
            }
        } catch (ReflectiveOperationException | RuntimeException | LinkageError e) {
            Log.warn("The unacknowledged stanzas are not read: {}", e.toString());
        }
        return List.of();
    }

    /** The queue's own copy of a message just sent, or null when it is not there. */
    Packet queued(LocalClientSession s, Message sent) {
        List<?> all = unacknowledged(s);
        for (int i = all.size() - 1, last = i - TAIL; i >= 0 && i > last; i--) {
            if (all.get(i) instanceof Message m && Objects.equals(m.getID(), sent.getID())
                && Objects.equals(m.getElement().attributeValue("from"), sent.getElement().attributeValue("from"))) {
                return m;
            }
        }
        return null;
    }

    /** Whether the client has yet to acknowledge that copy. It stays the same one when the session is resumed. */
    boolean holds(LocalClientSession s, Packet copy) {
        return unacknowledged(s).stream().anyMatch(p -> p == copy);
    }

    // ---- names ------------------------------------------------------------

    private RosterItem rosterItem(String username, String contact) {
        JID jid = Jids.parse(contact);
        try {
            return jid == null ? null : server.getRosterManager().getRoster(username).getRosterItem(jid.asBareJID());
        } catch (UserNotFoundException e) {
            return null;
        }
    }

    @Override
    public String rosterName(String username, String contact) {
        RosterItem item = rosterItem(username, contact);
        return item == null ? null : item.getNickname();
    }

    /** Whether a subscription request is a new question to the user, by their roster as it is before it. */
    boolean isNewRequest(String username, JID from) {
        if (from.getNode() != null) {
            // a transport's user: the client approves those by itself
            RosterItem transport = rosterItem(username, from.getDomain());
            if (transport != null && isSeen(transport)
                && server.getRoutingTable().hasComponentRoute(new JID(null, from.getDomain(), null, true))) {
                return false;
            }
        }
        RosterItem item = rosterItem(username, from.toBareJID());
        return item == null || !isSeen(item) && item.getAskStatus() != RosterItem.ASK_SUBSCRIBE
            && item.getSubStatus() != RosterItem.SUB_FROM && item.getRecvStatus() != RosterItem.RECV_SUBSCRIBE;
    }

    /** The user is subscribed to the contact. */
    private static boolean isSeen(RosterItem item) {
        return item.getSubStatus() == RosterItem.SUB_TO || item.getSubStatus() == RosterItem.SUB_BOTH;
    }

    /** The user's bookmarks (XEP-0402); null when they have none yet or it cannot be told. Openfire asks its database unless it remembers them. */
    private LeafNode bookmarks(String username) {
        try {
            PEPService pep = server.getIQPEPHandler().getServiceManager().getPEPService(new JID(username, xmppDomain, null, true), false);
            return pep != null && pep.getNode(BOOKMARKS) instanceof LeafNode node ? node : null;
        } catch (RuntimeException e) {
            Log.debug("No bookmarks read", e);
            return null;
        }
    }

    /** The bookmark of a room, its {@code <conference/>}; null for none, or one that cannot be read. */
    private static Element bookmark(LeafNode node, String room) {
        try {
            PublishedItem item = node == null ? null : node.getPublishedItem(room);
            return item == null ? null : item.getPayload();
        } catch (RuntimeException e) {
            Log.debug("No bookmark read", e);
            return null;
        }
    }

    @Override
    public String bookmarkName(String username, String room) {
        Element conference = bookmark(bookmarks(username), room);
        return conference == null ? null : conference.attributeValue("name");
    }

    @Override
    public Bookmark bookmark(String username, String room) {
        LeafNode node = bookmarks(username);
        Element conference = bookmark(node, room);
        return node == null ? Bookmark.UNKNOWN : conference == null ? Bookmark.NONE
            : Registration.isTrue(conference.attributeValue("autojoin")) ? Bookmark.ENTERED : Bookmark.KEPT;
    }

    @Override
    public boolean letsIn(String username, String room) {
        MUCRoom r = room(room);
        if (r == null) {
            return true;
        }
        Affiliation affiliation = r.getAffiliation(new JID(username, xmppDomain, null, true));
        return affiliation != Affiliation.outcast && (affiliation != Affiliation.none || !r.isMembersOnly());
    }

    @Override
    public Set<String> present(String room) {
        MUCRoom r = room(room);
        return r == null ? null : r.getOccupants().stream().map(MUCOccupant::getUserAddress)
            .filter(a -> a != null && a.getNode() != null && xmppDomain.equals(a.getDomain()))
            .map(a -> a.getNode() + "/" + a.getResource()).collect(Collectors.toSet());
    }

    private MUCRoom room(String room) {
        JID jid = Jids.parse(room);
        if (jid == null || jid.getNode() == null) {
            return null;
        }
        MultiUserChatService service = server.getMultiUserChatManager().getMultiUserChatService(jid);
        // Openfire finds the service by the subdomain alone
        return service == null || !service.getServiceDomain().equals(jid.getDomain()) ? null : service.getChatRoom(jid.getNode());
    }

    @Override
    public String occupantId(String room, String username) {
        MUCRoom r = room(room);
        return r == null ? occupants.occupantId(room, username, now()) : r.generateOccupantId(new JID(username, xmppDomain, null, true));
    }

    @Override
    public Set<String> ownNicks(String room, String username) {
        return occupants.nicks(room, username, now());
    }

    /** A presence was sent to a user's session. */
    void told(String username, String resource, Presence p) {
        occupants.told(username, resource, p, now());
    }

    @Override
    public List<String> occupants(String room) {
        MUCRoom r = room(room);
        return r == null ? null : r.getOccupants().stream().limit(OCCUPANTS).map(MUCOccupant::getNickname).toList();
    }

    @Override
    public boolean blocksAnybody(String username) {
        return PrivacyListManager.getInstance().getDefaultPrivacyList(username) != null;
    }

    @Override
    public boolean isBlocked(String username, String from, boolean presence) {
        PrivacyList list = PrivacyListManager.getInstance().getDefaultPrivacyList(username);
        if (list == null) {
            return false;
        }
        Packet stanza = presence ? new Presence(Presence.Type.subscribe) : new Message();
        stanza.setFrom(from);
        stanza.setTo(new JID(username, xmppDomain, null, true));
        return list.shouldBlockPacket(stanza);
    }

    // ---- App Servers ------------------------------------------------------

    @Override
    public boolean isAway(String serviceDomain) {
        return serviceDomain.endsWith("." + xmppDomain)
            && !server.getRoutingTable().hasComponentRoute(new JID(null, serviceDomain, null, true));
    }

    @Override
    public boolean isComponent(String component) {
        return sessions.getComponentSession(component) != null;
    }

    @Override
    public byte[] collapseSecret() {
        return secret;
    }

    @Override
    public void publish(Registration r, Element form, boolean told) {
        IQ iq = publishIq(r, form, xmppDomain);
        if (waiting.get() < ANSWERS) {
            waiting.incrementAndGet();
            server.getIQRouter().addIQResultListener(iq.getID(), new Answer(r));
        }
        LocalClientSession s = told ? session(r.username, r.resource) : null;
        Track t = s != null && s.isDetached() ? tracks.get(s) : null;
        if (t != null) {
            t.pushedAt = System.currentTimeMillis();
        }
        server.getIQRouter().route(iq);
        Log.debug("Pushed for {}: {}", r.username, r);
    }

    /** The XEP-0357 publish, from the server's own domain, its id not to be guessed. */
    static IQ publishIq(Registration r, Element form, String domain) {
        IQ iq = new IQ(IQ.Type.set, UUID.randomUUID().toString());
        iq.setFrom(domain);
        iq.setTo(r.service);
        Element pubsub = iq.setChildElement("pubsub", Xml.PUBSUB);
        Element notification = pubsub.addElement("publish").addAttribute("node", r.node)
            .addElement("item").addElement("notification", Xml.PUSH);
        if (form != null) {
            notification.add(form);
        }
        if (r.options != null) {
            pubsub.addElement("publish-options").add(r.options.createCopy());
        }
        return iq;
    }

    private final class Answer implements IQResultListener {
        private final Registration r;

        Answer(Registration r) {
            this.r = r;
        }

        @Override
        public void receivedAnswer(IQ answer) {
            waiting.decrementAndGet();
            Element error = answer.getType() == IQ.Type.error ? Xml.own(answer.getElement(), "error") : null;
            if (error == null) {
                return;
            }
            String from = answer.getFrom() == null ? "" : answer.getFrom().toString();
            // not by PacketError, which throws at a condition it has not heard of, policy-violation among them
            String type = error.attributeValue("type", "");
            String condition = Xml.condition(error);
            Log.debug("{} answers a push: {} {}", from, type, condition);
            if (Decider.isRefusal(r, from, type, condition)) {
                lanes.submit(r.username, d -> d.answered(r, from, type, condition));
            }
        }

        @Override
        public void answerTimeout(String id) {
            waiting.decrementAndGet();
        }
    }
}
