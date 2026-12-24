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
package im.another.openfire.server;

import org.jivesoftware.util.JiveGlobals;
import org.mockito.MockedStatic;
import org.mockito.Mockito;

import java.util.HashMap;
import java.util.Map;

/** Openfire's properties for a test: what the test sets, else the default asked with. */
public final class Props implements AutoCloseable {
    private final Map<String, String> values = new HashMap<>();
    private final MockedStatic<JiveGlobals> globals = Mockito.mockStatic(JiveGlobals.class, call -> {
        Object[] args = call.getArguments();
        String value = args.length > 0 && args[0] instanceof String name ? values().get(name) : null;
        return switch (call.getMethod().getName()) {
            case "getLocale" -> java.util.Locale.ENGLISH;
            case "getProperty" -> value != null || args.length < 2 ? value : args[1];
            case "getIntProperty" -> value != null ? Integer.valueOf(value) : args[1];
            case "getBooleanProperty" -> value != null ? Boolean.valueOf(value) : args.length > 1 ? args[1] : Boolean.FALSE;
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

    @Override
    public void close() {
        globals.close();
    }
}
