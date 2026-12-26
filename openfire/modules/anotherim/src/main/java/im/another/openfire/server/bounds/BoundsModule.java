/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.bounds;

import im.another.openfire.server.Module;
import org.jivesoftware.openfire.interceptor.InterceptorManager;

/** A limit on the size and structure of a message (Bounds), first of the interceptors that are there when it starts. */
public class BoundsModule implements Module {
    private final Gate gate = new Gate();

    @Override
    public String name() {
        return "bounds";
    }

    @Override
    public void start() {
        InterceptorManager.getInstance().addInterceptor(0, gate);
    }

    @Override
    public void stop() {
        InterceptorManager.getInstance().removeInterceptor(gate);
    }
}
