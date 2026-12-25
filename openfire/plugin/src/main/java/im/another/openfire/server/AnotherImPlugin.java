/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server;

import im.another.openfire.server.access.AccessModule;
import im.another.openfire.server.access.PushRegistrations;
import im.another.openfire.server.bounds.BoundsModule;
import im.another.openfire.server.captcha.CaptchaModule;
import im.another.openfire.server.captcha.Challenges;
import im.another.openfire.server.captcha.Page;
import im.another.openfire.server.common.Base;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.guests.GuestsModule;
import im.another.openfire.server.moderation.ModerationModule;
import im.another.openfire.server.push.PushModule;
import im.another.openfire.server.quota.QuotaModule;
import im.another.openfire.server.quota.UploadsModule;
import im.another.openfire.server.register.RegisterModule;
import im.another.openfire.server.tombstones.TombstonesModule;
import org.jivesoftware.openfire.container.Plugin;
import org.jivesoftware.openfire.container.PluginManager;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.List;

/** The plugin: its modules, started in order and stopped in reverse. */
public class AnotherImPlugin implements Plugin {
    private static final Logger Log = LoggerFactory.getLogger(AnotherImPlugin.class);

    private final Deque<Module> started = new ArrayDeque<>();

    /**
     * On the released Openfire 5.1.2 the modules written for SASL2 stay off, and those not tried there yet until a
     * property turns them on.
     */
    private static List<Module> modules() {
        PushModule push = new PushModule();
        if (Base.hasSasl2()) {
            Challenges challenges = new Challenges();
            Page page = new Page(challenges);
            return List.of(
                new BoundsModule(), // a message's size and structure
                new TombstonesModule(), // accounts
                new RegisterModule(challenges, page::url), // accounts
                new CaptchaModule(challenges, page), // accounts
                new GuestsModule(), // accounts
                push, // push
                new AccessModule(PushRegistrations.of(push)), // accounts
                new ModerationModule(), // archive
                new QuotaModule(), // accounts
                new UploadsModule() // accounts
            );
        }
        for (String off : List.of("register", "captcha", "guests", "access")) {
            Log.info("The module {} is off: it needs an Openfire with SASL2 (after 5.1.2)", off);
        }
        List<Module> on = new ArrayList<>();
        for (Module module : List.of(new TombstonesModule(), push, new ModerationModule(), new QuotaModule(), new UploadsModule(), new BoundsModule())) {
            boolean tried = module == push || module instanceof QuotaModule; // the quota is off until its limit is set
            if (tried || Settings.on(module.name() + ".on", false)) {
                on.add(module);
            } else {
                Log.info("The module {0} is off: it has not been tried on this Openfire. plugin.anotherim.{0}.on = true turns it on".replace("{0}", module.name()));
            }
        }
        return on;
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
