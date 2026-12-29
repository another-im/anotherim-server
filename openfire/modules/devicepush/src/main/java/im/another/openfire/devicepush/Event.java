/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.dom4j.Element;
import org.xmpp.packet.JID;

import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.function.Predicate;
import java.util.regex.Pattern;

/**
 * What a message to an account is, read once from the stanza: all that is
 * kept of it. Every part a sender chooses has a limit here, so what waits
 * for a decision is small and the stanza itself is not held.
 *
 * @param from     the sender's full JID, for the account's block list
 * @param chat     the chat: a bare JID, or room/nick for a room's private message
 * @param bare     the sender's bare JID
 * @param nick     the sender's nick in a room
 * @param key      names the message, whichever way it comes
 * @param forwarded a XEP-0452 notification: the room says it mentions the user
 * @param content  whether it has a text or is encrypted, whatever else it is
 * @param history  a line the room sends at a join, by its own delay
 * @param dated    one with any delay: some rooms name the author in their history, or nobody; and a client may date a line
 *                 written offline
 * @param text     the body of a room's message, for the nick written in it
 * @param encrypted a message to see that this server cannot read: OMEMO's, Megolm's
 * @param any      the sender's word whether somebody is mentioned in it: "1", "0", or another value; null for none
 * @param at       when it came, unix ms
 */
record Event(Kind kind, String from, String chat, String bare, String nick, boolean group, boolean privateChat,
             String id, String archiveId, String key, String name, boolean silent, boolean noPush, boolean caption,
             boolean forwarded, boolean history, boolean dated, String occupantId, List<Mention> mentions, String replyTo,
             boolean content, String text, String callId, List<String> media, boolean encrypted, String any,
             long at) {

    enum Kind {
        /** A XEP-0353 call. */
        CALL,
        /** A message to see. */
        MESSAGE,
        /** Neither: nothing to an apush registration; what another client's is woken for. */
        OTHER
    }

    /** A mention as the sender marked it. */
    record Mention(Type type, String value, String nick) {
        enum Type { ADDRESS, OCCUPANT, CHANNEL }
    }

    static final int ID_MAX = 128;
    /** What this server kept longer is no news: a desktop that signs in gets last night's rooms. */
    private static final long KEPT_MAX = 300_000;
    static final int NAME_MAX = 128;
    static final int TEXT_MAX = 8192;
    static final int MENTIONS_MAX = 100;

    /**
     * The event, or null for what wakes nobody: an error, what the account
     * sent itself, chat states alone.
     *
     * @param account  the account's key
     * @param domain   this server's
     * @param notRooms the domains whose JIDs are no rooms: this server's own and its pubsub service's
     * @param now      when it came, by the clock the decisions compare by
     * @param wall     the same by the computer's
     * @param stamped  whether this server gives one-to-one messages the account's archive id and takes off a forged one
     */
    static Event of(Element stanza, String account, String domain, Predicate<String> notRooms, boolean stamped,
                    long now, long wall) {
        if ("error".equals(stanza.attributeValue("type"))) {
            return null;
        }
        Element msg = stanza;
        JID from = Jids.parse(stanza.attributeValue("from"));
        boolean forwarded = false;
        if (from != null && Jids.key(from).equals(account)) {
            // a carbon is opened only when it is the account's own
            if (Xml.has(stanza, "sent", Xml.CARBONS)) {
                return null;
            }
            msg = message(Xml.child(Xml.child(stanza, "received", Xml.CARBONS), "forwarded", Xml.FORWARD));
            if (msg == null || "error".equals(msg.attributeValue("type"))) {
                return null;
            }
            from = Jids.parse(msg.attributeValue("from"));
        }
        if (from != null && !"groupchat".equals(msg.attributeValue("type"))
            && from.getNode() != null && from.getResource() == null && !notRooms.test(Jids.key(from.getDomain()))) {
            Element wrapper = msg;
            Element inner = null;
            Element items = Xml.child(Xml.child(msg, "event", Xml.PUBSUB_EVENT), "items", Xml.PUBSUB_EVENT);
            Element mmn = Xml.child(msg, "mentions", Xml.MMN);
            String node = items == null ? "" : items.attributeValue("node", "");
            if (node.equals(Xml.MUCSUB + "messages") || node.equals(Xml.MUCSUB + "subject")) {
                inner = roomMessage(from, message(Xml.child(items, "item", Xml.PUBSUB_EVENT)));
            } else if (mmn != null) {
                inner = roomMessage(from, message(Xml.child(mmn, "forwarded", Xml.FORWARD)));
                if (inner != null && Jids.parse(inner.attributeValue("from")).getResource() == null) {
                    inner = null;
                }
                forwarded = inner != null;
            }
            if (inner != null) {
                if (isOwnCopy(wrapper)) {
                    return null;
                }
                msg = inner;
                from = Jids.parse(inner.attributeValue("from"));
            }
        }
        if (from == null || Jids.key(from).equals(account)) {
            return null;
        }
        Event e = read(msg, from, account, domain, msg == stanza, forwarded, stamped, now, wall);
        // a room's line in a wrapper that this server kept, for a session or one offline: it was decided when it came
        Long kept = e == null || !e.group || msg == stanza ? null : kept(stanza, domain, now, wall);
        return kept == null ? e : e.kept(kept, now - kept > KEPT_MAX);
    }

    /** Whether this server had it once already: an ended session's messages that its client had not acknowledged are routed again. */
    static boolean isRoutedAgain(Element msg, String domain) {
        return kept(msg, domain, 0, 0) != null;
    }

    /** When a message came by this server's own delay; null without one. */
    private static Long kept(Element msg, String domain, long now, long wall) {
        return msg.elements("delay").stream()
            .filter(d -> d.getNamespaceURI().equals(Xml.DELAY) && domain.equals(Jids.key(d.attributeValue("from"))))
            .map(d -> Math.min(now, stamp(d.attributeValue("stamp"), wall) + now - wall)).findFirst().orElse(null);
    }

    private Event kept(long since, boolean old) {
        return new Event(kind, from, chat, bare, nick, group, privateChat, id, archiveId, key, name, silent, noPush,
            caption, forwarded, history || old, dated, occupantId, mentions, replyTo, content, text, callId, media, encrypted, any, since);
    }

    private static Event read(Element msg, JID from, String account, String domain, boolean direct,
                              boolean forwarded, boolean stamped, long now, long wall) {
        String type = msg.attributeValue("type", "normal");
        boolean group = type.equals("groupchat");
        boolean priv = !group && from.getResource() != null && Xml.has(msg, "x", Xml.MUC_USER);
        String bare = Jids.key(from);
        Element propose = group ? null : Xml.child(msg, "propose", Xml.JMI);
        String replyTo = Xml.attr(Xml.child(msg, "reply", Xml.REPLY), "to");
        boolean noPush = Xml.has(msg, "no-push", Xml.HINTS);
        Kind kind;
        if (propose != null) {
            kind = Kind.CALL;
        } else if (hasContent(msg) && !isQuietKind(msg)
            && (!noPush || group || priv || account.equals(Jids.key(replyTo)))) {
            kind = Kind.MESSAGE;
        } else if (msg.elements().stream().allMatch(Event::isChatter)) {
            return null;
        } else {
            kind = Kind.OTHER;
        }
        String id = Xml.attr(msg, "id");
        String archiveId = group ? archiveId(msg, bare) : stamped ? archiveId(msg, account) : null;
        Element body = Xml.own(msg, "body");
        String text = body == null ? "" : body.getText();
        // a session that ended unresumed has its messages routed again, marked by this server; but a room's message came
        // now: a member may write any delay into it, and one of the future would be news once read
        Long kept = group ? null : kept(msg, domain, now, wall);
        long at = kept == null ? now : kept;
        Element occupant = Xml.child(msg, "occupant-id", Xml.OCCUPANT_ID);
        Element encrypted = msg.elements().stream().filter(e -> e.getName().equals("encrypted")).findFirst().orElse(null);
        String key = group && archiveId != null ? Bounded.key("s", bare, archiveId)
            : Bounded.key("i", from.toString(), id != null ? id : group ? "" : "at " + at / 1000,
                Integer.toHexString(Objects.hash(text, encrypted == null ? "" : encrypted.getStringValue(),
                    propose == null ? "" : propose.attributeValue("id"))));
        Element nick = Xml.child(msg, "nick", Xml.NICK);
        List<String> media = propose == null ? List.of() : propose.elements("description").stream()
            .filter(d -> d.getNamespaceURI().equals(Xml.RTP)).map(d -> d.attributeValue("media", ""))
            .filter(m -> m.equals("audio") || m.equals("video")).distinct().sorted().toList();
        return new Event(kind, from.toString(), priv ? bare + "/" + from.getResource() : bare, bare,
            group || priv ? from.getResource() : null, group, priv, shortId(id), archiveId, key,
            nick == null ? null : capped(nick.getText(), NAME_MAX),
            Xml.has(msg, "silent", Xml.HINTS) || Xml.has(msg, "no-notify", Xml.XEP0334), noPush, isCaption(msg),
            forwarded, group && direct && isDelayedBy(msg, bare),
            group && direct && Xml.has(msg, "delay", Xml.DELAY), occupant == null ? null : shortId(Xml.attr(occupant, "id")),
            group ? mentions(msg) : List.of(), replyTo == null || replyTo.length() > 3071 ? null : replyTo,
            !text.isEmpty() || encrypted != null || isUnreadable(msg),
            group && encrypted == null && !isUnreadable(msg) ? text.substring(0, Math.min(text.length(), TEXT_MAX)) : "",
            propose == null ? null : shortId(Xml.attr(propose, "id")), media,
            isEncrypted(msg), shortId(Xml.attr(Xml.child(msg, "mention", Xml.HINTS), "any")), at);
    }

    /** Whether its key names it alone: by the room's archive id or its own. */
    boolean isNamed() {
        return !group || archiveId != null || id != null;
    }

    /** The event without what only its first decision needs. */
    Event slim() {
        return new Event(kind, from, chat, bare, nick, group, privateChat, id, archiveId, key, name, silent, noPush,
            caption, forwarded, history, dated, occupantId, List.of(), replyTo, content, "", callId, media, encrypted, any, at);
    }

    /** The message inside; Prosody's mod_muc_mention_notifications writes none of its own namespace, and it has the wrapper's then. */
    private static Element message(Element parent) {
        return parent == null ? null : parent.elements("message").stream()
            .filter(e -> e.getNamespaceURI().equals(Xml.CLIENT) || e.getNamespaceURI().equals(parent.getNamespaceURI())).findFirst().orElse(null);
    }

    /** The message, when it is a groupchat message of the room's. */
    private static Element roomMessage(JID room, Element msg) {
        JID from = msg == null ? null : Jids.parse(msg.attributeValue("from"));
        return from != null && "groupchat".equals(msg.attributeValue("type")) && Jids.key(from).equals(Jids.key(room))
            ? msg : null;
    }

    /** A room's copy of the sender's own message, for their other devices. */
    private static boolean isOwnCopy(Element wrapper) {
        Element hint = Xml.child(wrapper, "no-push", Xml.HINTS);
        return hint != null && "own".equals(hint.attributeValue("kind"));
    }

    /**
     * Whether there is something to see. Under OMEMO 2 only a payload with a
     * body beside it: one without is a sealed receipt, marker or reaction.
     */
    static boolean hasContent(Element msg) {
        Element body = Xml.own(msg, "body");
        return body != null && !body.getText().isEmpty()
            || Xml.has(msg, "file-sharing", Xml.SFS) // an album's announcement
            || Xml.has(Xml.child(msg, "encrypted", Xml.OMEMO_LEGACY), "payload", Xml.OMEMO_LEGACY);
    }

    /** Whether its content is encrypted, not a sealed signal's or a key's alone. */
    static boolean isEncrypted(Element msg) {
        Element body = Xml.own(msg, "body");
        boolean told = body != null && !body.getText().isEmpty();
        Element megolm = Xml.child(msg, "event", Xml.MEGOLM);
        return Xml.has(Xml.child(msg, "encrypted", Xml.OMEMO_LEGACY), "payload", Xml.OMEMO_LEGACY)
            || told && (Xml.has(msg, "encrypted", Xml.OMEMO)
                || megolm != null && "m.room.encrypted".equals(megolm.attributeValue("type")));
    }

    /** Archived, but no new thing to see: album sources, corrections, retractions, moderation, reactions. */
    static boolean isQuietKind(Element msg) {
        return Xml.has(msg, "attach-to", Xml.ATTACHING) && Xml.has(msg, "sources", Xml.SFS)
            || Xml.has(msg, "replace", Xml.CORRECT)
            || Xml.hasAny(msg, "retract", Xml.RETRACT) || Xml.hasAny(msg, "moderated", Xml.MODERATE)
            || Xml.has(msg, "reactions", Xml.REACTIONS)
            || msg.elements("apply-to").stream().anyMatch(e -> e.getNamespaceURI().equals(Xml.FASTEN)
                && (Xml.hasAny(e, "retract", Xml.RETRACT) || Xml.hasAny(e, "moderated", Xml.MODERATE)));
    }

    /** An album's or a file's caption: its album or file was pushed. */
    private static boolean isCaption(Element msg) {
        return Xml.has(msg, "attach-to", Xml.ATTACHING) && msg.elements("fallback").stream()
            .anyMatch(e -> e.getNamespaceURI().equals(Xml.FALLBACK) && Xml.SFS.equals(e.attributeValue("for")));
    }

    private static boolean isChatter(Element e) {
        return e.getNamespaceURI().equals(Xml.CHATSTATES) || e.getNamespaceURI().equals(Xml.XEP0334)
            || e.getName().equals("thread");
    }

    private static boolean isDelayedBy(Element msg, String room) {
        return msg.elements("delay").stream()
            .anyMatch(d -> d.getNamespaceURI().equals(Xml.DELAY) && room.equals(Jids.key(d.attributeValue("from"))));
    }

    private static boolean isUnreadable(Element msg) {
        return Xml.has(msg, "event", Xml.MEGOLM) || Xml.has(msg, "openpgp", "urn:xmpp:openpgp:0") || Xml.has(msg, "x", "jabber:x:encrypted");
    }

    private static String archiveId(Element msg, String archive) {
        return msg.elements("stanza-id").stream().limit(MENTIONS_MAX)
            .filter(e -> e.getNamespaceURI().equals(Xml.STANZA_ID) && archive.equals(Jids.key(e.attributeValue("by"))))
            .map(e -> shortId(Xml.attr(e, "id"))).filter(Objects::nonNull).findFirst().orElse(null);
    }

    /** XEP-0372, XEP-0461 and XEP-0513 (0.1.0's element, and 0.1.1's in a XEP-0394 span). */
    private static List<Mention> mentions(Element msg) {
        List<Mention> found = new ArrayList<>();
        int seen = 0;
        for (Element e : msg.elements()) {
            String ns = e.getNamespaceURI();
            if (ns.equals(Xml.REFERENCE) && e.getName().equals("reference") && "mention".equals(e.attributeValue("type"))) {
                add(found, address(e.attributeValue("uri")));
            } else if (ns.equals(Xml.REPLY) && e.getName().equals("reply")) {
                add(found, address(e.attributeValue("to")));
            } else if (ns.equals(Xml.MENTIONS) && e.getName().equals("mention") && !isModified(e)) {
                if ((Xml.MENTIONS + "#channel").equals(e.attributeValue("mentions"))) {
                    found.add(new Mention(Mention.Type.CHANNEL, null, null));
                }
                String jid = Jids.key(e.attributeValue("jid"));
                add(found, jid == null ? null : new Mention(Mention.Type.ADDRESS, jid, null));
                add(found, occupant(e.attributeValue("occupantid")));
            } else if (ns.equals(Xml.MARKUP) && e.getName().equals("markup")) {
                for (Element span : e.elements("span")) {
                    for (Element m : span.elements("mention")) {
                        if (++seen > MENTIONS_MAX) {
                            return found;
                        }
                        if (!m.getNamespaceURI().equals(Xml.MENTIONS) || Registration.isTrue(m.attributeValue("active"))) {
                            continue;
                        }
                        if ((Xml.MENTIONS + "#channel").equals(m.attributeValue("type"))) {
                            found.add(new Mention(Mention.Type.CHANNEL, null, null));
                        } else if ((Xml.MENTIONS + "#occupant").equals(m.attributeValue("type"))) {
                            add(found, occupant(m.attributeValue("target")));
                        }
                    }
                }
            } else {
                continue;
            }
            if (++seen > MENTIONS_MAX) {
                break;
            }
        }
        return found;
    }

    private static void add(List<Mention> found, Mention m) {
        if (m != null) {
            found.add(m);
        }
    }

    private static Mention occupant(String id) {
        return id == null || id.isEmpty() || id.length() > ID_MAX ? null : new Mention(Mention.Type.OCCUPANT, id, null);
    }

    /** One with noping, or for those active now only, is none: a push is for a user who is not. */
    private static boolean isModified(Element mention) {
        return mention.elements().stream().anyMatch(e -> (e.getName().equals("noping") || e.getName().equals("active"))
            && (e.getNamespaceURI().isEmpty() || e.getNamespaceURI().equals(Xml.MENTIONS)
                || e.getNamespaceURI().equals(Xml.CLIENT)));
    }

    /** room@service/nick or a bare JID, with or without xmpp:, percent-encoded or not, a ?query dropped. */
    static Mention address(String uri) {
        if (uri == null || uri.length() > 3 * 3071) {
            return null;
        }
        String address = uri.startsWith("xmpp:") ? uri.substring(5) : uri;
        int query = address.indexOf('?');
        address = query < 0 ? address : address.substring(0, query);
        try {
            address = URLDecoder.decode(address.replace("+", "%2B"), StandardCharsets.UTF_8);
        } catch (IllegalArgumentException e) {
            // no percent-encoding: as it is
        }
        int slash = address.indexOf('/');
        String bare = Jids.bareKey(slash < 0 ? address : address.substring(0, slash));
        String nick = slash < 0 ? null : Jids.nick(address.substring(slash + 1));
        return bare == null || slash >= 0 && nick == null ? null : new Mention(Mention.Type.ADDRESS, bare, nick);
    }

    private static long stamp(String stamp, long otherwise) {
        try {
            return java.time.OffsetDateTime.parse(stamp).toInstant().toEpochMilli();
        } catch (RuntimeException e) {
            return otherwise;
        }
    }

    private static final Pattern CONTROL = Pattern.compile("[\\x00-\\x1F\\x7F-\\x9F\\u2028\\u2029]");
    private static final Pattern UNSEEN =
        Pattern.compile("[\\u061C\\u200B\\u200E\\u200F\\u202A-\\u202E\\u2060-\\u206F\\uFEFF]");

    static String shortId(String id) {
        return id == null || id.length() > ID_MAX || id.getBytes(StandardCharsets.UTF_8).length > ID_MAX ? null : id;
    }

    /** One line: control characters are spaces, marks of direction and characters of no width left out. */
    static String shown(String name) {
        return UNSEEN.matcher(CONTROL.matcher(name).replaceAll(" ")).replaceAll("").strip();
    }

    /** The first characters of a name, as it is shown; null when nothing is left. */
    static String capped(String name, int max) {
        if (name == null) {
            return null;
        }
        name = shown(name);
        if (name.isEmpty()) {
            return null;
        }
        return name.codePointCount(0, name.length()) <= max ? name : name.substring(0, name.offsetByCodePoints(0, max));
    }
}
