/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.access;

import im.another.openfire.server.common.Sessions;
import org.jivesoftware.openfire.StreamID;
import org.jivesoftware.openfire.event.UserEventListener;
import org.jivesoftware.openfire.fast.FastTokenManager;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.user.User;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Duration;
import java.util.Date;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;

/**
 * A changed password ends the account's sessions, those that wait to be resumed too, and their push registrations. The
 * session that changed it stays with its own; an administrator's change names none and ends all. Openfire itself ends
 * the FAST tokens by the same event, which goes out after a change that succeeded.
 *
 * A login that began before the change may end after it: its session is ended when it is there, with the token it was
 * given, for as long as a stream may take to log in. A stream that began after the change logs in by the new password.
 */
public final class PasswordChange implements UserEventListener {
    /** In the event's parameters: the ClientSession that asked for the change. */
    public static final String BY = "anotherim.by";

    private static final Logger Log = LoggerFactory.getLogger(PasswordChange.class);
    /** Longer than Openfire lets a stream be without a login. */
    private static final Duration LOGIN = Duration.ofMinutes(5);
    private static final Duration SOON = Duration.ofSeconds(3);

    /** RESOURCE and STREAM: of the session that stays, null when none does. */
    private record Change(Date at, String resource, StreamID stream) {
        boolean ends(ClientSession session) {
            return !session.getStreamID().equals(stream) && session.getCreationDate().before(at);
        }
    }

    private final PushRegistrations push;
    private final Consumer<String> tokens;
    /** The last change of each account, for LOGIN. */
    private final Map<String, Change> recent = new ConcurrentHashMap<>();

    PasswordChange(PushRegistrations push) {
        this(push, FastTokenManager::invalidateTokens);
    }

    PasswordChange(PushRegistrations push, Consumer<String> tokens) {
        this.push = push;
        this.tokens = tokens;
    }

    @Override
    public void userModified(User user, Map<String, Object> params) {
        if (params == null || !"passwordModified".equals(params.get("type"))) {
            return;
        }
        String username = user.getUsername();
        ClientSession by = params.get(BY) instanceof ClientSession session ? session : null;
        Change change = new Change(new Date(), by == null ? null : by.getAddress().getResource(), by == null ? null : by.getStreamID());
        recent.put(username, change);
        // Openfire deletes them by the same event, maybe before this: one given since goes too. A later login meets bound()
        tokens.accept(username);
        endPushes(username, change, List.of());
        List<ClientSession> others = Sessions.of(username).stream().filter(s -> !s.getStreamID().equals(change.stream())).toList();
        others.forEach(PasswordChange::end);
        Log.info("The changed password of {} ended {} other sessions", username, others.size());
        Sessions.later(SOON, () -> late(username, change));
        Sessions.later(LOGIN, () -> recent.remove(username, change));
    }

    /** What was under way at the change: a login, and an enable of a session that has ended. */
    private void late(String username, Change change) {
        List<ClientSession> old = Sessions.of(username).stream().filter(change::ends).toList();
        old.forEach(PasswordChange::end);
        endPushes(username, change, Sessions.of(username).stream().filter(s -> !change.ends(s))
            .map(s -> s.getAddress().getResource()).toList());
    }

    /** A session has its resource. One whose stream began before the change is ended: it may have logged in by the old password. */
    void bound(ClientSession session) {
        String username = session.getAddress().getNode();
        Change change = username == null ? null : recent.get(username);
        if (change != null && change.ends(session)) {
            tokens.accept(username); // its own is there before it has its resource
            end(session);
            Sessions.later(SOON, () -> late(username, change));
        }
    }

    /** All but those of the session that stays and of the RESOURCES. */
    private void endPushes(String username, Change change, List<String> resources) {
        try {
            for (PushRegistrations.Registration registration : push.of(username)) {
                String resource = registration.resource();
                if (resource == null || !resource.equals(change.resource()) && !resources.contains(resource)) {
                    push.delete(username, registration.id());
                }
            }
        } catch (Exception e) {
            Log.error("The push registrations of {} are not all ended with the changed password", username, e);
        }
    }

    private static void end(ClientSession session) {
        Sessions.reset(session, "The password was changed", Duration.ofMillis(100));
    }

    @Override
    public void userCreated(User user, Map<String, Object> params) {
    }

    @Override
    public void userDeleting(User user, Map<String, Object> params) {
    }
}
