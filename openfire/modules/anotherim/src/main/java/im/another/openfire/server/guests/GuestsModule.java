/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.guests;

import im.another.openfire.server.Module;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.common.StreamFeatures;
import org.jivesoftware.openfire.SessionManager;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.event.SessionEventDispatcher;
import org.jivesoftware.openfire.event.SessionEventListener;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.Session;
import org.jivesoftware.util.JiveGlobals;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.StreamError;

import java.security.Security;

/**
 * The rooms' guests: anonymous sessions (Openfire's own xmpp.auth.anonymous, with ANONYMOUS among sasl.mechs) with a
 * fence (Fence, plugin.anotherim.guests.services) and an admission (Admission). With plugin.anotherim.guests.on the
 * module turns anonymous logins on itself, once both are there. With anonymous logins off there are none
 * and the module only watches.
 */
public class GuestsModule implements Module, SessionEventListener {
    private static final Logger Log = LoggerFactory.getLogger(GuestsModule.class);

    private static final String ANONYMOUS = "xmpp.auth.anonymous";

    private final Fence fence = new Fence();
    private final Admission admission = new Admission();
    private StreamFeatures features;

    @Override
    public String name() {
        return "guests";
    }

    /** The fence first and first of all interceptors: no guest is ever without it. */
    @Override
    public void start() {
        InterceptorManager.getInstance().addInterceptor(0, fence);
        SessionEventDispatcher.addListener(this);
        for (ClientSession session : SessionManager.getInstance().getSessions()) {
            if (session.isAuthenticated() && session.isAnonymousUser()) {
                anonymousSessionCreated(session);
            }
        }
        features = StreamFeatures.register(admission::features);
        admission.announced(features != null);
        if (features == null) {
            Log.warn("Guests log in without a proof of work: this Openfire has no stream feature providers to announce it with");
        }
        GuestSasl.admission = admission;
        Security.removeProvider(GuestSasl.NAME);
        Security.insertProviderAt(new GuestSasl(), 1);
        if (Settings.on("guests.on", false)) { // last: until here nobody logs in without an account
            JiveGlobals.setProperty(ANONYMOUS, "true");
        }
    }

    /**
     * Ends the guests' sessions, and with the server going on anonymous logins too: nothing would hold them in after
     * this. They stay off until somebody sets the property again. With the server going down too when the module turned
     * them on itself: the property is kept in the database, and the next start may be one without the plugin.
     */
    @Override
    public void stop() {
        boolean down = XMPPServer.getInstance().isShuttingDown();
        if ((!down || Settings.on("guests.on", false)) && JiveGlobals.getBooleanProperty(ANONYMOUS, false)) {
            JiveGlobals.setProperty(ANONYMOUS, "false");
            if (!down) {
                Log.warn("Anonymous logins are off now: the guests' fence goes with the plugin. {} turns them on again", ANONYMOUS);
            }
        }
        Security.removeProvider(GuestSasl.NAME);
        GuestSasl.admission = null;
        if (features != null) {
            features.unregister();
        }
        for (ClientSession session : SessionManager.getInstance().getSessions()) {
            if (session.isAuthenticated() && session.isAnonymousUser()) {
                close(session, StreamError.Condition.system_shutdown);
            }
        }
        SessionEventDispatcher.removeListener(this);
        InterceptorManager.getInstance().removeInterceptor(fence);
    }

    private static void close(Session session, StreamError.Condition condition) {
        session.markNonResumable();
        session.close(new StreamError(condition));
    }

    @Override
    public void anonymousSessionCreated(Session session) {
        if (!admission.entered(session.getStreamID().getID())) {
            Log.info("A guest's session ended: too many guests");
            close(session, StreamError.Condition.resource_constraint);
        }
    }

    @Override
    public void anonymousSessionDestroyed(Session session) {
        admission.left(session.getStreamID().getID());
    }

    @Override
    public void sessionCreated(Session session) {
    }

    @Override
    public void sessionDestroyed(Session session) {
    }

    @Override
    public void resourceBound(Session session) {
    }
}
