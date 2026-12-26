/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.jivesoftware.util.JiveGlobals;

/** The plugin's settings: Openfire properties named plugin.anotherim.*, read at each use. */
public final class Settings {
    private static final String PREFIX = "plugin.anotherim.";

    private Settings() {
    }

    /** A number of 0 or more; WORD stands for MEANING; UNSET when there is none or it is something else. */
    public static int number(String name, int unset, String word, int meaning) {
        String value = JiveGlobals.getProperty(PREFIX + name);
        if (value == null) {
            return unset;
        }
        if (value.trim().equalsIgnoreCase(word)) {
            return meaning;
        }
        try {
            int number = Integer.parseInt(value.trim());
            return number >= 0 ? number : unset;
        } catch (NumberFormatException e) {
            return unset;
        }
    }

    public static int number(String name, int unset) {
        return number(name, unset, "", unset);
    }

    public static String text(String name) {
        return JiveGlobals.getProperty(PREFIX + name, "");
    }

    public static boolean on(String name, boolean unset) {
        return JiveGlobals.getBooleanProperty(PREFIX + name, unset);
    }
}
