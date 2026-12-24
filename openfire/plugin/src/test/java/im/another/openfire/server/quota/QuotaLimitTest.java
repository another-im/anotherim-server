/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.quota;

import im.another.openfire.server.Props;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;

class QuotaLimitTest {
    @Test
    void noneIsSetIsNone() {
        try (Props props = new Props()) {
            assertEquals(Long.MAX_VALUE, QuotaModule.limit());
            props.set("plugin.anotherim.quota.limit", 0);
            assertEquals(Long.MAX_VALUE, QuotaModule.limit());
            props.set("plugin.anotherim.quota.limit", "many");
            assertEquals(Long.MAX_VALUE, QuotaModule.limit());
            props.set("plugin.anotherim.quota.limit", 134_217_728);
            assertEquals(134_217_728, QuotaModule.limit());
        }
        assertEquals(Long.MAX_VALUE, QuotaModule.limit(0), "openfirectl quota-cleanup where there is no limit");
    }
}
