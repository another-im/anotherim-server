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
package im.another.openfire.server.tombstones;

import im.another.openfire.server.Module;
import im.another.openfire.server.common.Sessions;
import im.another.openfire.server.common.Sql;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.event.UserEventListener;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.user.User;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.StreamError;

import java.time.Duration;
import java.util.Map;

/**
 * Tombstones, and the sessions of a deleted account ended whoever deletes it: Openfire closes them only after an
 * in-band removal, and leaves one that waits to be resumed routable until its timeout.
 *
 * The triggers stay in the database when the plugin is unloaded: a deleted name stays taken.
 */
public class TombstonesModule implements Module, UserEventListener {
    private static final Logger Log = LoggerFactory.getLogger(TombstonesModule.class);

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
    }

    @Override
    public void stop() {
        UserEventDispatcher.removeListener(this);
    }

    @Override
    public void userDeleting(User user, Map<String, Object> params) {
        for (ClientSession session : Sessions.of(user.getUsername())) {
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
