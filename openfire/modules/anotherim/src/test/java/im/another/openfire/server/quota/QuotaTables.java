/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

/** The quota's tables, for other packages' tests. */
public final class QuotaTables {
    private QuotaTables() {
    }

    public static void define() throws Exception {
        Quota.define();
    }

    /** Trims to a byte: how many messages went. */
    public static int trim(String username, String domain) throws Exception {
        return Quota.trim(username, domain, 1).messages();
    }

    public static void forget(String domain) throws Exception {
        Quota.forget(domain);
    }
}
