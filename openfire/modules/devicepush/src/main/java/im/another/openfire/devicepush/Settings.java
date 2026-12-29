/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.jivesoftware.util.JiveGlobals;

import java.security.SecureRandom;
import java.util.Base64;

/** The plugin's properties, read as they are now; ejabberd's mod_apush has the same with the same defaults. */
record Settings(long graceMs, long deferredMaxMs, long windowMs, long sealedWindowMs, long unackedMessageMs, long unackedCallMs,
                boolean readPush, int maxRegistrations, boolean plain) {
    private static final String PREFIX = "plugin.devicepush.";
    /** Where they were while push was a part of anotherim-server's plugin. */
    private static final String BEFORE = "plugin.anotherim.push.";

    static final Settings DEFAULTS = new Settings(120_000, 120_000, 20_000, 60_000, 5_000, 2_000, true, 20, false);

    static Settings current() {
        return new Settings(seconds("grace", 120), seconds("deferredMax", 120), seconds("window", 20),
            seconds("sealedWindow", 60),
            seconds("unackedMessage", 5), seconds("unackedCall", 2),
            JiveGlobals.getBooleanProperty(PREFIX + "readPush", true),
            Math.max(1, Math.min(100, JiveGlobals.getIntProperty(PREFIX + "maxRegistrations", 20))),
            JiveGlobals.getBooleanProperty(PREFIX + "plain", false));
    }

    /** Copies the properties of the plugin this was a part of, once; they stay there for a way back. */
    static void takeOver() {
        for (String old : JiveGlobals.getPropertyNames()) {
            String name = PREFIX + old.substring(Math.min(old.length(), BEFORE.length()));
            if (old.startsWith(BEFORE) && JiveGlobals.getProperty(name) == null) {
                JiveGlobals.setProperty(name, JiveGlobals.getProperty(old), old.endsWith("collapseSecret"));
            }
        }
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
