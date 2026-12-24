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
package im.another.openfire.server.access;

import im.another.openfire.server.push.PushModule;

import java.util.List;

/** An account's push registrations (XEP-0357), listed and revoked with the client that made them. */
public interface PushRegistrations {
    /** One: the push service's JID, and the resource of the session that enabled it last. CREATED in seconds. */
    record Registration(String id, String service, String resource, long created) {
    }

    List<Registration> of(String username) throws Exception;

    /** Deletes one, soon; throws when that cannot be done. */
    void delete(String username, String id) throws Exception;

    /** The module push's. */
    static PushRegistrations of(PushModule push) {
        return new PushRegistrations() {
            @Override
            public List<Registration> of(String username) {
                return push.list(username).stream()
                    .map(r -> new Registration(r.id(), r.service(), r.resource(), r.created() / 1000)).toList();
            }

            @Override
            public void delete(String username, String id) {
                if (!push.revoke(username, id)) {
                    throw new IllegalStateException("The push module takes no more work");
                }
            }
        };
    }
}
