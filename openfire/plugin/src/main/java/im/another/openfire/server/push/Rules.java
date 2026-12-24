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

import java.util.List;

/** What a registration makes of a message: mutes, mentions-only rooms, quiet chats. */
final class Rules {
    enum Verdict {
        PUSH(true), MENTION(true), QUIET(true),
        MUTED(false), NO_MENTION(false), NO_PUSH_HINT(false), CAPTION(false);

        final boolean goes;

        Verdict(boolean goes) {
            this.goes = goes;
        }
    }

    private Rules() {
    }

    /**
     * Whether a room's message mentions the user: a reference, a reply or a
     * XEP-0513 mention of the account, of a nick or occupant id of ours or of
     * the whole room; with apushNickMentions our nick in the text too. The
     * user's own message is none.
     */
    static boolean mentions(Registration r, Event e, String account, Server server) {
        if (!e.group()) {
            return false;
        }
        List<String> nicks = r.nicks(e.bare());
        if (e.nick() != null && nicks.contains(e.nick()) || isOwn(e, account, server)) {
            return false;
        }
        if (e.forwarded() && (r.isMentionsOnly(e.bare()) || r.isQuiet(e.bare()) || server.isBookmarked(r.username, e.bare()))) {
            return true;
        }
        for (Event.Mention m : e.mentions()) {
            boolean ours = switch (m.type()) {
                case CHANNEL -> true;
                case OCCUPANT -> m.value().equals(server.occupantId(e.bare(), r.username));
                case ADDRESS -> m.nick() == null ? m.value().equals(account)
                    : m.value().equals(e.bare()) && nicks.contains(m.nick());
            };
            if (ours) {
                return true;
            }
        }
        return r.nickMentions
            && nicks.stream().anyMatch(n -> NickInText.found(e.text(), n, () -> server.occupants(e.bare())));
    }

    /** The user's own message, back from a room of this server's: it carries their occupant id. */
    static boolean isOwn(Event e, String account, Server server) {
        return e.group() && e.occupantId() != null
            && e.occupantId().equals(server.occupantId(e.bare(), account.substring(0, Math.max(0, account.indexOf('@')))));
    }

    static Verdict filter(Registration r, Event e, boolean mention, String account, long nowSeconds) {
        // a room's private message is its own chat, never muted or quiet with the room
        if (!e.privateChat() && r.isMuted(e.bare(), nowSeconds)) {
            return Verdict.MUTED;
        }
        if (mention) {
            return Verdict.MENTION;
        }
        if (e.group() && r.isMentionsOnly(e.bare())) {
            return Verdict.NO_MENTION;
        }
        if ((e.noPush() || e.caption()) && !repliesToUs(r, e, account)) {
            return e.noPush() ? Verdict.NO_PUSH_HINT : Verdict.CAPTION;
        }
        return !e.privateChat() && r.isQuiet(e.bare()) ? Verdict.QUIET : Verdict.PUSH;
    }

    /** A reply to the account, or in a room to a nick of ours there. */
    private static boolean repliesToUs(Registration r, Event e, String account) {
        Event.Mention to = Event.address(e.replyTo());
        if (to == null) {
            return false;
        }
        return to.value().equals(account)
            || (e.group() || e.privateChat()) && to.nick() != null && to.value().equals(e.bare())
                && r.nicks(e.bare()).contains(to.nick());
    }
}
