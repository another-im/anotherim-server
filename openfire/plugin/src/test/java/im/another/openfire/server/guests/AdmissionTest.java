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

import im.another.openfire.server.Props;
import im.another.openfire.server.common.HashcashTest;
import org.dom4j.Element;
import org.jivesoftware.openfire.net.SASLAuthentication;
import org.jivesoftware.openfire.sasl.Failure;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.LocalSession;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import javax.security.sasl.Sasl;
import javax.security.sasl.SaslException;
import javax.security.sasl.SaslServer;
import java.nio.charset.StandardCharsets;
import java.security.Security;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.*;

/** mod_guests_tests.erl's cases of the proof of work, the rate and the cap, by name. */
class AdmissionTest {
    private final Admission admission = new Admission();
    private Props props;

    @BeforeEach
    void setUp() {
        props = new Props().set("xmpp.auth.anonymous", "true").set("plugin.anotherim.guests.pow", 2)
            .set("plugin.anotherim.guests.max-logins", 3).set("plugin.anotherim.guests.max-sessions", 5);
        admission.announced(true);
    }

    @AfterEach
    void tearDown() {
        props.close();
    }

    static LocalClientSession session(String address) throws Exception {
        LocalClientSession session = mock(LocalClientSession.class);
        Map<String, Object> data = new HashMap<>();
        when(session.setSessionData(anyString(), any())).thenAnswer(c -> data.put(c.getArgument(0), c.getArgument(1)));
        when(session.getSessionData(anyString())).thenAnswer(c -> data.get(c.<String>getArgument(0)));
        when(session.removeSessionData(anyString())).thenAnswer(c -> data.remove(c.<String>getArgument(0)));
        when(session.getHostAddress()).thenReturn(address);
        data.put(SASLAuthentication.AVAILABLE_MECHANISMS_FOR_SESSION, Set.of("ANONYMOUS", "SCRAM-SHA-256"));
        return session;
    }

    private Element challenge(LocalClientSession session) {
        List<Element> features = admission.features(session);
        assertEquals(1, features.size());
        Element pow = features.get(0);
        assertEquals("https://ns.another.im/pow/0", pow.getNamespaceURI());
        assertEquals("pow", pow.getName());
        assertEquals("sha-256", pow.attributeValue("algo"));
        assertEquals(2, pow.getText().length());
        return pow;
    }

    private static String trace(Element pow) {
        String prefix = pow.attributeValue("prefix");
        return "pow:" + prefix + ":" + pow.getText() + ":" + HashcashTest.solve(prefix, pow.getText());
    }

    private Failure login(LocalClientSession session, String trace) {
        return admission.refusal(session, trace == null ? null : trace.getBytes(StandardCharsets.UTF_8));
    }

    @Test
    void theProofOfWorkIsOfferedAndChecked() throws Exception {
        LocalClientSession session = session("192.0.2.50");
        assertNull(login(session, trace(challenge(session))));
        // no ANONYMOUS among the stream's mechanisms, none asked
        session.setSessionData(SASLAuthentication.AVAILABLE_MECHANISMS_FOR_SESSION, Set.of("SCRAM-SHA-256"));
        assertEquals(List.of(), admission.features(session));
    }

    @Test
    void aWrongMissingUsedOrLateProofIsRefused() throws Exception {
        LocalClientSession session = session("192.0.2.51");
        Element pow = challenge(session);
        assertEquals(Failure.NOT_AUTHORIZED, login(session, "pow:" + pow.attributeValue("prefix") + ":" + pow.getText() + ":"
            + HashcashTest.wrong(pow.attributeValue("prefix"), pow.getText())));
        assertEquals(Failure.NOT_AUTHORIZED, login(session, trace(pow)), "used up by the wrong one");
        challenge(session);
        assertEquals(Failure.NOT_AUTHORIZED, login(session, null));
        String good = trace(challenge(session));
        assertNull(login(session, good));
        assertEquals(Failure.NOT_AUTHORIZED, login(session, good), "used");
        Element another = challenge(session("192.0.2.52"));
        challenge(session);
        assertEquals(Failure.NOT_AUTHORIZED, login(session, trace(another)), "another stream's");
        for (String trace : new String[]{"pow:00:ffff:1", "pow::", "", ":::", "guest", "x".repeat(600)}) {
            challenge(session);
            assertEquals(Failure.NOT_AUTHORIZED, login(session, trace), trace);
        }
        // late
        Element late = challenge(session);
        var c = (im.another.openfire.server.common.Hashcash.Challenge) session.getSessionData(Admission.CHALLENGE);
        byte[] answer = trace(late).getBytes(StandardCharsets.UTF_8);
        assertTrue(Admission.solved(c, answer, c.expiresAt() - 1));
        assertFalse(Admission.solved(c, answer, c.expiresAt()));
    }

    @Test
    void noProofAskedNoneOfferedATraceIgnored() throws Exception {
        props.set("plugin.anotherim.guests.pow", 0);
        LocalClientSession session = session("192.0.2.53");
        assertEquals(List.of(), admission.features(session));
        assertNull(login(session, "pow:00:00:1"));
    }

    @Test
    void anOpenfireThatCannotAnnounceItAsksNone() throws Exception {
        admission.announced(false);
        LocalClientSession session = session("192.0.2.54");
        assertEquals(List.of(), admission.features(session));
        assertNull(login(session, null));
    }

    @Test
    void autoIsARegistrationsDifficulty() {
        props.set("plugin.anotherim.guests.pow", "auto");
        assertEquals(6, Admission.difficulty());
        props.set("plugin.anotherim.register.pow", 4);
        assertEquals(4, Admission.difficulty());
    }

    @Test
    void threeLoginsPerAddressInAWindowAnIpv6Subnet64AsOne() throws Exception {
        props.set("plugin.anotherim.guests.pow", 0);
        for (String[] host : new String[][]{{"192.0.2.9", "192.0.2.9", "::ffff:192.0.2.9", "192.0.2.9"},
            {"2001:db8:1:2::1", "2001:db8:1:2:9:9:9:9", "2001:db8:1:2::1", "2001:db8:1:2::7"}}) {
            for (int i = 0; i < 3; i++) {
                assertNull(login(session(host[i]), null));
            }
            assertEquals(Failure.TEMPORARY_AUTH_FAILURE, login(session(host[3]), null));
        }
        assertNull(login(session("192.0.2.10"), null));
        assertNull(login(session("2001:db8:1:3::1"), null));
    }

    @Test
    void fiveGuestsAtOnce() throws Exception {
        props.set("plugin.anotherim.guests.pow", 0);
        for (int i = 0; i < 5; i++) {
            assertTrue(admission.entered("s" + i));
        }
        assertEquals(Failure.TEMPORARY_AUTH_FAILURE, login(session("203.0.113.1"), null));
        assertFalse(admission.entered("s5"), "admitted beside others, bound too late");
        admission.left("s0");
        assertNull(login(session("203.0.113.1"), null));
    }

    /** The mechanism as Openfire makes it: through the security framework, ours before any other provider's. */
    @Test
    void theProviderAsksTheAdmission() throws Exception {
        Security.insertProviderAt(new GuestSasl(), 1);
        try {
            LocalClientSession session = session("192.0.2.60");
            Map<String, Object> bound = Map.of(LocalSession.class.getCanonicalName(), session);
            assertThrows(SaslException.class, () -> Sasl.createSaslServer("ANONYMOUS", "xmpp", "example.com", Map.of(), null),
                "never the next provider's");
            SaslServer server = Sasl.createSaslServer("ANONYMOUS", "xmpp", "example.com", bound, null);
            assertEquals(GuestSasl.class.getName(), server.getClass().getEnclosingClass().getName());
        } finally {
            Security.removeProvider(GuestSasl.NAME);
        }
    }
}
