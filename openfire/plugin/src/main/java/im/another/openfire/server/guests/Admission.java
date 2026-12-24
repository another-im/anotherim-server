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
package im.another.openfire.server.guests;

import im.another.openfire.server.common.Addresses;
import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.RateLimit;
import im.another.openfire.server.common.Settings;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.net.SASLAuthentication;
import org.jivesoftware.openfire.sasl.AnonymousSaslServer;
import org.jivesoftware.openfire.sasl.Failure;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.LocalSession;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.List;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Who becomes a guest: whoever solved the proof of work, at most guests.max-logins (20) an address in
 * guests.window seconds (60) and guests.max-sessions (1000) at once (properties plugin.anotherim.*); 0 is no limit. As
 * mod_guests on ejabberd: the stream's features carry
 * {@code <pow xmlns='https://ns.another.im/pow/0' algo='sha-256' prefix='PREFIX'>SUFFIX</pow>}, and the trace of
 * SASL ANONYMOUS is pow:PREFIX:SUFFIX:COUNTER with SHA-256(PREFIX COUNTER) ending in SUFFIX.
 * guests.pow is its hex digits, auto (the default) the registration's.
 */
class Admission {
    static final String NAMESPACE = "https://ns.another.im/pow/0";
    static final String CHALLENGE = "anotherim.guests.challenge";
    private static final Logger Log = LoggerFactory.getLogger(Admission.class);

    private final RateLimit rate = new RateLimit(50_000);
    /** The guests' sessions, by stream id. */
    private final Set<String> guests = ConcurrentHashMap.newKeySet();
    /** Whether the features can carry the proof of work; without them no client could solve it. */
    private volatile boolean announced;

    static int difficulty() {
        int digits = Settings.number("guests.pow", -1, "auto", -1);
        return Hashcash.digits(digits >= 0 ? digits : Settings.number("register.pow", 6));
    }

    private static int maxSessions() {
        return Settings.number("guests.max-sessions", 1000);
    }

    void announced(boolean announced) {
        this.announced = announced;
    }

    private boolean proofNeeded() {
        return announced && difficulty() > 0;
    }

    /** The challenge of a stream that is offered ANONYMOUS, a new one each time its features are sent. */
    List<Element> features(LocalClientSession session) {
        session.removeSessionData(CHALLENGE);
        if (session.getAuthToken() != null || !proofNeeded() || !AnonymousSaslServer.ENABLED.getValue()
                || !SASLAuthentication.getAdvertisedSASLMechanisms(session).orElse(Set.of()).contains(AnonymousSaslServer.NAME)) {
            return List.of();
        }
        Hashcash.Challenge challenge = new Hashcash.Challenge("", Hashcash.randomHex(12), Hashcash.label(difficulty()),
            Hashcash.now() + Hashcash.LIFETIME_MS);
        session.setSessionData(CHALLENGE, challenge);
        Element pow = DocumentHelper.createElement(QName.get("pow", NAMESPACE));
        pow.addAttribute("algo", "sha-256").addAttribute("prefix", challenge.prefix()).setText(challenge.label());
        return List.of(pow);
    }

    /** Why SESSION, whose login's trace is TRACE, is no guest; null when it is one. */
    Failure refusal(LocalSession session, byte[] trace) {
        String address = Addresses.of(session);
        if (proofNeeded() && !(session.removeSessionData(CHALLENGE) instanceof Hashcash.Challenge challenge
                && solved(challenge, trace, Hashcash.now()))) {
            Log.info("Refused an anonymous login from {}: no proof of work", address);
            return Failure.NOT_AUTHORIZED;
        }
        int max = maxSessions();
        if (max > 0 && guests.size() >= max) {
            Log.info("Refused an anonymous login from {}: too many guests", address);
            return Failure.TEMPORARY_AUTH_FAILURE;
        }
        if (!rate.acquire(address, Settings.number("guests.max-logins", 20),
                1000L * Settings.number("guests.window", 60), Hashcash.now())) {
            Log.info("Refused an anonymous login from {}: too many guests from this address", address);
            return Failure.TEMPORARY_AUTH_FAILURE;
        }
        return null;
    }

    static boolean solved(Hashcash.Challenge challenge, byte[] trace, long now) {
        if (trace == null || trace.length > 512) {
            return false;
        }
        String[] parts = new String(trace, java.nio.charset.StandardCharsets.UTF_8).split(":", -1);
        return parts.length == 4 && "pow".equals(parts[0]) && challenge.prefix().equals(parts[1])
            && challenge.label().equals(parts[2]) && !parts[3].isEmpty()
            && challenge.solvedBy(parts[1] + parts[3], now);
    }

    /** A guest's session is bound; false when logins at once made it one too many. */
    boolean entered(String streamId) {
        guests.add(streamId);
        int max = maxSessions();
        if (max > 0 && guests.size() > max) {
            guests.remove(streamId);
            return false;
        }
        return true;
    }

    void left(String streamId) {
        guests.remove(streamId);
    }
}
