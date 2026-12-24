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
package im.another.openfire.server.moderation;

import im.another.openfire.server.Module;
import org.jivesoftware.database.DbConnectionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.muc.MultiUserChatService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Clock;
import java.util.ArrayList;
import java.util.List;

/** Moderation of rooms (XEP-0425 with XEP-0424): a moderator retracts another's message. One node; rooms of the services there at start. */
public final class ModerationModule implements Module {
    private static final Logger Log = LoggerFactory.getLogger(ModerationModule.class);

    private final List<ModerationHandler> handlers = new ArrayList<>();
    private Undertaker undertaker;

    @Override
    public String name() {
        return "moderation";
    }

    @Override
    public void start() {
        XMPPServer xmpp = XMPPServer.getInstance();
        Tables tables = new Tables(DbConnectionManager::getConnection, () -> xmpp.getPluginManager().isInstalled("monitoring"));
        // Openfire and the Monitoring plugin write a message within about a second
        undertaker = new Undertaker(tables::bury, 0, 3_000, 15_000);
        Moderation moderation = new Moderation(undertaker, Clock.systemUTC());
        for (MultiUserChatService service : xmpp.getMultiUserChatManager().getMultiUserChatServices()) {
            ModerationHandler handler = new ModerationHandler(service, moderation);
            service.addIQHandler(handler);
            service.addExtraFeature(Request.NAMESPACE);
            handlers.add(handler);
        }
        Log.info("Moderation of rooms is on, in {} services. The archive shows a tombstone; it has the notice too only where "
            + "the Monitoring plugin keeps messages without a body.", handlers.size());
    }

    @Override
    public void stop() {
        for (ModerationHandler handler : handlers) {
            handler.service.removeExtraFeature(Request.NAMESPACE);
            handler.service.removeIQHandler(handler);
        }
        handlers.clear();
        if (undertaker != null) {
            undertaker.stop();
            undertaker = null;
        }
    }
}
