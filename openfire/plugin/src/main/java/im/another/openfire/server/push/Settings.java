/*
 * Copyright (C) 2026 Paavel A.
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package im.another.openfire.server.push;

import org.jivesoftware.util.JiveGlobals;

import java.security.SecureRandom;
import java.util.Base64;

/** The module's properties, read as they are now; ejabberd's mod_apush has the same with the same defaults. */
record Settings(long graceMs, long deferredMaxMs, long windowMs, long unackedMessageMs, long unackedCallMs,
                boolean readPush, int maxRegistrations) {
    private static final String PREFIX = "plugin.anotherim.push.";

    static final Settings DEFAULTS = new Settings(120_000, 120_000, 20_000, 5_000, 2_000, true, 20);

    static Settings current() {
        return new Settings(seconds("grace", 120), seconds("deferredMax", 120), seconds("window", 20),
            seconds("unackedMessage", 5), seconds("unackedCall", 2),
            JiveGlobals.getBooleanProperty(PREFIX + "readPush", true),
            Math.max(1, Math.min(100, JiveGlobals.getIntProperty(PREFIX + "maxRegistrations", 20))));
    }

    /** Whether Openfire asks for an acknowledgement of each stanza; else a healthy client may be silent for long. */
    static boolean asksEachTime() {
        return JiveGlobals.getIntProperty("stream.management.requestFrequency", 5) == 1;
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
