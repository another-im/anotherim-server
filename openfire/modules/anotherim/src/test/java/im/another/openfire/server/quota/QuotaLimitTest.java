/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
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
        assertEquals(5L << 30, Limits.option(Limits.MESSAGES, "5368709120"), "past an int");
    }
}
