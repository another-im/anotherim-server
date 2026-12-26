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

import org.jivesoftware.openfire.group.Group;
import org.jivesoftware.openfire.roster.Roster;
import org.jivesoftware.openfire.roster.RosterEventListener;
import org.jivesoftware.openfire.roster.RosterItem;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** The roster pushes, to the components that get them. */
final class RosterPushes implements RosterEventListener {

    private static final String ID = "privilege-push-";

    private final Server server;
    private final Grants grants;

    RosterPushes(final Server server, final Grants grants) {
        this.server = server;
        this.grants = grants;
    }

    /** Whether an iq answers a push; nobody waits for it. */
    static boolean isAnswer(final IQ iq) {
        return iq.isResponse() && iq.getID() != null && iq.getID().startsWith(ID);
    }

    @Override
    public void contactAdded(final Roster roster, final RosterItem item) {
        push(roster.getUsername(), item, false);
    }

    @Override
    public void contactUpdated(final Roster roster, final RosterItem item) {
        push(roster.getUsername(), item, false);
    }

    @Override
    public void contactDeleted(final Roster roster, final RosterItem item) {
        push(roster.getUsername(), item, true);
    }

    @Override
    public boolean addingContact(final Roster roster, final RosterItem item, final boolean persistent) {
        return true; // it is saved, as without this listener
    }

    @Override
    public void rosterLoaded(final Roster roster) { }

    void push(final String username, final RosterItem item, final boolean removed) {
        if (item.isOnlyShared() && item.getSubStatus() == RosterItem.SUB_FROM) {
            return; // the user's clients are not told either
        }
        for (final Map.Entry<String, Grant> granted : grants.active().entrySet()) {
            if (!granted.getValue().push()) {
                continue;
            }
            for (final Component component : server.connected(granted.getKey())) {
                component.send(stanza(username, item, removed, granted.getKey()));
            }
        }
    }

    private IQ stanza(final String username, final RosterItem item, final boolean removed, final String domain) {
        final org.xmpp.packet.Roster push = new org.xmpp.packet.Roster(IQ.Type.set, ID + Pending.random());
        push.setFrom(new JID(username, server.domain(), null, true));
        push.setTo(new JID(null, domain, null));
        if (removed) {
            push.addItem(item.getJid(), org.xmpp.packet.Roster.Subscription.remove);
            return push;
        }
        final List<String> groups = new ArrayList<>(item.getGroups());
        for (final Group shared : item.getSharedGroups()) {
            if (shared.getSharedDisplayName() != null) {
                groups.add(shared.getSharedDisplayName());
            }
        }
        push.addItem(item.getJid(), item.getNickname(),
            item.getAskStatus() == null || item.getAskStatus() == RosterItem.ASK_NONE ? null
                : org.xmpp.packet.Roster.Ask.valueOf(item.getAskStatus().name().toLowerCase(java.util.Locale.ROOT)),
            org.xmpp.packet.Roster.Subscription.valueOf(item.getSubStatus().getName()), groups);
        return push;
    }
}
