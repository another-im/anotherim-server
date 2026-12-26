/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.access;

import im.another.openfire.server.push.PushModule;

import java.util.List;

/** An account's push registrations (XEP-0357), listed and revoked with the client that made them. */
public interface PushRegistrations {
    /** One: the push service's JID, and the resource of the session that enabled it last. CREATED in seconds. */
    record Registration(String id, String service, String resource, long created) {
    }

    List<Registration> of(String username) throws Exception;

    /** Deletes one, soon; throws when that cannot be done. */
    void delete(String username, String id) throws Exception;

    /** The module push's. */
    static PushRegistrations of(PushModule push) {
        return new PushRegistrations() {
            @Override
            public List<Registration> of(String username) {
                return push.list(username).stream()
                    .map(r -> new Registration(r.id(), r.service(), r.resource(), r.created() / 1000)).toList();
            }

            @Override
            public void delete(String username, String id) {
                if (!push.revoke(username, id)) {
                    throw new IllegalStateException("The push module takes no more work");
                }
            }
        };
    }
}
