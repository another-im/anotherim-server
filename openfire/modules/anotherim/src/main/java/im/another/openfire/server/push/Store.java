/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import java.util.List;

/** The registrations. An account's are changed from one thread only, its lane's. */
interface Store {
    List<Registration> of(String username);

    /** Adds it, or puts it in place of the one with the same id; false when it could not be kept. */
    boolean put(Registration registration);

    void delete(Registration registration);
}
