/*
 * Copyright (C) 2026 Another Foundation MTÜ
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
package im.another.openfire.privilege;

import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.Presence;
import org.xmpp.packet.Roster;

import java.util.List;
import java.util.function.Supplier;

/** What the plugin asks of Openfire. */
interface Server {

    /** The server's own domain. */
    String domain();

    /** Whether an address is one of this server's accounts. */
    boolean isAccount(JID jid);

    /** The component whose connection the stanza at hand came in on, null when it came from anywhere else. */
    Component origin();

    /** The authenticated connections of a domain's external component on this server. */
    List<Component> connected(String domain);

    /** Whether the component has a secret that no other component has. */
    boolean hasOwnSecret(String domain);

    /** Routes a stanza as if it had come from its sender. */
    void route(Packet packet);

    /** Runs a user's request; null when the answer comes later, through the router. */
    IQ request(IQ request);

    /** Changes the roster of the request's sender, as its own client's request would. */
    IQ setRoster(Roster request);

    /** The roster of an account, with its shared groups, as its clients get it. */
    Roster roster(JID account) throws Exception;

    /** Copies a message an account sent to its clients (XEP-0280). */
    void carbons(Message message);

    /** Whether the account's own block list keeps this stanza from it. */
    boolean blocks(JID account, Packet packet);

    /** Whether the account sees the contact's presence, by its roster. */
    boolean seesPresence(JID account, JID contact);

    /** The presence of every client of every account, each as it is when asked for. */
    List<Supplier<Presence>> presences();
}
