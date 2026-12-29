/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import im.another.openfire.server.Module;
import im.another.openfire.server.captcha.CaptchaModule;
import im.another.openfire.server.common.Kicks;
import im.another.openfire.server.common.Lost;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.common.Worker;
import org.jivesoftware.openfire.IQHandlerInfo;
import org.jivesoftware.openfire.RoutingTable;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.container.Plugin;
import org.jivesoftware.openfire.container.PluginListener;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.event.UserEventListener;
import org.jivesoftware.openfire.handler.IQHandler;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.muc.Affiliation;
import org.jivesoftware.openfire.muc.MUCEventDispatcher;
import org.jivesoftware.openfire.muc.MUCEventListener;
import org.jivesoftware.openfire.muc.MUCRoom;
import org.jivesoftware.openfire.muc.MultiUserChatService;
import org.jivesoftware.openfire.session.Session;
import org.jivesoftware.openfire.user.User;
import org.jivesoftware.openfire.user.UserManager;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;

import java.sql.SQLException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.locks.Lock;

/** MUC/Sub for Openfire's own rooms (Following). */
public final class MucSubModule implements Module, MUCEventListener, PacketInterceptor, UserEventListener {
    private static final Logger Log = LoggerFactory.getLogger(MucSubModule.class);
    /** Lines that wait for one of the threads; each may go to many. */
    private static final int LINES = 5_000;
    private static final long BYTES = 16L << 20;
    private static final int THREADS = 4;
    private static final int STOP_SECONDS = 10;

    private final CaptchaModule captcha;
    private final Map<String, MultiUserChatService> services = new HashMap<>();
    private final Map<MultiUserChatService, Requests> handlers = new HashMap<>();
    private Followers followers;
    private Following following;
    private final List<Worker> lines = new ArrayList<>();
    private final List<Waiting> waiting = new ArrayList<>();
    private final Lost lost = new Lost(Log, "Too much to send at once: {} lines did not go to the rooms' followers; the rooms' archives have them");
    private Worker seats;
    /** A line it takes is seen by no plugin behind it, and push has to see one from outside: the last is this one again. */
    private final PluginListener later = new PluginListener() {
        @Override
        public void pluginCreated(String name, Plugin plugin) {
            if (name.equals("devicepush")) {
                InterceptorManager.getInstance().removeInterceptor(MucSubModule.this);
                InterceptorManager.getInstance().addInterceptor(MucSubModule.this);
            }
        }

        @Override
        public void pluginDestroyed(String name, Plugin plugin) {
        }
    };

    public MucSubModule(CaptchaModule captcha) {
        this.captcha = captcha;
    }

    @Override
    public String name() {
        return "mucsub";
    }

    @Override
    public void start() throws Exception {
        if (!Sql.available(Log, "Rooms cannot be followed (MUC/Sub): a closed app is not rung for them.")) {
            return;
        }
        XMPPServer xmpp = XMPPServer.getInstance();
        String domain = xmpp.getServerInfo().getXMPPDomain();
        followers = new Followers();
        followers.open();
        following = new Following(followers, user -> domain.equals(user.getDomain()),
            user -> UserManager.getInstance().isRegisteredUser(user.asBareJID(), false),
            MucSubModule::isOnline, xmpp.getPacketRouter()::route, System::currentTimeMillis);
        for (int i = 0; i < THREADS; i++) {
            lines.add(new Worker("mucsub-" + i, LINES));
            waiting.add(new Waiting(BYTES));
        }
        for (MultiUserChatService service : xmpp.getMultiUserChatManager().getMultiUserChatServices()) {
            Requests handler = new Requests(service);
            services.put(service.getServiceDomain(), service);
            handlers.put(service, handler);
            service.addIQHandler(handler);
            service.addExtraFeature(Following.NAMESPACE);
        }
        MUCEventDispatcher.addListener(this);
        UserEventDispatcher.addListener(this);
        InterceptorManager.getInstance().addInterceptor(this);
        xmpp.getPluginManager().addPluginListener(later);
        if (FormerSeats.any()) {
            followers.seatsAreThere(domain);
            seats = new Worker("mucsub-seats", 1);
            seats.submit(new FormerSeats(followers, domain, (username, room) -> mayTakeOver(new JID(username, domain, null, true), room))::takeOver);
        }
        Log.info("The rooms of {} can be followed", services.keySet());
    }

    @Override
    public void stop() {
        if (following == null) {
            return;
        }
        XMPPServer.getInstance().getPluginManager().removePluginListener(later);
        InterceptorManager.getInstance().removeInterceptor(this);
        UserEventDispatcher.removeListener(this);
        MUCEventDispatcher.removeListener(this);
        handlers.forEach((service, handler) -> {
            service.removeExtraFeature(Following.NAMESPACE);
            service.removeIQHandler(handler);
        });
        handlers.clear();
        services.clear();
        if (seats != null) {
            seats.stop();
        }
        long until = System.nanoTime() + STOP_SECONDS * 1_000_000_000L;
        int left = 0;
        for (Worker worker : lines) {
            left += worker.stop((int) Math.max(1, (until - System.nanoTime()) / 1_000_000_000L));
        }
        lines.clear();
        waiting.clear();
        if (left > 0) {
            Log.warn("{} lines did not go to the rooms' followers before the stop; the rooms' archives have them", left);
        }
        following = null;
    }

    /** Whether a session takes what comes to the bare address, one held for resumption too. */
    private static boolean isOnline(JID user) {
        RoutingTable routes = XMPPServer.getInstance().getRoutingTable();
        return routes.getRoutes(user.asBareJID(), null).stream().map(routes::getClientRoute)
            .anyMatch(s -> s != null && s.getPresence().isAvailable() && s.getPresence().getPriority() >= 0);
    }

    private Room room(JID address) {
        MultiUserChatService service = address.getNode() == null ? null : services.get(address.getDomain());
        MUCRoom room = service == null ? null : service.getChatRoom(address.getNode());
        return room == null ? null : new OpenfireRoom(room, captcha::asks);
    }

    /** Whoever had been in the room, but for a stranger where a password is asked for: which one he knew nobody wrote down. */
    private boolean mayTakeOver(JID user, String address) {
        Room room = room(new JID(address));
        Affiliation affiliation = room == null ? Affiliation.outcast : room.affiliation(user);
        return affiliation != Affiliation.outcast && UserManager.getInstance().isRegisteredUser(user, false)
            && (affiliation != Affiliation.none || !room.isMembersOnly() && room.password() == null && !following.isFull(room, user))
            && followers.by(user.toBareJID()).size() < Following.MAX_ROOMS;
    }

    // ---- the requests ---------------------------------------------------------

    private final class Requests extends IQHandler {
        private static final IQHandlerInfo INFO = new IQHandlerInfo("subscribe", Following.NAMESPACE);
        private final MultiUserChatService service;

        Requests(MultiUserChatService service) {
            super("MUC/Sub");
            this.service = service;
        }

        @Override
        public IQHandlerInfo getInfo() {
            return INFO;
        }

        @Override
        public IQ handleIQ(IQ iq) {
            if (iq.isResponse()) {
                return null;
            }
            if (iq.getTo().getNode() == null) {
                return following.handle(iq, null);
            }
            Lock lock = service.getChatRoomLock(iq.getTo().getNode());
            lock.lock();
            try {
                return following.handle(iq, room(iq.getTo()));
            } finally {
                lock.unlock();
            }
        }
    }

    // ---- the lines ------------------------------------------------------------

    /** Under the room's lock: who is in it is asked here, the rest is the worker's. */
    @Override
    public void messageReceived(JID roomJID, JID user, String nickname, Message message) {
        if (message == null || !followers.any(roomJID.toBareJID()) || !Following.saysSomething(message)) {
            return;
        }
        Room room = room(roomJID);
        if (room != null) {
            Set<String> here = room.here();
            Message line = message.createCopy();
            Following now = following;
            // a room's lines keep to one thread, in their order
            int thread = Math.floorMod(room.address().hashCode(), THREADS);
            Waiting others = waiting.get(thread);
            long weight = Waiting.weight(line.getElement(), here.size());
            if (!others.enter(weight)) {
                lost.one();
            } else if (!lines.get(thread).submit(() -> {
                try {
                    now.out(room, line, here, user);
                } finally {
                    others.leave(weight);
                }
            })) {
                others.leave(weight);
                lost.one();
            }
        }
    }

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed) throws PacketRejectedException {
        if (!incoming || processed || packet.getTo() == null || packet.getFrom() == null) {
            return;
        }
        boolean said = false;
        try {
            if (packet instanceof Presence presence) {
                String room = presence.getFrom().toBareJID();
                if (presence.getType() == Presence.Type.unavailable && services.containsKey(presence.getFrom().getDomain()) && Kicks.isKick(presence)) {
                    followers.remove(room, presence.getTo().toBareJID());
                }
            } else if (packet instanceof Message message && message.getType() == Message.Type.error) {
                if (message.getFrom().getResource() == null && services.containsKey(message.getTo().getDomain())) {
                    following.refused(message.getTo(), message.getFrom());
                }
            } else if (packet instanceof Message message) {
                said = message.getType() == Message.Type.groupchat && message.getTo().getResource() == null
                    && followers.get(message.getTo().toBareJID(), message.getFrom().toBareJID()) != null && say(message);
            }
        } catch (SQLException | RuntimeException e) {
            // Openfire would log the stanza with it
            Log.error("A stanza is not looked at: {} at {}", e.getClass().getName(), e.getStackTrace().length == 0 ? "" : e.getStackTrace()[0]);
        }
        if (said) {
            throw new PacketRejectedException(); // without a word nobody is told: the room has it, or its refusal went out
        }
    }

    /** A follower's line; false leaves it to Openfire, as the subject and what another server's half of a room says. */
    private boolean say(Message message) {
        MultiUserChatService service = services.get(message.getTo().getDomain());
        if (service == null || !message.getElement().elements("fmuc").isEmpty()) {
            return false;
        }
        Lock lock = service.getChatRoomLock(message.getTo().getNode());
        lock.lock();
        try {
            MUCRoom room = service.getChatRoom(message.getTo().getNode());
            if (room == null || room.getRoomHistory().isSubjectChangeRequest(message)
                || !following.in(new OpenfireRoom(room, captcha::asks), message)) {
                return false;
            }
            service.syncChatRoom(room);
            return true;
        } finally {
            lock.unlock();
        }
    }

    // ---- the ends -------------------------------------------------------------

    private interface End {
        void run() throws SQLException;
    }

    private static void ended(End end) {
        try {
            end.run();
        } catch (SQLException e) {
            Log.error("The end of a subscription is not written: {}", e.getSQLState());
        }
    }

    @Override
    public void roomDestroyed(long roomID, JID roomJID) {
        ended(() -> followers.removeRoom(roomJID.toBareJID()));
    }

    /** A name used again is another room, also when the plugin was away as the first one went. */
    @Override
    public void roomCreated(long roomID, JID roomJID) {
        ended(() -> followers.removeRoom(roomJID.toBareJID()));
    }

    /** An account is gone, and follows nothing. */
    public void forget(String username) {
        ended(() -> followers.removePerson(XMPPServer.getInstance().createJID(username, null).toBareJID()));
    }

    @Override
    public void userDeleting(User user, Map<String, Object> params) {
        forget(user.getUsername());
    }

    @Override
    public void userCreated(User user, Map<String, Object> params) {
    }

    @Override
    public void userModified(User user, Map<String, Object> params) {
    }

    @Override
    public void roomClearChatHistory(long roomID, JID roomJID) {
    }

    @Override
    public void occupantJoined(JID roomJID, JID user, String nickname) {
    }

    @Override
    public void occupantLeft(JID roomJID, JID user, String nickname) {
    }

    @Override
    public void occupantNickKicked(JID roomJID, String nickname) {
    }

    @Override
    public void nicknameChanged(JID roomJID, JID user, String oldNickname, String newNickname) {
    }

    @Override
    public void privateMessageRecieved(JID toJID, JID fromJID, Message message) {
    }

    @Override
    public void roomSubjectChanged(JID roomJID, JID user, String newSubject) {
    }
}
