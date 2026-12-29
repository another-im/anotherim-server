/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.jivesoftware.util.JiveGlobals;
import org.mockito.MockedStatic;
import org.mockito.Mockito;

import java.util.HashMap;
import java.util.Map;
import java.util.function.Consumer;

/** Openfire's properties for a test: what the test sets, else the default asked with. */
public final class Props implements AutoCloseable {
    private final Map<String, String> values = new HashMap<>();
    private Consumer<String> changed = name -> { };
    private final MockedStatic<JiveGlobals> globals = Mockito.mockStatic(JiveGlobals.class, call -> {
        Object[] args = call.getArguments();
        String value = args.length > 0 && args[0] instanceof String name ? values().get(name) : null;
        return switch (call.getMethod().getName()) {
            case "getLocale" -> java.util.Locale.ENGLISH;
            case "getProperty" -> value != null || args.length < 2 ? value : args[1];
            case "getLongProperty" -> value != null ? Long.valueOf(value) : args[1];
            case "getIntProperty" -> value != null ? Integer.valueOf(value) : args[1];
            case "getBooleanProperty" -> value != null ? Boolean.valueOf(value) : args.length > 1 ? args[1] : Boolean.FALSE;
            case "setProperty" -> {
                changed.accept((String) args[0]);
                values().put((String) args[0], (String) args[1]);
                yield null;
            }
            default -> Mockito.RETURNS_DEFAULTS.answer(call);
        };
    });

    private Map<String, String> values() {
        return values;
    }

    public Props set(String name, Object value) {
        values.put(name, String.valueOf(value));
        return this;
    }

    /** What a property has now, or null. */
    public String get(String name) {
        return values.get(name);
    }

    /** CHANGED is called with the name of a property the plugin is about to set. */
    public Props onSet(Consumer<String> changed) {
        this.changed = changed;
        return this;
    }

    @Override
    public void close() {
        globals.close();
    }
}
