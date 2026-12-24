/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.common;

import org.jivesoftware.openfire.session.LocalSession;
import org.jivesoftware.openfire.streammanagement.StreamManager;

import java.lang.reflect.Method;
import java.time.Instant;

/**
 * Where the released Openfire 5.1.2 and the version after it differ, for one jar on both. The jar is built against the
 * later one: what 5.1.2 lacks is asked for by name here (and in push.UnackedQueue), and nowhere else but in the modules
 * that are not started there.
 */
public final class Base {
    private static final Method DETACHED = method(LocalSession.class, "getLastDetachedDate");

    private Base() {
    }

    /** Whether this Openfire has SASL2, Bind 2 and FAST, which the modules of the accounts are written for. */
    public static boolean hasSasl2() {
        return has("org.jivesoftware.openfire.sasl.MechanismName", Base.class.getClassLoader());
    }

    static boolean has(String type, ClassLoader loader) {
        try {
            Class.forName(type, false, loader);
            return true;
        } catch (ClassNotFoundException | LinkageError e) {
            return false;
        }
    }

    static Method method(Class<?> type, String name) {
        try {
            return type.getMethod(name);
        } catch (NoSuchMethodException e) {
            return null;
        }
    }

    /** When the session was last detached; null when it never was, or on 5.1.2, which does not say. */
    public static Instant detachedAt(LocalSession session) {
        try {
            return DETACHED == null ? null : (Instant) DETACHED.invoke(session);
        } catch (ReflectiveOperationException e) {
            return null;
        }
    }

    /** The session's stream manager, by the method both have: a client session's own has another type in the later one. */
    public static StreamManager streamManager(LocalSession session) {
        return session.getStreamManager();
    }
}
