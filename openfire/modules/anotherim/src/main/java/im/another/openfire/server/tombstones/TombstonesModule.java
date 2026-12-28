/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.tombstones;

import im.another.openfire.server.Module;
import im.another.openfire.server.common.Sessions;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.common.Worker;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.event.UserEventListener;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.user.User;
import org.jivesoftware.util.TaskEngine;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.StreamError;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TimerTask;
import java.util.function.Consumer;

/**
 * Tombstones, and the sessions of a deleted account ended whoever deletes it: Openfire closes them only after an
 * in-band removal, and leaves one that waits to be resumed routable until its timeout.
 *
 * What a deleted account left is cleared some seconds later, or after the next start (Leftovers).
 *
 * The triggers stay in the database when the plugin is unloaded: a deleted name stays taken.
 */
public class TombstonesModule implements Module, UserEventListener {
    private static final Logger Log = LoggerFactory.getLogger(TombstonesModule.class);
    /** Longer than userDeleting's sessions live. */
    private static final int AFTER = 5;

    private final Leftovers leftovers;
    private Worker worker;
    private TimerTask timer;

    /** MODULES are Leftovers'. */
    public TombstonesModule(List<Consumer<String>> modules) {
        List<Consumer<String>> all = new ArrayList<>();
        all.add(TombstonesModule::endSessions);
        all.addAll(modules);
        this.leftovers = new Leftovers(all);
    }

    @Override
    public String name() {
        return "tombstones";
    }

    @Override
    public void start() throws Exception {
        UserEventDispatcher.addListener(this);
        if (!Sql.available(Log, "Names of deleted accounts are not kept: they can be registered again.")) {
            return;
        }
        try {
            Tombstones.define();
        } catch (Exception e) {
            UserEventDispatcher.removeListener(this);
            throw e;
        }
        worker = new Worker("tombstones", 1);
        timer = new TimerTask() {
            @Override
            public void run() {
                worker.submit(TombstonesModule.this::clear);
            }
        };
        TaskEngine.getInstance().schedule(timer, Duration.ofSeconds(10), Duration.ofSeconds(5));
    }

    private void clear() throws Exception {
        leftovers.pass(XMPPServer.getInstance().getServerInfo().getXMPPDomain(), AFTER);
    }

    @Override
    public void stop() {
        UserEventDispatcher.removeListener(this);
        if (timer != null) {
            TaskEngine.getInstance().cancelScheduledTask(timer);
            worker.stop();
        }
    }

    @Override
    public void userDeleting(User user, Map<String, Object> params) {
        endSessions(user.getUsername());
    }

    private static void endSessions(String username) {
        for (ClientSession session : Sessions.of(username)) {
            // a moment for the answer to the removal
            Sessions.end(session, StreamError.Condition.not_authorized, "The account was removed", Duration.ofMillis(500));
        }
    }

    @Override
    public void userCreated(User user, Map<String, Object> params) {
    }

    @Override
    public void userModified(User user, Map<String, Object> params) {
    }
}
