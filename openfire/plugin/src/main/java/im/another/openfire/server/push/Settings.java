/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.jivesoftware.util.JiveGlobals;

import java.security.SecureRandom;
import java.util.Base64;

/** The module's properties, read as they are now; ejabberd's mod_apush has the same with the same defaults. */
record Settings(long graceMs, long deferredMaxMs, long windowMs, long sealedWindowMs, long unackedMessageMs, long unackedCallMs,
                boolean readPush, int maxRegistrations) {
    private static final String PREFIX = "plugin.anotherim.push.";

    static final Settings DEFAULTS = new Settings(120_000, 120_000, 20_000, 60_000, 5_000, 2_000, true, 20);

    static Settings current() {
        return new Settings(seconds("grace", 120), seconds("deferredMax", 120), seconds("window", 20),
            seconds("sealedWindow", 60),
            seconds("unackedMessage", 5), seconds("unackedCall", 2),
            JiveGlobals.getBooleanProperty(PREFIX + "readPush", true),
            Math.max(1, Math.min(100, JiveGlobals.getIntProperty(PREFIX + "maxRegistrations", 20))));
    }

    /** Whether the deployment runs without our push service: push is then the pushnotification plugin's. Read when the module starts. */
    static boolean plain() {
        return JiveGlobals.getBooleanProperty(PREFIX + "plain", false);
    }

    /** Whether push.<domain> is closed to other servers in the plain mode: another App Server stands there. */
    static boolean fence() {
        return JiveGlobals.getBooleanProperty(PREFIX + "fence", false);
    }

    /** Whether Openfire asks for an acknowledgement of each stanza; else a healthy client may be silent for long. */
    static boolean asksEachTime() {
        return JiveGlobals.getLongProperty("stream.management.requestFrequency", 5) == 1;
    }

    /** Days a registration no session enabled again is kept; 0 for ever. */
    static int staleAfterDays() {
        return Math.max(0, JiveGlobals.getIntProperty(PREFIX + "staleAfter", 30));
    }

    /** How long a session with push is held for resumption while nothing is pushed for it. */
    static long holdMs() {
        return seconds("hold", 24 * 3600);
    }

    private static long seconds(String name, int otherwise) {
        return 1000L * Math.max(0, Math.min(7 * 24 * 3600, JiveGlobals.getIntProperty(PREFIX + name, otherwise)));
    }

    /** The collapse tags' secret, made once and kept encrypted. */
    static byte[] collapseSecret() {
        String name = PREFIX + "collapseSecret";
        String kept = JiveGlobals.getProperty(name);
        if (kept != null) {
            try {
                byte[] secret = Base64.getDecoder().decode(kept);
                if (secret.length == 32) {
                    return secret;
                }
            } catch (IllegalArgumentException e) {
                // not ours: made anew
            }
        }
        byte[] secret = new byte[32];
        new SecureRandom().nextBytes(secret);
        JiveGlobals.setProperty(name, Base64.getEncoder().encodeToString(secret), true);
        return secret;
    }
}
