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

import org.jivesoftware.openfire.sasl.AnonymousSaslServer;
import org.jivesoftware.openfire.sasl.Failure;
import org.jivesoftware.openfire.sasl.SaslFailureException;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.LocalSession;

import javax.security.auth.callback.CallbackHandler;
import javax.security.sasl.SaslException;
import javax.security.sasl.SaslServer;
import javax.security.sasl.SaslServerFactory;
import java.security.Provider;
import java.util.Map;

/** Openfire's ANONYMOUS with the guests' admission after it: a security provider asked before Openfire's own. */
public final class GuestSasl extends Provider {
    static final String NAME = "AnotherImGuests";
    /** The running module's; without one nobody is admitted. */
    static volatile Admission admission;

    GuestSasl() {
        super(NAME, "1", "SASL ANONYMOUS for the rooms' guests");
        put("SaslServerFactory." + AnonymousSaslServer.NAME, Factory.class.getName());
    }

    /** Made by the security framework. */
    public static final class Factory implements SaslServerFactory {
        /** Never null: the next provider's ANONYMOUS, Openfire's own, would be taken then. */
        @Override
        public SaslServer createSaslServer(String mechanism, String protocol, String serverName, Map<String, ?> props,
                                           CallbackHandler handler) throws SaslException {
            if (props == null || !(props.get(LocalSession.class.getCanonicalName()) instanceof LocalClientSession session)) {
                throw new SaslFailureException(Failure.NOT_AUTHORIZED, "Only a client logs in anonymously");
            }
            return new Server(session);
        }

        @Override
        public String[] getMechanismNames(Map<String, ?> props) {
            return new String[]{AnonymousSaslServer.NAME};
        }
    }

    private static final class Server extends AnonymousSaslServer {
        private final LocalSession session;

        Server(LocalSession session) {
            super(session);
            this.session = session;
        }

        @Override
        public byte[] evaluateResponse(byte[] response) throws SaslException {
            byte[] answer = super.evaluateResponse(response);
            Admission current = admission;
            Failure refusal = current == null ? Failure.TEMPORARY_AUTH_FAILURE : current.refusal(session, response);
            if (refusal != null) {
                throw new SaslFailureException(refusal);
            }
            return answer;
        }
    }
}
