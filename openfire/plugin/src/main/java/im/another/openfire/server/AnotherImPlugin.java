/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server;

import im.another.openfire.server.access.AccessModule;
import im.another.openfire.server.access.PushRegistrations;
import im.another.openfire.server.common.Base;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.guests.GuestsModule;
import im.another.openfire.server.moderation.ModerationModule;
import im.another.openfire.server.push.PushModule;
import im.another.openfire.server.quota.QuotaModule;
import im.another.openfire.server.register.RegisterModule;
import im.another.openfire.server.tombstones.TombstonesModule;
import org.jivesoftware.openfire.container.Plugin;
import org.jivesoftware.openfire.container.PluginManager;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.List;

/** The plugin: its modules, started in order and stopped in reverse. */
public class AnotherImPlugin implements Plugin {
    private static final Logger Log = LoggerFactory.getLogger(AnotherImPlugin.class);

    private final Deque<Module> started = new ArrayDeque<>();

    /**
     * On the released Openfire 5.1.2, which somebody else has set up, the modules written for SASL2 stay off, and the
     * quota until its limit is set: it deletes the oldest history of an account that is past it.
     */
    private static List<Module> modules() {
        PushModule push = new PushModule();
        if (!Base.hasSasl2()) {
            for (String off : List.of("register", "guests", "access")) {
                Log.info("The module {} is off: it needs an Openfire with SASL2 (after 5.1.2)", off);
            }
            boolean quota = !Settings.text("quota.limit").isEmpty();
            if (!quota) {
                Log.info("The module quota is off: plugin.anotherim.quota.limit is not set");
            }
            Module[] on = {new TombstonesModule(), push, new ModerationModule()};
            return quota ? List.of(on[0], on[1], on[2], new QuotaModule()) : List.of(on);
        }
        return List.of(
            new TombstonesModule(), // accounts
            new RegisterModule(), // accounts
            new GuestsModule(), // accounts
            push, // push
            new AccessModule(PushRegistrations.of(push)), // accounts
            new ModerationModule(), // archive
            new QuotaModule() // accounts
        );
    }

    @Override
    public synchronized void initializePlugin(PluginManager manager, File pluginDirectory) {
        for (Module module : modules()) {
            try {
                module.start();
                started.push(module);
            } catch (Exception | LinkageError e) {
                Log.error("The module {} does not start; the others do.", module.name(), e);
                stop(module);
            }
        }
    }

    @Override
    public synchronized void destroyPlugin() {
        while (!started.isEmpty()) {
            stop(started.pop());
        }
    }

    private static void stop(Module module) {
        try {
            module.stop();
        } catch (Exception | LinkageError e) {
            Log.error("The module {} does not stop cleanly.", module.name(), e);
        }
    }
}
