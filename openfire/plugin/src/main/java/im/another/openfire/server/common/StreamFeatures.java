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
package im.another.openfire.server.common;

import org.dom4j.Element;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Proxy;
import java.util.List;
import java.util.function.Function;

/**
 * Elements of ours in the stream features a client gets, through StreamFeatureProviders, a registry that a stock
 * Openfire lacks (openfire/patches/). Reached by reflection, so that the plugin is built for and runs on either.
 */
public final class StreamFeatures {
    private static final Logger Log = LoggerFactory.getLogger(StreamFeatures.class);
    private static final String REGISTRY = "org.jivesoftware.openfire.net.StreamFeatureProviders";
    private static final String PROVIDER = "org.jivesoftware.openfire.net.StreamFeatureProvider";

    private final Class<?> providerType;
    private final Object provider;

    private StreamFeatures(Class<?> providerType, Object provider) {
        this.providerType = providerType;
        this.provider = provider;
    }

    /** Registers FEATURES, asked at each stream's features; null when this Openfire has no such registry. */
    public static StreamFeatures register(Function<LocalClientSession, List<Element>> features) {
        try {
            ClassLoader loader = LocalClientSession.class.getClassLoader();
            Class<?> type = Class.forName(PROVIDER, true, loader);
            Object proxy = Proxy.newProxyInstance(StreamFeatures.class.getClassLoader(), new Class<?>[]{type}, handler(features));
            Class.forName(REGISTRY, true, loader).getMethod("register", type).invoke(null, proxy);
            return new StreamFeatures(type, proxy);
        } catch (ClassNotFoundException | NoSuchMethodException e) {
            return null;
        } catch (ReflectiveOperationException e) {
            Log.warn("Stream features could not be registered", e);
            return null;
        }
    }

    public void unregister() {
        try {
            Class.forName(REGISTRY, true, providerType.getClassLoader()).getMethod("unregister", providerType).invoke(null, provider);
        } catch (ReflectiveOperationException e) {
            Log.warn("Stream features could not be unregistered", e);
        }
    }

    static InvocationHandler handler(Function<LocalClientSession, List<Element>> features) {
        return (proxy, method, args) -> switch (method.getName()) {
            case "getStreamFeatures" -> features.apply((LocalClientSession) args[0]);
            case "equals" -> proxy == args[0];
            case "hashCode" -> System.identityHashCode(proxy);
            case "toString" -> "anotherim stream features";
            default -> throw new UnsupportedOperationException(method.getName());
        };
    }
}
