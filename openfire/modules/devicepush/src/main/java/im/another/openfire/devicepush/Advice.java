/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.jivesoftware.util.JiveGlobals;

import java.util.ArrayList;
import java.util.List;

/**
 * Openfire's own settings that push leans on. Our image sets them (openfire.properties); on a server somebody else has
 * set up the log names each that is otherwise, with what does not work for it. Nothing is changed.
 */
final class Advice {
    private static final String IDLE = "xmpp.component.idle";
    private static final String ACTIVE = "xmpp.component.socket.active";
    private static final String ACKS = "stream.management.requestFrequency";
    private static final String ROUTE = "route.all-resources";

    private Advice() {
    }

    /** One line for each setting that is not right. COMPONENT: whether the server has an App Server of its own, push.DOMAIN. */
    static List<String> lines(boolean component) {
        List<String> lines = new ArrayList<>();
        if (component && !JiveGlobals.getBooleanProperty(ACTIVE, true)) {
            lines.add(line(ACTIVE, "true", "no component can connect, so your App Server cannot", "true"));
        }
        if (component && JiveGlobals.getLongProperty(IDLE, 360_000) > 0) {
            lines.add(line(IDLE, "360000", "an App Server with nothing to push says nothing and is disconnected again and again; "
                + "what comes meanwhile is late", "-1"));
        }
        if (!Settings.asksEachTime()) {
            lines.add(line(ACKS, "5", "the check for messages not acknowledged is off: a frozen phone is pushed only once its connection ends", "1"));
        }
        if (!JiveGlobals.getBooleanProperty(ROUTE, false)) {
            lines.add(line(ROUTE, "false", "a message reaches one of a person's sessions, not all", "true"));
        }
        return lines;
    }

    private static String line(String name, String unset, String what, String right) {
        String value = JiveGlobals.getProperty(name);
        return name + " is " + (value == null ? "not set (" + unset + ")" : value) + ": " + what + ". Set it to " + right + ".";
    }
}
