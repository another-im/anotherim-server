/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.Module;
import im.another.openfire.server.common.Addresses;
import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.common.Sql;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.muc.MUCEventDelegate;
import org.jivesoftware.openfire.muc.MUCEventDispatcher;
import org.jivesoftware.openfire.muc.MUCEventListener;
import org.jivesoftware.openfire.muc.MUCRoom;
import org.jivesoftware.openfire.muc.MultiUserChatService;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.util.TaskEngine;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;

import java.time.Duration;
import java.util.HashMap;
import java.util.Map;
import java.util.TimerTask;

/**
 * The proof of work outside the registration's own form: its web page (Page) and the rooms behind a CAPTCHA (Door).
 * Properties: plugin.anotherim.register.pow is the difficulty here too, 0 none, and then no room asks;
 * plugin.anotherim.captcha.url, the page's address without the challenge's id, when it is not
 * https://DOMAIN:PORT/captcha, the port that of Openfire's web clients.
 */
public class CaptchaModule implements Module, MUCEventListener {
    private static final Logger Log = LoggerFactory.getLogger(CaptchaModule.class);
    private static final Duration LOOK = Duration.ofSeconds(5);

    private final Challenges challenges;
    private final Page page;
    private final Map<MultiUserChatService, AnswerHandler> services = new HashMap<>();
    private Door door;
    private TimerTask clock;

    public CaptchaModule(Challenges challenges, Page page) {
        this.challenges = challenges;
        this.page = page;
    }

    @Override
    public String name() {
        return "captcha";
    }

    @Override
    public void start() throws Exception {
        if (!Sql.available(Log, "Rooms behind a CAPTCHA are off, and there is no web page for the proof of work.")) {
            return;
        }
        page.start();
        clock = new TimerTask() {
            @Override
            public void run() {
                try {
                    challenges.expire(Hashcash.now());
                } catch (RuntimeException e) {
                    Log.error("The end of a challenge failed", e);
                }
            }
        };
        TaskEngine.getInstance().schedule(clock, LOOK, LOOK);

        Protected chosen = new Protected();
        chosen.load();
        Map<String, MultiUserChatService> domains = new HashMap<>();
        for (MultiUserChatService service : XMPPServer.getInstance().getMultiUserChatManager().getMultiUserChatServices()) {
            if (service.getMUCDelegate() != null) {
                Log.warn("The rooms of {} have a delegate already: none of them can be behind a CAPTCHA", service.getServiceDomain());
                continue;
            }
            domains.put(service.getServiceDomain(), service);
        }
        Rooms rooms = new OpenfireRooms(domains);
        door = new Door(challenges, chosen, rooms, page::url, CaptchaModule::guest,
            () -> Hashcash.digits(Settings.number("register.pow", 6)), Hashcash::now);
        for (MultiUserChatService service : domains.values()) {
            AnswerHandler answers = new AnswerHandler(challenges, rooms);
            service.addIQHandler(answers);
            service.setMUCDelegate(new Gate(door));
            services.put(service, answers);
        }
        MUCEventDispatcher.addListener(this);
        InterceptorManager.getInstance().addInterceptor(door);
    }

    /** Whether ROOM would hold USER's join for a proof of work. */
    public boolean asks(JID room, JID user) {
        return door != null && !door.mayEnter(room, user);
    }

    /** With the plugin gone the rooms are open: nothing is left to ask with. */
    @Override
    public void stop() {
        if (door != null) {
            InterceptorManager.getInstance().removeInterceptor(door);
            MUCEventDispatcher.removeListener(this);
        }
        services.forEach((service, answers) -> {
            service.setMUCDelegate(null);
            service.removeIQHandler(answers);
        });
        services.clear();
        if (clock != null) {
            TaskEngine.getInstance().cancelScheduledTask(clock);
        }
        page.stop();
    }

    /** A guest's address: names cost a guest nothing. Null for an account. */
    private static String guest(JID user) {
        ClientSession session = XMPPServer.getInstance().getSessionManager().getSession(user);
        return session != null && session.isAnonymousUser() ? Addresses.of(session) : null;
    }

    /** The room asks it first of all at every join, under its lock. All else is as without a delegate. */
    private static final class Gate extends MUCEventDelegate {
        private final Door door;

        Gate(Door door) {
            this.door = door;
        }

        @Override
        public boolean joiningRoom(MUCRoom room, JID user) {
            return door.mayEnter(room.getJID(), user);
        }

        @Override
        public InvitationResult sendingInvitation(MUCRoom room, JID invitee, JID inviter, String message) {
            return InvitationResult.HANDLED_BY_OPENFIRE;
        }

        @Override
        public InvitationRejectionResult sendingInvitationRejection(MUCRoom room, JID to, JID from, String reason) {
            return InvitationRejectionResult.HANDLED_BY_OPENFIRE;
        }

        @Override
        public Map<String, String> getRoomConfig(String roomName) {
            return null;
        }

        @Override
        public boolean destroyingRoom(String roomName, JID user) {
            return true;
        }

        @Override
        public boolean shouldRecreate(String roomName, JID user) {
            return false;
        }
    }

    /** A name used again is another room, also when the plugin was away as the first one went. */
    @Override
    public void roomCreated(long id, JID room) {
        door.forget(room);
    }

    @Override
    public void roomDestroyed(long id, JID room) {
        door.forget(room);
    }

    @Override
    public void occupantLeft(JID room, JID user, String nickname) {
        door.left(room, user);
    }

    @Override
    public void roomClearChatHistory(long id, JID room) {
    }

    @Override
    public void occupantJoined(JID room, JID user, String nickname) {
    }

    @Override
    public void occupantNickKicked(JID room, String nickname) {
    }

    @Override
    public void nicknameChanged(JID room, JID user, String before, String after) {
    }

    @Override
    public void messageReceived(JID room, JID user, String nickname, Message message) {
    }

    @Override
    public void privateMessageRecieved(JID to, JID from, Message message) {
    }

    @Override
    public void roomSubjectChanged(JID room, JID user, String subject) {
    }
}
