/*
 * Copyright (C) 2026 Paavel A.
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package im.another.openfire.server;

import im.another.openfire.server.access.AccessModule;
import im.another.openfire.server.access.PushRegistrations;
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

    private static List<Module> modules() {
        PushModule push = new PushModule();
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
