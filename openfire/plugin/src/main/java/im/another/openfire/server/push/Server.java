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
package im.another.openfire.server.push;

import org.dom4j.Element;

import java.util.List;

/** What the decisions ask of the server around them; the tests stand in for it. */
interface Server {
    enum Device {
        /** No session. */
        NONE,
        /** Connected and answering. */
        ACTIVE,
        /** Its connection is gone, the session held for resumption (XEP-0198). */
        HELD,
        /** Connected, and not acknowledging what was sent. */
        AWAY
    }

    long now();

    /** This server's domain, as an A-label. */
    String domain();

    Device device(String username, String resource);

    /** The user's own name for a contact, or null. */
    String rosterName(String username, String contact);

    /** A room's name in the user's bookmarks, or null. */
    String bookmarkName(String username, String room);

    boolean isBookmarked(String username, String room);

    /** The user's occupant id in a room of this server's, or null. */
    String occupantId(String room, String username);

    /** The nicks present in a room of this server's, or null for another. */
    List<String> occupants(String room);

    /** Whether the user blocks the sender. */
    boolean isBlocked(String username, String from, boolean presence);

    /** Whether an App Server that is a component here is not connected. */
    boolean isAway(String serviceDomain);

    /** Whether an external component (XEP-0114) of that domain is connected. */
    boolean isComponent(String domain);

    byte[] collapseSecret();

    /**
     * Publishes to the registration's App Server.
     *
     * @param form the notification's, or null for a contentless one
     * @param told whether it tells the user something: a held session then ends its time sooner
     */
    void publish(Registration registration, Element form, boolean told);

    /** The account's session at the resource has, or no longer has, a registration. */
    void registered(String username, String resource, boolean has);
}
