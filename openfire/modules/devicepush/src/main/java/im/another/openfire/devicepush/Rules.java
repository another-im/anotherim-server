/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import im.another.openfire.devicepush.Server.Bookmark;

import java.util.List;
import java.util.Set;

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
        if (isOurs(r, e, server)) {
            return false;
        }
        if (e.forwarded() && (r.isMentionsOnly(e.bare()) || r.isQuiet(e.bare()) || isKept(server.bookmark(r.username, e.bare())))) {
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

    /** Whether a room is among the user's bookmarks. */
    static boolean isKept(Bookmark b) {
        return b == Bookmark.ENTERED || b == Bookmark.KEPT;
    }

    /** The user's own message, back from a room of this server's: it carries their occupant id. */
    static boolean isOwn(Event e, String username, Server server) {
        return e.group() && e.occupantId() != null
            && e.occupantId().equals(server.occupantId(e.bare(), username));
    }

    /**
     * The same; where there is no occupant id to compare, by the nick the room gave a session of ours; where none is known
     * to be there, by one the registration's lists have. A nick on a list may be somebody else's by now.
     */
    static boolean isOurs(Registration r, Event e, Server server) {
        if (!e.group()) {
            return false;
        }
        String ours = e.occupantId() == null ? null : server.occupantId(e.bare(), r.username);
        if (ours != null) {
            return ours.equals(e.occupantId());
        }
        Set<String> nicks = server.ownNicks(e.bare(), r.username);
        return e.nick() != null && (nicks == null ? r.nicks(e.bare()) : nicks).contains(e.nick());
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

    /**
     * Whether the registration is woken for a room's line that this server cannot read: TRUE when its sender says that
     * somebody is mentioned, FALSE when they say nothing, null for no wake. One that names the user in the clear is an
     * ordinary mention, and not asked here.
     */
    static Boolean sealed(Registration r, Event e, Server server, Settings settings, long nowSeconds) {
        if (!r.sealed || r.key == null || r.callsOnly() || settings.sealedWindowMs() == 0 || !e.group() || !e.encrypted()
            || !r.isMentionsOnly(e.bare()) || r.isMuted(e.bare(), nowSeconds)
            || isOurs(r, e, server)) {
            return null;
        }
        if ("1".equals(e.any())) {
            return true;
        }
        return "0".equals(e.any()) || e.kind() != Event.Kind.MESSAGE || e.noPush() || e.caption() ? null : false;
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
