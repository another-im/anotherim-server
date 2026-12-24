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
package im.another.openfire.server.register;

import im.another.openfire.server.common.Addresses;
import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.RateLimit;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.tombstones.Tombstones;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.IQHandlerInfo;
import org.jivesoftware.openfire.sasl.MechanismName;
import org.jivesoftware.openfire.handler.IQHandler;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.user.User;
import org.jivesoftware.openfire.user.UserAlreadyExistsException;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.forms.DataForm;
import org.xmpp.forms.FormField;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.StreamError;

import java.lang.ref.WeakReference;
import java.sql.SQLException;
import java.util.Set;
import java.util.function.Function;

/**
 * In-band registration (XEP-0077) in place of Openfire's own handler, which IQRouter falls back to when this one is
 * removed. Before a login: the form with ejabberd's proof of work (captcha_pow: XEP-0158's SHA-256 field), one
 * account per address in plugin.anotherim.register.timeout seconds, an invitation's token (XEP-0445) instead of the proof,
 * the conflict for a deleted account's name, a ping answered once the form is open. After it: one's own password
 * and account; accounts for others only an administrator's.
 *
 * Errors never carry the request back: it held a password.
 */
class RegisterHandler extends IQHandler {
    static final String NAMESPACE = "jabber:iq:register";
    /** Session data of a stream before its login. */
    static final String FORM_OPEN = "anotherim.register.form";
    private static final String CHALLENGE = "anotherim.register.challenge";
    private static final String INVITE = "anotherim.register.invite";
    private static final String TRIES = "anotherim.register.tries";
    /** Session data after it: the connection it logged in on (a WeakReference). */
    static final String CONNECTION = "anotherim.register.connection";

    /** Names people take for the server's own voice: no client registers one, by an invitation neither; the administrator may. */
    private static final Set<String> ROLES = Set.of("admin", "administrator", "root", "sysadmin", "sysop", "support", "abuse",
        "security", "postmaster", "hostmaster", "webmaster", "noc");

    /** Registrations and tokens one stream may try; the stream ends at the next. */
    static final int MAX_TRIES = 10;
    private static final int MAX_USERNAME = 64;
    private static final int MAX_PASSWORD = 1024;
    private static final String INSTRUCTIONS = "Choose a username and password to register with this server";
    private static final Logger Log = LoggerFactory.getLogger(RegisterHandler.class);

    private final IQHandlerInfo info = new IQHandlerInfo("query", NAMESPACE);
    private final Function<JID, ClientSession> sessions;
    private final Accounts accounts;
    private final Invites invites;
    private final Contacts contacts;
    private final RateLimit rate = new RateLimit(20_000);

    /** A request refused with an error. */
    private static final class Refused extends Exception {
        final PacketError.Condition condition;

        Refused(PacketError.Condition condition, String text) {
            super(text, null, false, false);
            this.condition = condition;
        }
    }

    RegisterHandler(Function<JID, ClientSession> sessions, Accounts accounts, Invites invites, Contacts contacts) {
        super("Registration with proof of work and invitations");
        this.sessions = sessions;
        this.accounts = accounts;
        this.invites = invites;
        this.contacts = contacts;
    }

    static int difficulty() {
        return Hashcash.digits(Settings.number("register.pow", 6));
    }

    static long timeoutMs() {
        return 1000L * Settings.number("register.timeout", 600, "infinity", 0);
    }

    @Override
    public IQHandlerInfo getInfo() {
        return info;
    }

    /** Only this server's own streams may ask, and get their answer on the stream: before a login it has no route. */
    @Override
    public IQ handleIQ(IQ packet) {
        if (packet.isResponse()) {
            return null;
        }
        ClientSession session = sessions.apply(packet.getFrom());
        if (!(session instanceof LocalClientSession local)) {
            return error(packet, PacketError.Condition.not_allowed, "Only this server's own users may ask this");
        }
        IQ reply;
        try {
            reply = local.isAuthenticated() ? loggedIn(packet, local) : beforeLogin(packet, local);
        } catch (Refused e) {
            reply = error(packet, e.condition, e.getMessage());
        } catch (Exception e) {
            Log.error("A registration request failed", e);
            reply = error(packet, PacketError.Condition.internal_server_error, null);
        }
        if (reply != null) {
            if (!local.isAuthenticated()) {
                reply.setTo((JID) null); // it has no address yet
            }
            local.process(reply);
        }
        return null;
    }

    // Before the login

    private IQ beforeLogin(IQ packet, LocalClientSession session) throws Exception {
        if (session.getAuthToken() != null) { // logged in, no resource bound yet
            throw new Refused(PacketError.Condition.not_allowed, null);
        }
        Element query = packet.getChildElement();
        boolean set = packet.getType() == IQ.Type.set;
        switch (query.getName()) {
            case "ping": // XEP-0199, see PreLogin
                if (set || session.getSessionData(FORM_OPEN) == null) {
                    throw new Refused(PacketError.Condition.not_authorized, null);
                }
                return IQ.createResultIQ(packet);
            case "preauth": // XEP-0445, see PreLogin
                if (!set) {
                    throw new Refused(PacketError.Condition.bad_request, null);
                }
                checkOpen();
                if (!countTry(session)) {
                    return null;
                }
                Invites.Invite invite = invites.forAccount(query.attributeValue("token"));
                if (invite == null) {
                    throw new Refused(PacketError.Condition.item_not_found, "The token provided is either invalid or expired.");
                }
                session.setSessionData(INVITE, invite);
                return IQ.createResultIQ(packet);
            default:
                checkOpen();
                if (!set) {
                    return form(packet, session);
                }
                return countTry(session) ? register(packet, session) : null;
        }
    }

    private void checkOpen() throws Refused {
        if (!accounts.mayRegister()) {
            throw new Refused(PacketError.Condition.forbidden, "Access denied by service policy");
        }
    }

    private static boolean countTry(LocalClientSession session) {
        int tries = session.getSessionData(TRIES) instanceof Integer n ? n + 1 : 1;
        session.setSessionData(TRIES, tries);
        if (tries > MAX_TRIES) {
            session.markNonResumable();
            session.close(new StreamError(StreamError.Condition.policy_violation, "Too many registration attempts"));
            return false;
        }
        return true;
    }

    /** The stream's invitation, if it can still make an account. */
    private Invites.Invite invite(LocalClientSession session) throws SQLException {
        return session.getSessionData(INVITE) instanceof Invites.Invite i ? invites.byHash(i.hash()) : null;
    }

    private boolean proofNeeded(Invites.Invite invite) throws SQLException {
        return difficulty() > 0 && (invite == null || !invites.standsForProof(invite));
    }

    private IQ form(IQ packet, LocalClientSession session) throws SQLException {
        Invites.Invite invite = invite(session);
        session.setSessionData(FORM_OPEN, Boolean.TRUE);
        IQ reply = IQ.createResultIQ(packet);
        Element query = reply.setChildElement("query", NAMESPACE);
        if (!proofNeeded(invite)) {
            query.addElement("instructions").setText(INSTRUCTIONS);
            query.addElement("username").setText(invite == null || invite.accountName() == null ? "" : invite.accountName());
            query.addElement("password");
            return reply;
        }
        Hashcash.Challenge challenge = new Hashcash.Challenge(Hashcash.randomHex(16), accounts.domain().getDomain(),
            Hashcash.label(difficulty()), Hashcash.now() + Hashcash.LIFETIME_MS);
        session.setSessionData(CHALLENGE, challenge);
        query.addElement("instructions").setText("You need a client that supports x:data and CAPTCHA to register");
        query.add(challengeForm(challenge, packet.getID()));
        return reply;
    }

    /** ejabberd's registration form with captcha_pow: the clients solve the field SHA-256, whose label is the suffix. */
    static Element challengeForm(Hashcash.Challenge challenge, String stanzaId) {
        DataForm form = new DataForm(DataForm.Type.form);
        form.addInstruction(INSTRUCTIONS);
        field(form, "FORM_TYPE", FormField.Type.hidden, null, NAMESPACE);
        field(form, "username", FormField.Type.text_single, "User", null).setRequired(true);
        field(form, "password", FormField.Type.text_private, "Password", null).setRequired(true);
        field(form, "from", FormField.Type.hidden, "Attribute 'to' of stanza that triggered challenge", challenge.prefix());
        field(form, "challenge", FormField.Type.hidden, "Challenge ID", challenge.id()).setRequired(true);
        field(form, "sid", FormField.Type.hidden, "Stanza ID", stanzaId == null ? "" : stanzaId);
        field(form, "SHA-256", FormField.Type.text_single, challenge.label(), null).setRequired(true);
        return form.getElement();
    }

    private static FormField field(DataForm form, String var, FormField.Type type, String label, String value) {
        FormField field = form.addField();
        field.setVariable(var);
        field.setType(type);
        if (label != null) {
            field.setLabel(label);
        }
        if (value != null) {
            field.addValue(value);
        }
        return field;
    }

    private IQ register(IQ packet, LocalClientSession session) throws Exception {
        Element query = packet.getChildElement();
        if (query.element("remove") != null) {
            throw new Refused(PacketError.Condition.not_authorized, null);
        }
        Invites.Invite invite = invite(session);
        if (proofNeeded(invite)) {
            checkProof(query, session);
        }
        String username = username(value(query, "username"));
        String password = password(value(query, "password"));
        if (accounts.guestName(username) || ROLES.contains(username)) {
            throw new Refused(PacketError.Condition.forbidden, "Access denied by service policy");
        }
        String address = Addresses.of(session);
        if (!rate.acquire(address, 1, timeoutMs(), Hashcash.now())) {
            throw new Refused(PacketError.Condition.resource_constraint, "Users are not allowed to register accounts so quickly");
        }
        boolean made = false;
        try {
            create(username, password, invite);
            made = true;
        } finally {
            if (!made) {
                rate.release(address);
            }
        }
        session.removeSessionData(INVITE);
        Log.info("The account {} was registered from {}{}", username, address, invite == null ? "" : " by an invitation");
        if (invite != null && invite.contact()) {
            contacts.befriend(username, invite.inviter());
        }
        return IQ.createResultIQ(packet);
    }

    /** The stream's challenge, used up by any answer. */
    private static void checkProof(Element query, LocalClientSession session) throws Refused {
        if (query.element(QName.get("x", "jabber:x:data")) == null) {
            throw new Refused(PacketError.Condition.not_allowed, "You need a client that supports x:data and CAPTCHA to register");
        }
        String id = value(query, "challenge");
        String solution = value(query, "SHA-256");
        if (id == null || solution == null) {
            throw new Refused(PacketError.Condition.bad_request, "Incorrect CAPTCHA submit");
        }
        if (!(session.removeSessionData(CHALLENGE) instanceof Hashcash.Challenge challenge)
                || !challenge.id().equals(id) || !challenge.solvedBy(solution, Hashcash.now())) {
            throw new Refused(PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        }
    }

    private void create(String username, String password, Invites.Invite invite) throws Exception {
        if (accounts.tombstoned(username)) {
            throw new Refused(PacketError.Condition.conflict, Tombstones.TEXT);
        }
        if (accounts.exists(username)) {
            throw new Refused(PacketError.Condition.conflict, "User already exists");
        }
        if (invites.reserved(username, invite == null ? null : invite.hash())) {
            throw new Refused(PacketError.Condition.not_allowed, "Not allowed");
        }
        if (invite != null && !invites.redeem(invite, username)) {
            throw new Refused(PacketError.Condition.not_allowed, "The token provided is either invalid or expired.");
        }
        boolean made = false;
        try {
            accounts.create(username, password);
            made = true;
        } catch (UserAlreadyExistsException e) {
            throw new Refused(PacketError.Condition.conflict, "User already exists");
        } catch (RuntimeException e) {
            // two registrations of a name at once, or a name taken by the triggers' rule meanwhile
            if (e.getCause() instanceof SQLException sql && "23505".equals(sql.getSQLState())) {
                throw new Refused(PacketError.Condition.conflict, "User already exists");
            }
            throw e;
        } finally {
            if (!made && invite != null) {
                invites.unredeem(invite, username);
            }
        }
    }

    // After the login

    private IQ loggedIn(IQ packet, LocalClientSession session) throws Exception {
        Element query = packet.getChildElement();
        if (session.isAnonymousUser() || !"query".equals(query.getName())) {
            throw new Refused(PacketError.Condition.not_allowed, null);
        }
        User user = accounts.get(session.getAddress().getNode());
        if (packet.getType() == IQ.Type.get) {
            IQ reply = IQ.createResultIQ(packet);
            Element answer = reply.setChildElement("query", NAMESPACE);
            answer.addElement("registered");
            answer.addElement("username").setText(user.getUsername());
            answer.addElement("password");
            return reply;
        }
        if (query.element("remove") != null) {
            return remove(packet, query, user);
        }
        String username = username(value(query, "username"));
        String password = password(value(query, "password"));
        if (!username.equals(user.getUsername())) {
            return createByAdmin(packet, user, username, password);
        }
        if (!accounts.mayChangePassword()) {
            throw new Refused(PacketError.Condition.forbidden, "Access denied by service policy");
        }
        if (byToken(session, user.getUsername())) {
            throw new Refused(PacketError.Condition.not_allowed, "Account must be authenticated with current password");
        }
        accounts.setPassword(user, password);
        Log.info("The password of {} was changed", user.getUsername());
        return IQ.createResultIQ(packet);
    }

    /** XEP-0077 3.2: a removal is alone in its request (or names the account it is); anything else is no removal. */
    private IQ remove(IQ packet, Element query, User user) throws Refused {
        for (Element child : query.elements()) {
            boolean own = "username".equals(child.getName()) && user.getUsername().equalsIgnoreCase(child.getTextTrim());
            if (!own && !"remove".equals(child.getName())) {
                throw new Refused(PacketError.Condition.bad_request, null);
            }
        }
        if (!accounts.mayRegister()) {
            throw new Refused(PacketError.Condition.forbidden, "Access denied by service policy");
        }
        accounts.delete(user);
        Log.info("The account {} was removed by its owner", user.getUsername());
        return IQ.createResultIQ(packet);
    }

    private IQ createByAdmin(IQ packet, User admin, String username, String password) throws Exception {
        if (!accounts.isAdmin(admin.getUsername())) {
            throw new Refused(PacketError.Condition.not_allowed, null);
        }
        if (accounts.guestName(username)) {
            throw new Refused(PacketError.Condition.forbidden, "Access denied by service policy");
        }
        create(username, password, null);
        Log.info("The account {} was registered by the administrator {}", username, admin.getUsername());
        return IQ.createResultIQ(packet);
    }

    /**
     * Whether this stream was opened with a FAST token, which is not enough to take the account. A stream resumed
     * (XEP-0198) on another connection keeps the first login's mechanism and does not tell its own: it counts as a
     * token's when the account has tokens at all.
     */
    private boolean byToken(LocalClientSession session, String username) throws SQLException {
        if (session.getSessionData("SaslMechanism") instanceof String mechanism && MechanismName.isFast(mechanism)) {
            return true;
        }
        boolean sameConnection = session.getSessionData(CONNECTION) instanceof WeakReference<?> first
            && first.get() != null && first.get() == session.getConnection();
        return !sameConnection && accounts.hasTokens(username);
    }

    // The request's values

    /** A value of the data form when there is one, of the plain element otherwise. */
    static String value(Element query, String name) {
        Element form = query.element(QName.get("x", "jabber:x:data"));
        if (form == null) {
            return query.elementText(name);
        }
        for (Element field : form.elements("field")) {
            if (name.equals(field.attributeValue("var"))) {
                return field.elementText("value");
            }
        }
        return null;
    }

    private static String username(String username) throws Refused {
        if (username == null || username.isBlank()) {
            throw new Refused(PacketError.Condition.bad_request, null);
        }
        try {
            String node = JID.nodeprep(username.trim());
            if (node != null && !node.isEmpty() && node.length() <= MAX_USERNAME) {
                return node;
            }
        } catch (IllegalArgumentException e) {
            // refused below
        }
        throw new Refused(PacketError.Condition.jid_malformed, "Malformed username");
    }

    private static String password(String password) throws Refused {
        if (password == null) {
            throw new Refused(PacketError.Condition.bad_request, null);
        }
        if (password.isBlank() || password.length() > MAX_PASSWORD) {
            throw new Refused(PacketError.Condition.not_acceptable, "The password contains unacceptable characters");
        }
        return password;
    }

    static IQ error(IQ packet, PacketError.Condition condition, String text) {
        IQ reply = IQ.createResultIQ(packet);
        reply.setError(text == null ? new PacketError(condition)
            : new PacketError(condition, condition.getDefaultType(), text, "en"));
        return reply;
    }
}
