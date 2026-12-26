/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.register;

import im.another.openfire.server.Props;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.handler.IQRegisterHandler;
import org.jivesoftware.openfire.user.UserManager;
import org.jivesoftware.openfire.user.UserProvider;
import org.junit.jupiter.api.Test;
import org.mockito.MockedStatic;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.when;

class PasswordChangeTest {
    /** The plugin's own word goes before Openfire's, which counts where there is none. */
    @Test
    void thePluginsPropertyFirst() {
        may(null, true, false, true);
        may(null, false, false, false);
        may("true", false, false, true);
        may("false", true, false, false);
        may("true", false, true, false);
    }

    private static void may(String own, boolean openfires, boolean readOnly, boolean expected) {
        XMPPServer server = mock(XMPPServer.class);
        IQRegisterHandler handler = mock(IQRegisterHandler.class);
        UserProvider provider = mock(UserProvider.class);
        when(server.getIQRegisterHandler()).thenReturn(handler);
        when(handler.canChangePassword()).thenReturn(openfires);
        when(provider.isReadOnly()).thenReturn(readOnly);
        try (Props props = new Props(); MockedStatic<XMPPServer> servers = mockStatic(XMPPServer.class);
             MockedStatic<UserManager> users = mockStatic(UserManager.class)) {
            if (own != null) {
                props.set("plugin.anotherim.register.password", own);
            }
            servers.when(XMPPServer::getInstance).thenReturn(server);
            users.when(UserManager::getUserProvider).thenReturn(provider);
            assertEquals(expected, new Accounts().mayChangePassword(), own + " " + openfires + " " + readOnly);
        }
    }
}
