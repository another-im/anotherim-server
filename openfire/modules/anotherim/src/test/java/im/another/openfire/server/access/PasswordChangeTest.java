/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.access;

import im.another.openfire.server.common.Sessions;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.spi.BasicStreamIDFactory;
import org.jivesoftware.openfire.user.User;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.mockito.MockedStatic;
import org.xmpp.packet.JID;

import java.time.Duration;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.when;

class PasswordChangeTest {
    private final User ann = mock(User.class);
    private final List<ClientSession> sessions = new ArrayList<>();
    private final List<String> gone = new ArrayList<>();
    private final List<PushRegistrations.Registration> registrations = new ArrayList<>();
    private final PasswordChange change = new PasswordChange(new PushRegistrations() {
        @Override
        public List<Registration> of(String username) {
            return List.copyOf(registrations);
        }

        @Override
        public void delete(String username, String id) {
            gone.add("push " + id);
            registrations.removeIf(r -> r.id().equals(id));
        }
    }, username -> gone.add("tokens"));
    private MockedStatic<Sessions> all;
    private final List<Runnable> soon = new ArrayList<>();

    @BeforeEach
    void setUp() {
        when(ann.getUsername()).thenReturn("ann");
        all = mockStatic(Sessions.class);
        all.when(() -> Sessions.of("ann")).thenAnswer(call -> List.copyOf(sessions));
        all.when(() -> Sessions.reset(any(), any(), any())).thenAnswer(call -> {
            ClientSession session = call.getArgument(0);
            gone.add(session.getAddress().getResource());
            sessions.remove(session);
            return null;
        });
        all.when(() -> Sessions.later(any(), any())).thenAnswer(call -> {
            if (call.<Duration>getArgument(0).toSeconds() < 60) {
                soon.add(call.getArgument(1));
            }
            return null;
        });
        for (String resource : List.of("phone", "desktop", "lost")) {
            device(resource, new Date(1000));
        }
        registrations.add(new PushRegistrations.Registration("nobodys", "push.example.org", null, 1));
    }

    @AfterEach
    void close() {
        all.close();
    }

    private void soon() {
        List<Runnable> now = List.copyOf(soon);
        soon.clear();
        now.forEach(Runnable::run);
    }

    private Map<String, Object> byPhone() {
        return Map.of("type", "passwordModified", PasswordChange.BY, sessions.get(0));
    }

    private ClientSession device(String resource, Date since) {
        ClientSession session = mock(ClientSession.class);
        when(session.getAddress()).thenReturn(new JID("ann", "example.org", resource));
        when(session.getCreationDate()).thenReturn(since);
        when(session.getStreamID()).thenReturn(BasicStreamIDFactory.createStreamID(resource + since.getTime()));
        sessions.add(session);
        registrations.add(new PushRegistrations.Registration(resource, "push.example.org", resource, 1));
        return session;
    }

    @Test
    void theOthersEndAndTheirPushes() {
        change.userModified(ann, byPhone());
        assertEquals(List.of("tokens", "push desktop", "push lost", "push nobodys", "desktop", "lost"), gone);
        assertEquals(List.of("phone"), registrations.stream().map(PushRegistrations.Registration::id).toList());
    }

    @Test
    void anAdministratorsChangeEndsAll() {
        change.userModified(ann, Map.of("type", "passwordModified"));
        assertEquals(List.of(), sessions);
        assertEquals(List.of(), registrations);
    }

    @Test
    void anotherChangeOfTheAccountEndsNobody() {
        change.userModified(ann, Map.of("type", "nameModified"));
        change.userModified(ann, null);
        assertEquals(List.of(), gone);
    }

    @Test
    void aLoginThatWasUnderWayEndsAndANewOneStays() {
        change.userModified(ann, byPhone());
        gone.clear();
        device("late", new Date(2000));
        device("new", new Date(System.currentTimeMillis() + 1000));
        soon();
        assertEquals(List.of("late", "push late"), gone);
    }

    /** The one that stays is known by its stream: an old login may take its resource. */
    @Test
    void anOldLoginUnderTheKeptResourceEnds() {
        change.userModified(ann, byPhone());
        gone.clear();
        sessions.clear();
        device("phone", new Date(2000));
        soon();
        assertEquals("phone", gone.get(0));
    }

    @Test
    void anOldStreamThatLogsInMuchLaterEndsWhenItIsThere() {
        change.userModified(ann, byPhone());
        soon();
        gone.clear();
        change.bound(device("slow", new Date(2000)));
        assertEquals(List.of("tokens", "slow"), gone);
        soon();
        assertEquals(List.of("tokens", "slow", "push slow"), gone);
        change.bound(device("new", new Date(System.currentTimeMillis() + 1000)));
        change.bound(sessions.get(0));
        assertEquals(3, gone.size());
    }

    @Test
    void anEnableWhoseSessionIsGoneEnds() {
        change.userModified(ann, byPhone());
        gone.clear();
        registrations.add(new PushRegistrations.Registration("queued", "push.example.org", "desktop", 1));
        soon();
        assertEquals(List.of("push queued"), gone);
    }
}
