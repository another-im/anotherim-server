/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.access;

import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.container.Plugin;

import java.util.List;
import java.util.Map;

/** An account's push registrations (XEP-0357), listed and revoked with the client that made them. */
public interface PushRegistrations {
    /** One: the push service's JID, and the resource of the session that enabled it last. CREATED in seconds. */
    record Registration(String id, String service, String resource, long created) {
    }

    List<Registration> of(String username) throws Exception;

    /** Deletes one, or with null all; done when it returns, and throws when that cannot be done. */
    void delete(String username, String id) throws Exception;

    /** The plugin devicepush's, asked by name: the two may be loaded in any order, and one be there without the other. */
    PushRegistrations DEVICEPUSH = new PushRegistrations() {
        @Override
        public List<Registration> of(String username) throws Exception {
            Plugin push = plugin();
            return push == null ? List.of() : ((List<?>) push.getClass().getMethod("registrations", String.class).invoke(push, username))
                .stream().map(r -> (Map<?, ?>) r).map(r -> new Registration((String) r.get("id"), (String) r.get("service"),
                    (String) r.get("resource"), (Long) r.get("created") / 1000)).toList();
        }

        @Override
        public void delete(String username, String id) throws Exception {
            Plugin push = plugin();
            if (push != null) {
                push.getClass().getMethod("drop", String.class, String.class).invoke(push, username, id);
            }
        }

        private static Plugin plugin() {
            return XMPPServer.getInstance().getPluginManager().getPluginByCanonicalName("devicepush").orElse(null);
        }
    };

    /** All of a deleted account's. */
    static void forget(String username) {
        try {
            DEVICEPUSH.delete(username, null);
        } catch (Exception e) {
            throw new IllegalStateException("The push registrations are not deleted yet", e);
        }
    }
}
