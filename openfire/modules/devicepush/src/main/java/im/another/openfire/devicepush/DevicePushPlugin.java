/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.jivesoftware.database.DbConnectionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.component.ExternalComponentManager;
import org.jivesoftware.openfire.container.Plugin;
import org.jivesoftware.openfire.container.PluginManager;
import org.jivesoftware.openfire.event.UserEventAdapter;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.user.User;
import org.jivesoftware.util.Version;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.sql.SQLException;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/**
 * Push notifications (XEP-0357) for every client. The way of a message: Taps sees it, Lanes hands it to the account's
 * Decider, which reads top to bottom, and OpenfireServer publishes it to the App Server.
 *
 * For one node: in a cluster each would count, hold and decide for itself.
 */
public final class DevicePushPlugin implements Plugin {
    private static final Logger Log = LoggerFactory.getLogger(DevicePushPlugin.class);
    private static final int SWEEP_MOST = 1000;

    private RegistrationStore store;
    private OpenfireServer server;
    private Lanes lanes;
    private Taps taps;
    private PushIqHandler handler;
    private final UserEventAdapter users = new UserEventAdapter() {
        @Override
        public void userDeleting(User user, Map<String, Object> params) {
            String name = user.getUsername();
            if (store.knows(name) && !lanes.submit(name, d -> forget(d, name))) {
                store.deleteAll(name);
            }
        }
    };

    @Override
    public synchronized void initializePlugin(PluginManager manager, File directory) {
        String other = other(manager);
        if (other != null) {
            Log.error("Push is off: the plugin {} answers XEP-0357 too, and one alone can. Remove one of the two and load this one again.", other);
            return;
        }
        Settings.takeOver();
        store = new RegistrationStore(DbConnectionManager::getConnection);
        try {
            store.open();
        } catch (SQLException e) {
            Log.error("Push is off: its table cannot be read. It has one for PostgreSQL, MySQL, MariaDB and the embedded database.", e);
            store = null;
            return;
        }
        XMPPServer xmpp = XMPPServer.getInstance();
        server = new OpenfireServer();
        lanes = new Lanes(() -> new Decider(server, store), Settings::current);
        server.lanes(lanes);
        taps = new Taps(server, store, lanes);
        handler = new PushIqHandler(server, lanes);
        // the sessions there already: a plugin may be loaded at any time
        for (String user : store.known()) {
            xmpp.getSessionManager().getSessions(user).forEach(s -> lanes.submit(user, d -> store.of(user).stream()
                .filter(r -> r.resource.equals(s.getAddress().getResource()))
                .forEach(r -> server.registered(user, r.resource, true))));
        }
        server.look();
        lanes.start();
        lanes.every(server::look, 60);
        lanes.every(server::lookAtSessions, 1);
        lanes.every(this::sweep, 3600);
        UserEventDispatcher.addListener(users);
        InterceptorManager.getInstance().addInterceptor(taps);
        xmpp.getIQRouter().addHandler(handler);
        xmpp.getIQDiscoInfoHandler().addUserFeaturesProvider(handler);
        xmpp.getIQDiscoInfoHandler().addServerFeature(Xml.SEALED_SIGNALS);
        Advice.lines(ExternalComponentManager.canAccess("push")).forEach(Log::warn);
        Log.info("Push is on: {}, {} accounts registered", Settings.current(), store.known().size());
    }

    /** Another plugin with a handler for the same namespace, or null. */
    private static String other(PluginManager manager) {
        if (manager.isInstalled("pushnotification")) {
            return "pushnotification";
        }
        // anotherim-server's plugin had push in itself before 0.2.0
        var ours = manager.getMetadata("anotherim");
        return ours != null && new Version("0.2.0").isNewerThan(ours.getVersion()) ? "anotherim" : null;
    }

    @Override
    public synchronized void destroyPlugin() {
        if (handler == null) {
            return;
        }
        XMPPServer xmpp = XMPPServer.getInstance();
        xmpp.getIQDiscoInfoHandler().removeServerFeature(Xml.SEALED_SIGNALS);
        xmpp.getIQDiscoInfoHandler().removeUserFeaturesProvider(handler);
        xmpp.getIQRouter().removeHandler(handler);
        InterceptorManager.getInstance().removeInterceptor(taps);
        UserEventDispatcher.removeListener(users);
        lanes.stop();
        server.forgetSessions();
        handler = null;
    }

    /** Every client's registrations that no session enabled for long go: clients enable on every connect. */
    private void sweep() {
        int days = Settings.staleAfterDays();
        if (days == 0) {
            return;
        }
        long before = System.currentTimeMillis() - days * 86_400_000L;
        for (RegistrationStore.Stale s : store.stale(before, SWEEP_MOST)) {
            String id = Registration.id(s.username(), s.service(), s.node());
            lanes.submit(s.username(), d -> store.of(s.username()).stream()
                .filter(r -> r.id.equals(id) && r.updated < before).toList().forEach(d::drop));
        }
    }

    private void forget(Decider d, String username) {
        store.deleteAll(username);
        d.forget(username);
    }

    // ---- for other plugins, which find these two by name: plain types alone ----

    /**
     * An account's registrations: "id", "service" (the App Server's JID), "resource" (of the session that enabled it last),
     * "created" and "updated" (Long, unix ms). It may read the database.
     */
    public List<Map<String, Object>> registrations(String username) {
        return handler == null ? List.of() : store.of(username).stream().map(r -> Map.<String, Object>of("id", r.id,
            "service", r.service, "resource", r.resource, "created", r.created, "updated", r.updated)).toList();
    }

    /** Drops one of them by its id, or with null all, and what is remembered of the account. Done when it returns; throws when it is not. */
    public void drop(String username, String id) {
        if (handler == null) {
            return;
        }
        CountDownLatch done = new CountDownLatch(1);
        try {
            if (lanes.submit(username, d -> {
                if (id == null) {
                    forget(d, username);
                } else {
                    store.of(username).stream().filter(r -> r.id.equals(id)).toList().forEach(d::drop);
                }
                done.countDown();
            }) && done.await(10, TimeUnit.SECONDS)) {
                return;
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        throw new IllegalStateException("The push registrations are not dropped yet");
    }
}
