/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server;

import im.another.openfire.server.access.AccessModule;
import im.another.openfire.server.access.PushRegistrations;
import im.another.openfire.server.bounds.BoundsModule;
import im.another.openfire.server.captcha.Asker;
import im.another.openfire.server.captcha.CaptchaModule;
import im.another.openfire.server.captcha.Challenges;
import im.another.openfire.server.captcha.Page;
import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.guests.GuestsModule;
import im.another.openfire.server.moderation.ModerationModule;
import im.another.openfire.server.mucsub.MucSubModule;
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
import java.util.Deque;
import java.util.List;

/** The plugin: its modules, started in order and stopped in reverse. */
public class AnotherImPlugin implements Plugin {
    private static final Logger Log = LoggerFactory.getLogger(AnotherImPlugin.class);

    private final Deque<Module> started = new ArrayDeque<>();

    private static List<Module> modules() {
        PushModule push = new PushModule();
        Challenges challenges = new Challenges();
        Page page = new Page(challenges);
        Asker asker = new Asker(Hashcash::now);
        CaptchaModule captcha = new CaptchaModule(challenges, page, asker);
        RegisterModule register = new RegisterModule(challenges, asker, page::url);
        UploadsModule uploads = new UploadsModule();
        MucSubModule mucsub = new MucSubModule(captcha);
        return List.of(
            new BoundsModule(), // a message's size and structure
            new TombstonesModule(List.of(push::forgetNow, mucsub::forget, register::forgetNow, uploads::forget)), // accounts
            register, // accounts
            captcha, // accounts
            new GuestsModule(), // accounts
            push, // push
            mucsub, // rooms
            new AccessModule(PushRegistrations.of(push)), // accounts
            new ModerationModule(), // archive
            new QuotaModule(), // accounts
            uploads // accounts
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
