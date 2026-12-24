/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.common;

import org.jivesoftware.openfire.session.LocalSession;
import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

class BaseTest {
    @Test
    void theBaseOfTheBuildHasBoth() {
        assertTrue(Base.hasSasl2());
        assertNotNull(Base.method(LocalSession.class, "getLastDetachedDate"));
        LocalSession session = mock(LocalSession.class);
        assertNull(Base.detachedAt(session));
        when(session.getLastDetachedDate()).thenReturn(Instant.EPOCH);
        assertEquals(Instant.EPOCH, Base.detachedAt(session));
    }

    @Test
    void whatIsNotThereIsNoError() {
        assertFalse(Base.has("org.jivesoftware.openfire.sasl.NotThere", BaseTest.class.getClassLoader()));
        assertNull(Base.method(LocalSession.class, "notThere"));
    }
}
