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

import java.util.List;

/**
 * An account's push registrations (XEP-0357), as the push module keeps them: listed and revoked with the client that
 * made them. The push module gives its own by {@link AccessModule#setPushRegistrations}; until then there are none.
 */
public interface PushRegistrations {
    /** None. */
    PushRegistrations NONE = new PushRegistrations() {
        @Override
        public List<Registration> of(String username) {
            return List.of();
        }

        @Override
        public void delete(String username, String id) {
        }
    };

    /**
     * One registration. ID: the push module's own, unique in the account and the same at each call. SERVICE: the push
     * service's JID. AGENT: the user agent id (XEP-0388) of the session that made it, {@link AccessModule#agentOf},
     * null when it had none. RESOURCE: that session's, null when not known. CREATED: in seconds, 0 when not known.
     */
    record Registration(String id, String service, String agent, String resource, long created) {
    }

    List<Registration> of(String username) throws Exception;

    /** Deletes one; nothing is pushed to it any more. */
    void delete(String username, String id) throws Exception;
}
