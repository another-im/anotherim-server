/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.guests;

import im.another.openfire.server.Props;
import org.jivesoftware.openfire.SessionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.MockedStatic;

import java.security.Security;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/** Anonymous logins are there with the fence, and never without it. */
class GuestsModuleTest {
    private static final String ANONYMOUS = "xmpp.auth.anonymous";
    private static final String WANTED = "plugin.anotherim.guests.on";

    private final InterceptorManager interceptors = mock(InterceptorManager.class);
    private final SessionManager sessions = mock(SessionManager.class);
    private MockedStatic<InterceptorManager> interceptorManager;
    private MockedStatic<SessionManager> sessionManager;
    private final XMPPServer xmpp = mock(XMPPServer.class);
    private MockedStatic<XMPPServer> server;
    private Props props;

    @BeforeEach
    void setUp() {
        interceptorManager = mockStatic(InterceptorManager.class);
        interceptorManager.when(InterceptorManager::getInstance).thenReturn(interceptors);
        sessionManager = mockStatic(SessionManager.class);
        sessionManager.when(SessionManager::getInstance).thenReturn(sessions);
        when(sessions.getSessions()).thenReturn(List.of());
        server = mockStatic(XMPPServer.class);
        server.when(XMPPServer::getInstance).thenReturn(xmpp);
        props = new Props().set(ANONYMOUS, false);
    }

    @AfterEach
    void tearDown() {
        Security.removeProvider(GuestSasl.NAME);
        props.close();
        server.close();
        sessionManager.close();
        interceptorManager.close();
    }

    @Test
    void theModuleTurnsThemOnOnceTheFenceAndTheAdmissionAreThere() {
        props.set(WANTED, true).onSet(name -> {
            assertEquals(ANONYMOUS, name);
            verify(interceptors).addInterceptor(anyInt(), any());
            assertNotNull(Security.getProvider(GuestSasl.NAME));
            assertNotNull(GuestSasl.admission);
        });
        GuestsModule module = new GuestsModule();
        module.start();
        assertEquals("true", props.get(ANONYMOUS));
        module.stop();
        assertEquals("false", props.get(ANONYMOUS));
        assertNull(Security.getProvider(GuestSasl.NAME));
    }

    @Test
    void aFenceThatCannotBePutUpLeavesThemOff() {
        props.set(WANTED, true);
        doThrow(new IllegalStateException("no")).when(interceptors).addInterceptor(anyInt(), any());
        assertThrows(IllegalStateException.class, () -> new GuestsModule().start());
        assertEquals("false", props.get(ANONYMOUS));
    }

    @Test
    void whereNobodyAskedForGuestsNothingIsTurnedOn() {
        new GuestsModule().start();
        assertEquals("false", props.get(ANONYMOUS));
    }

    /** The property is kept in the database: the next start may be one without the plugin. */
    @Test
    void whatTheModuleTurnedOnIsOffAgainAfterAShutdown() {
        props.set(WANTED, true);
        GuestsModule module = new GuestsModule();
        module.start();
        when(xmpp.isShuttingDown()).thenReturn(true);
        module.stop();
        assertEquals("false", props.get(ANONYMOUS));
    }

    @Test
    void aShutdownLeavesAnAdministratorsOwnSetting() {
        props.set(ANONYMOUS, true);
        GuestsModule module = new GuestsModule();
        module.start();
        when(xmpp.isShuttingDown()).thenReturn(true);
        module.stop();
        assertEquals("true", props.get(ANONYMOUS));
    }

    @Test
    void anAdministratorsOwnSettingStaysAndIsFenced() {
        props.set(ANONYMOUS, true);
        new GuestsModule().start();
        assertEquals("true", props.get(ANONYMOUS));
        verify(interceptors).addInterceptor(anyInt(), any());
        assertTrue(Security.getProvider(GuestSasl.NAME) != null);
    }
}
