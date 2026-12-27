/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.register;

import im.another.openfire.server.Module;
import im.another.openfire.server.captcha.Asker;
import im.another.openfire.server.captcha.Challenges;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.common.StreamFeatures;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.commands.AdHocCommandHandler;
import org.jivesoftware.openfire.event.SessionEventDispatcher;
import org.jivesoftware.openfire.event.SessionEventListener;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.event.UserEventListener;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.Session;
import org.jivesoftware.openfire.user.User;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.lang.ref.WeakReference;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.function.UnaryOperator;

/**
 * Registration and invitations. Properties, all plugin.anotherim.*: register.by, register.lan and its two (Ways),
 * register.pow (hex digits, 6; 0 none) or captcha.image (captcha.Asker),
 * register.timeout (seconds between two accounts of an address, 600; 0 or infinity no limit), invites.users (accounts
 * may invite accounts, true), invites.max (10), invites.expire (seconds, 432000).
 */
public class RegisterModule implements Module, SessionEventListener, UserEventListener {
    private static final Logger Log = LoggerFactory.getLogger(RegisterModule.class);

    private final Accounts accounts = new Accounts();
    private final Invites invites = new Invites();
    private final PreLogin preLogin = new PreLogin();
    private final List<InviteCommand> commands = List.of(
        new InviteCommand(InviteCommand.INVITE, invites, accounts),
        new InviteCommand(InviteCommand.CREATE_ACCOUNT, invites, accounts));
    private final Challenges challenges;
    private final Asker asker;
    private final UnaryOperator<String> page;
    private Contacts contacts;
    private RegisterHandler handler;
    private StreamFeatures features;

    /** CHALLENGES: those the web page knows; PAGE: the address of one's page, or null. */
    public RegisterModule(Challenges challenges, Asker asker, UnaryOperator<String> page) {
        this.challenges = challenges;
        this.asker = asker;
        this.page = page;
    }

    @Override
    public String name() {
        return "register";
    }

    /** The handler first: were the tables to fail, registrations are refused, not made by Openfire's own handler. */
    @Override
    public void start() {
        if (!Sql.available(Log, "No registration by this plugin; Openfire's own is what register.inband says.")) {
            return;
        }
        XMPPServer server = XMPPServer.getInstance();
        contacts = new Contacts(invites);
        handler = new RegisterHandler(server.getSessionManager()::getSession, accounts, invites, contacts, challenges, asker, page);
        server.getIQRouter().addHandler(handler);
        InterceptorManager.getInstance().addInterceptor(preLogin);
        InterceptorManager.getInstance().addInterceptor(contacts);
        SessionEventDispatcher.addListener(this);
        UserEventDispatcher.addListener(this);
        try {
            Invites.define();
        } catch (Exception e) {
            Log.error("No table for the invitations: nobody can register until the plugin starts with its database", e);
            return;
        }
        AdHocCommandHandler adHoc = server.getAdHocCommandHandler();
        commands.forEach(adHoc::addCommand);
        features = StreamFeatures.register(session -> announced(accounts.ways(), accounts.inband()));
        if (features == null) {
            Log.warn("Invitations are not announced to clients (urn:xmpp:ibr-token:0): this Openfire has no stream feature providers");
        }
    }

    /** XEP-0077's feature stays where invitations count alone: Conversations wants it with one too. INBAND: Openfire has it. */
    static List<Element> announced(Ways ways, boolean inband) {
        List<Element> features = new ArrayList<>();
        if (!ways.closed() && !inband) {
            features.add(DocumentHelper.createElement(QName.get("register", "http://jabber.org/features/iq-register")));
        }
        if (ways.invite()) {
            features.add(DocumentHelper.createElement(QName.get("register", "urn:xmpp:ibr-token:0")));
        }
        return features;
    }

    @Override
    public void stop() {
        if (handler == null) { // off, see start
            return;
        }
        XMPPServer server = XMPPServer.getInstance();
        if (features != null) {
            features.unregister();
        }
        commands.forEach(server.getAdHocCommandHandler()::removeCommand);
        UserEventDispatcher.removeListener(this);
        SessionEventDispatcher.removeListener(this);
        InterceptorManager.getInstance().removeInterceptor(contacts);
        InterceptorManager.getInstance().removeInterceptor(preLogin);
        server.getIQRouter().removeHandler(handler);
        contacts.stop();
    }

    @Override
    public void sessionCreated(Session session) {
        if (session instanceof LocalClientSession local && local.getConnection() != null) {
            local.setSessionData(RegisterHandler.CONNECTION, new WeakReference<>(local.getConnection()));
        }
    }

    @Override
    public void sessionDestroyed(Session session) {
    }

    @Override
    public void anonymousSessionCreated(Session session) {
    }

    @Override
    public void anonymousSessionDestroyed(Session session) {
    }

    @Override
    public void resourceBound(Session session) {
    }

    /** An account is gone, and with it the invitations nobody used; done when it returns. */
    public void forgetNow(String username) {
        if (contacts != null) {
            try {
                invites.forget(username);
            } catch (SQLException e) {
                throw new IllegalStateException("The invitations are not deleted", e);
            }
        }
    }

    @Override
    public void userDeleting(User user, Map<String, Object> params) {
        contacts.forget(user.getUsername());
    }

    @Override
    public void userCreated(User user, Map<String, Object> params) {
    }

    @Override
    public void userModified(User user, Map<String, Object> params) {
    }
}
